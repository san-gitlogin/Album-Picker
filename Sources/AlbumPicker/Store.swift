import AppKit
import Observation

enum ViewMode { case grid, loupe, compare, match }

enum SourceFilter: Hashable {
    case all
    case source(Source)
    case group(Source, String)
}

enum StatusFilter: Hashable, CaseIterable {
    case all, unreviewed, picked, family, couple, rejected, starred, shoot
    var title: String {
        switch self {
        case .all: return "All photos"
        case .unreviewed: return "Not reviewed"
        case .picked: return "All picks"
        case .family: return "Family picks"
        case .couple: return "Couple picks"
        case .rejected: return "Rejected"
        case .starred: return "Starred"
        case .shoot: return "Couple shoot"
        }
    }
    var symbol: String {
        switch self {
        case .all: return "photo.on.rectangle"
        case .unreviewed: return "circle.dashed"
        case .picked: return "checkmark.circle"
        case .family: return "person.3"
        case .couple: return "heart"
        case .rejected: return "xmark.circle"
        case .starred: return "star"
        case .shoot: return "camera.macro"
        }
    }
}

enum SortOrder: String, CaseIterable {
    case captureTime = "Capture time"
    case fileName = "Folder & file name"
}

struct Targets: Codable, Equatable {
    var familyMin = 200, familyMax = 250
    var totalMin = 400, totalMax = 450
}

struct Stats {
    var family = 0, couple = 0, rejected = 0, starred = 0, reviewed = 0, shoot = 0
    var picked: Int { family + couple }
}

struct Flash: Equatable {
    let id: Int
    let text: String
    let symbol: String
    let tint: NSColor
}

enum LoadState: Equatable {
    case empty
    case scanning
    case indexing(done: Int, total: Int)
    case ready
    case failed(String)
}

extension Notification.Name {
    static let marksChanged = Notification.Name("AP.marksChanged")      // userInfo["ids"]: Set<String>
    static let currentChanged = Notification.Name("AP.currentChanged")  // userInfo["old"], ["new"]: Int
    static let visibleChanged = Notification.Name("AP.visibleChanged")
}

@Observable
final class AppModel {
    var root: URL?
    var photos: [Photo] = [] { didSet { akPhotos = photos } }
    private(set) var marks: [String: Mark] = [:] { didSet { akMarks = marks } }
    private(set) var visible: [Int] = [] { didSet { akVisible = visible } }
    @ObservationIgnored private(set) var visiblePos: [String: Int] = [:]
    private(set) var current: Int = 0 { didSet { akCurrent = current } }

    // Untracked mirrors for AppKit views (grid, filmstrip). AppKit can lay out in the middle of a SwiftUI
    // render; reading tracked properties there corrupts SwiftUI's observation state and crashes.
    // AppKit code reads only these.
    @ObservationIgnored private var akPhotos: [Photo] = []
    @ObservationIgnored private var akMarks: [String: Mark] = [:]
    @ObservationIgnored private var akVisible: [Int] = []
    @ObservationIgnored private(set) var akCurrent = 0
    var akCount: Int { akVisible.count }
    func akPhoto(at pos: Int) -> Photo? { akVisible.indices.contains(pos) ? akPhotos[akVisible[pos]] : nil }
    func akMark(_ p: Photo) -> Mark { akMarks[p.id] ?? Mark() }
    func akSelected(_ p: Photo) -> Bool { akSelection.contains(p.id) }
    private(set) var stats = Stats()
    var state: LoadState = .empty
    var warmed = 0
    /// True while the drive holding the photos is unplugged. Thumbnails still work (cached on the Mac);
    /// big previews cannot, so the UI says so instead of quietly showing blurry thumbnails.
    var driveMissing = false
    /// Bumped when the drive comes back, so photo panes reload at full quality.
    var reloadToken = 0
    /// The last folder, remembered while its drive is unplugged at launch; opened as soon as it appears.
    var pendingRoot: URL?
    @ObservationIgnored private var volumeTokens: [NSObjectProtocol] = []

    var mode: ViewMode = .grid
    var sourceFilter: SourceFilter = .all { didSet { if oldValue != sourceFilter { refilter() } } }
    var statusFilter: StatusFilter = .all { didSet { if oldValue != statusFilter { refilter() } } }
    var sort: SortOrder = .captureTime { didSet { if oldValue != sort { resort(); refilter() } } }
    var target: Album = .family
    var autoAdvance = true
    var showRAW = false
    var showInfo = true
    var showFilmstrip = true
    var thumbSize: Double = 190
    var compareRight = false          // in compare/match mode, which pane the keys act on
    /// Match mode: how far (seconds) from the left photo's time to look for shots from the other source.
    var matchWindow: Double = 120 { didSet { UserDefaults.standard.set(matchWindow, forKey: "matchWindow") } }
    /// Per-camera clock corrections in seconds, added to that camera's capture times when matching.
    var clockOffsets: [String: Double] = [:] {
        didSet { UserDefaults.standard.set(clockOffsets, forKey: "clockOffsets"); rebuildTimeline() }
    }
    /// Clock offsets worked out from the photos themselves (see `ClockDetect`). A manual entry in
    /// `clockOffsets` overrides the detected one for that camera.
    var autoOffsets: [String: Double] = [:] { didSet { rebuildTimeline() } }
    /// Index into `matches` of the photo shown on the right in match mode.
    var matchIndex = 0
    /// Multi-selection (photo ids). Empty or one photo = keys act on the current photo.
    var selection: Set<String> = [] { didSet { akSelection = selection } }
    @ObservationIgnored private(set) var akSelection: Set<String> = []
    @ObservationIgnored private var anchor: Int?
    /// Index into `sameMatches` of the photo shown on the left in match mode (the current photo by default).
    var leftIndex = 0
    @ObservationIgnored private var timeline: [Source: [(Double, Photo)]] = [:]
    var showHelp = false
    var showExport = false
    var flash: Flash?
    var toast: String?
    var targets = Targets() { didSet { saveTargets() } }
    @ObservationIgnored var gridColumns = 5
    @ObservationIgnored private var flashCounter = 0
    @ObservationIgnored private var store: SelectionStore?
    @ObservationIgnored private var undoStack: [[(String, Mark?)]] = []
    @ObservationIgnored private var redoStack: [[(String, Mark?)]] = []

    init() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didUnmountNotification, NSWorkspace.didMountNotification] {
            volumeTokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.checkDrive()
            })
        }
        if let d = UserDefaults.standard.data(forKey: "targets"), let t = try? JSONDecoder().decode(Targets.self, from: d) {
            targets = t
        }
        if UserDefaults.standard.object(forKey: "matchWindow") != nil {
            matchWindow = UserDefaults.standard.double(forKey: "matchWindow")
        }
        if let o = UserDefaults.standard.dictionary(forKey: "clockOffsets") as? [String: Double] { clockOffsets = o }
        if UserDefaults.standard.object(forKey: "thumbSize") != nil {
            thumbSize = UserDefaults.standard.double(forKey: "thumbSize")
        }
    }

    private func saveTargets() {
        if let d = try? JSONEncoder().encode(targets) { UserDefaults.standard.set(d, forKey: "targets") }
    }

    /// Re-checks that the photos folder is reachable. Called on mount/unmount and when a decode fails.
    func checkDrive() {
        if root == nil, let pending = pendingRoot, FileManager.default.fileExists(atPath: pending.path) {
            pendingRoot = nil
            open(pending)
            return
        }
        guard let root else { return }
        let present = FileManager.default.fileExists(atPath: root.path)
        if present && driveMissing {
            driveMissing = false
            reloadToken += 1
            showToast("Photo drive is back. Full-quality previews restored.")
        } else if !present && !driveMissing {
            driveMissing = true
        }
    }

    // MARK: Opening a library

    var groups: [(Source, [String])] {
        var out: [(Source, [String])] = []
        for s in [Source.traditional, .candid, .other] {
            let g = Set(photos.filter { $0.source == s }.map(\.group)).filter { !$0.isEmpty }
            if photos.contains(where: { $0.source == s }) {
                out.append((s, g.sorted { $0.localizedStandardCompare($1) == .orderedAscending }))
            }
        }
        return out
    }

    func count(_ f: SourceFilter) -> Int { photos.reduce(0) { $0 + (matches(f, $1) ? 1 : 0) } }

    func open(_ url: URL) {
        store?.flush()
        root = url
        state = .scanning
        photos = []; visible = []; marks = [:]; undoStack = []; redoStack = []
        if !CommandLine.arguments.contains("--no-remember") { UserDefaults.standard.set(url.path, forKey: "lastRoot") }
        let store = SelectionStore(root: url)
        self.store = store
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let scanned = Scanner.scan(root: url)
            let loaded = store.load()
            let metaCache = MetaCache(root: url)
            let cached = metaCache.load()
            var missing: [Int] = []
            for (i, p) in scanned.enumerated() {
                if let c = cached[p.id], c.size == p.jpgSize + p.rawSize, c.modified == p.modified.timeIntervalSince1970 {
                    p.meta = c.meta
                } else {
                    missing.append(i)
                }
            }
            DispatchQueue.main.async { self?.state = .indexing(done: 0, total: missing.count) }
            let lock = NSLock()
            var done = 0
            DispatchQueue.concurrentPerform(iterations: missing.count) { k in
                let p = scanned[missing[k]]
                let m = Scanner.readMeta(p.displayURL)
                lock.lock()
                p.meta = m
                done += 1
                let d = done
                lock.unlock()
                if d % 50 == 0 { DispatchQueue.main.async { self?.state = .indexing(done: d, total: missing.count) } }
            }
            if !missing.isEmpty { metaCache.save(scanned) }
            DispatchQueue.main.async {
                guard let self, self.root == url else { return }
                if scanned.isEmpty {
                    self.state = .failed("No photos found in this folder.")
                    return
                }
                self.photos = scanned
                // Drop marks for photos that no longer exist only in memory; the file keeps them.
                self.marks = loaded
                self.resort()
                self.rebuildTimeline()
                self.recomputeStats()
                let snapshot = self.photos
                DispatchQueue.global(qos: .utility).async {
                    let found = ClockDetect.offsets(snapshot)
                    DispatchQueue.main.async { if self.root == url { self.autoOffsets = found; self.resetMatch() } }
                }
                self.refilter()
                self.state = .ready
                DispatchQueue.main.async { self.offerPendingShootList(); self.offerPendingShootRemovals() }
                ImagePipeline.shared.warm(self.photos) { [weak self] n in self?.warmed = n }
            }
        }
    }

    private func resort() {
        switch sort {
        case .captureTime:
            photos.sort {
                let a = $0.meta?.date ?? .distantFuture, b = $1.meta?.date ?? .distantFuture
                return a != b ? a < b : $0.id.localizedStandardCompare($1.id) == .orderedAscending
            }
        case .fileName:
            photos.sort { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        }
    }

    private func matches(_ f: SourceFilter, _ p: Photo) -> Bool {
        switch f {
        case .all: return true
        case .source(let s): return p.source == s
        case .group(let s, let g): return p.source == s && p.group == g
        }
    }

    private func matches(_ f: StatusFilter, _ m: Mark?) -> Bool {
        switch f {
        case .all: return true
        case .unreviewed: return (m?.flag ?? Flag.none) == .none
        case .picked: return m?.flag == .pick
        case .family: return m?.flag == .pick && m?.album == .family
        case .couple: return m?.flag == .pick && m?.album == .couple
        case .rejected: return m?.flag == .reject
        case .starred: return (m?.stars ?? 0) > 0
        case .shoot: return m?.shoot == true
        }
    }

    /// Rebuilds the visible list. Only filter/sort changes call this, so marking a photo never makes it
    /// jump out from under you; the list stays put until you change the filter.
    func refilter(keepPhoto: String? = nil) {
        if !selection.isEmpty { selection = [] }
        anchor = nil
        let keep = keepPhoto ?? currentPhoto?.id
        visible = photos.indices.filter { matches(sourceFilter, photos[$0]) && matches(statusFilter, marks[photos[$0].id]) }
        visiblePos = Dictionary(uniqueKeysWithValues: visible.enumerated().map { (photos[$1].id, $0) })
        let old = current
        current = keep.flatMap { visiblePos[$0] } ?? 0
        if current >= visible.count { current = max(0, visible.count - 1) }
        if mode == .match { resetMatch() }
        NotificationCenter.default.post(name: .visibleChanged, object: self)
        NotificationCenter.default.post(name: .currentChanged, object: self, userInfo: ["old": old, "new": current])
    }

    // MARK: Navigation

    var currentPhoto: Photo? { visible.indices.contains(current) ? photos[visible[current]] : nil }
    func photo(at pos: Int) -> Photo? { visible.indices.contains(pos) ? photos[visible[pos]] : nil }
    func position(of id: String) -> Int? { visiblePos[id] }
    func mark(_ p: Photo) -> Mark { marks[p.id] ?? Mark() }

    func select(_ pos: Int) {
        guard !visible.isEmpty else { return }
        let new = min(max(pos, 0), visible.count - 1)
        guard new != current else { return }
        let old = current
        current = new
        if mode == .match { resetMatch() }
        NotificationCenter.default.post(name: .currentChanged, object: self, userInfo: ["old": old, "new": new])
    }

    func move(_ delta: Int) { select(current + delta) }

    func nextUnreviewed() {
        guard !visible.isEmpty else { return }
        for k in 1...visible.count {
            let pos = (current + k) % visible.count
            if (marks[photos[visible[pos]].id]?.flag ?? Flag.none) == .none { select(pos); return }
        }
        showToast("Every photo in this view has been reviewed.")
    }

    /// Jumps to a photo by any part of its file name, e.g. "1234" or "_DSC1234".
    func find(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return }
        let hit: (Photo) -> Bool = { $0.name.lowercased() == q || $0.name.lowercased().contains(q) }
        let exact: (Photo) -> Bool = { $0.name.lowercased() == q || $0.name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "_")) == q }
        if let pos = visible.firstIndex(where: { exact(photos[$0]) }) ?? visible.firstIndex(where: { hit(photos[$0]) }) {
            select(pos); return
        }
        if let p = photos.first(where: exact) ?? photos.first(where: hit) {
            sourceFilter = .all
            statusFilter = .all
            refilter(keepPhoto: p.id)
            return
        }
        showToast("No photo named “\(text)”.")
    }

    // MARK: Marking

    /// The photo the keyboard acts on: the current one, or the right pane in compare/match mode.
    var actionPos: Int { mode == .compare && compareRight ? min(current + 1, visible.count - 1) : current }
    var actionPhoto: Photo? {
        if mode == .match { return compareRight ? matchPhoto : leftPhoto }
        return photo(at: actionPos)
    }

    // MARK: Match (traditional ↔ candid at the same moment)

    var cameras: [String] { Array(Set(photos.compactMap { $0.meta?.camera })).sorted() }

    func adjustedTime(_ p: Photo) -> Double? {
        guard let d = p.meta?.date else { return nil }
        return d.timeIntervalSinceReferenceDate + offset(for: p.meta?.camera ?? "")
    }

    func offset(for camera: String) -> Double { clockOffsets[camera] ?? autoOffsets[camera] ?? 0 }

    private func rebuildTimeline() {
        var t: [Source: [(Double, Photo)]] = [:]
        for p in photos { if let a = adjustedTime(p) { t[p.source, default: []].append((a, p)) } }
        for k in t.keys { t[k]!.sort { $0.0 < $1.0 } }
        timeline = t
    }

    /// The other source to match against: candid for a traditional photo and vice versa.
    func matchSource(for p: Photo) -> Source { p.source == .candid ? .traditional : .candid }

    /// Shots from the other source within ±matchWindow of the left photo, in time order, with Δt in seconds.
    func matches(for p: Photo?) -> [(photo: Photo, delta: Double)] {
        guard let p else { return [] }
        return shots(from: matchSource(for: p), around: p)
    }

    /// Shots from the photo's own source in the same window (it is included, at Δt 0).
    func sameMatches(for p: Photo?) -> [(photo: Photo, delta: Double)] {
        guard let p else { return [] }
        let list = shots(from: p.source, around: p)
        return list.isEmpty ? [(p, 0)] : list
    }

    private func shots(from source: Source, around p: Photo) -> [(photo: Photo, delta: Double)] {
        guard let t = adjustedTime(p), let list = timeline[source], !list.isEmpty else { return [] }
        var lo = 0, hi = list.count
        while lo < hi { let mid = (lo + hi) / 2; if list[mid].0 < t - matchWindow { lo = mid + 1 } else { hi = mid } }
        var out: [(Photo, Double)] = []
        var i = lo
        while i < list.count, list[i].0 <= t + matchWindow { out.append((list[i].1, list[i].0 - t)); i += 1 }
        return out
    }

    var currentMatches: [(photo: Photo, delta: Double)] { matches(for: currentPhoto) }
    var matchPhoto: Photo? {
        let m = currentMatches
        return m.indices.contains(matchIndex) ? m[matchIndex].photo : nil
    }

    var currentSame: [(photo: Photo, delta: Double)] { sameMatches(for: currentPhoto) }
    var leftPhoto: Photo? {
        let m = currentSame
        return m.indices.contains(leftIndex) ? m[leftIndex].photo : currentPhoto
    }

    /// Puts the left pane on the current photo and the right pane on the shot closest in time to it.
    func resetMatch() {
        let m = currentMatches
        matchIndex = m.indices.min { abs(m[$0].delta) < abs(m[$1].delta) } ?? 0
        let same = currentSame
        leftIndex = same.firstIndex { $0.photo.id == currentPhoto?.id } ?? 0
    }

    /// ↑/↓ in match mode: steps through the strip of the side the keys act on.
    func stepMatch(_ d: Int) {
        if compareRight { moveMatch(d); return }
        let n = currentSame.count
        guard n > 0 else { return }
        leftIndex = min(max(leftIndex + d, 0), n - 1)
    }

    func enterMatch() {
        mode = .match
        compareRight = false
        resetMatch()
    }

    func moveMatch(_ d: Int) {
        let n = currentMatches.count
        guard n > 0 else { return }
        matchIndex = min(max(matchIndex + d, 0), n - 1)
    }

    /// The photos a key acts on: every selected photo when several are selected, else the action photo.
    var keyTargets: [Photo] {
        if selection.count > 1 { return photos.filter { selection.contains($0.id) } }
        return actionPhoto.map { [$0] } ?? []
    }
    private var multi: Bool { selection.count > 1 }

    /// Applies `edit` to every target as one undo step.
    private func apply(_ edit: (inout Mark) -> Void) -> [Mark] {
        var changes: [String: Mark?] = [:]
        var out: [Mark] = []
        for p in keyTargets { var m = mark(p); edit(&m); changes[p.id] = m; out.append(m) }
        if !changes.isEmpty { change(changes, undoable: true) }
        return out
    }
    private func countText(_ n: Int) -> String { n > 1 ? "\(n) photos · " : "" }

    func pick() {
        let n = keyTargets.count; guard n > 0 else { return }
        let album = target
        _ = apply { $0.flag = .pick; $0.album = album }
        flashOut("\(countText(n))Picked · \(target.title)", symbol: target == .family ? "person.3.fill" : "heart.fill", tint: .systemGreen)
        advanceAfterMark()
    }

    func reject() {
        let n = keyTargets.count; guard n > 0 else { return }
        _ = apply { $0.flag = .reject }
        flashOut("\(countText(n))Rejected", symbol: "xmark", tint: .systemRed)
        advanceAfterMark()
    }

    func unflag() {
        let n = keyTargets.count; guard n > 0 else { return }
        _ = apply { $0.flag = .none }
        flashOut("\(countText(n))Cleared", symbol: "circle.dashed", tint: .secondaryLabelColor)
    }

    func setStars(_ stars: Int) {
        let t = keyTargets; guard let first = t.first else { return }
        // One photo: pressing its own rating again clears it. Several: set them all.
        let value = (t.count == 1 && mark(first).stars == stars) ? 0 : stars
        _ = apply { $0.stars = value }
        flashOut(countText(t.count) + (value == 0 ? "No stars" : String(repeating: "★", count: value)), symbol: "star.fill", tint: .systemYellow)
    }

    /// S: marks/unmarks photos as part of the couple/individual photoshoot (not shared with family).
    /// With several selected: tags them all, or untags them all if every one is already tagged.
    func toggleShoot() {
        let t = keyTargets; guard !t.isEmpty else { return }
        let on = !t.allSatisfy { mark($0).shoot }
        _ = apply { $0.shoot = on }
        flashOut(countText(t.count) + (on ? "Couple shoot · not for family" : "Shared with family"),
                 symbol: on ? "camera.macro" : "person.3", tint: .systemPurple)
    }

    // MARK: Info-panel actions (act on every selected photo, like the keys)

    /// Family/Couple/Reject buttons: sets the flag on all targets, or clears it if every target already has it.
    func setFlag(_ flag: Flag, album: Album) {
        let t = keyTargets; guard !t.isEmpty else { return }
        let all = flag != .none && t.allSatisfy { let m = mark($0); return m.flag == flag && (flag != .pick || m.album == album) }
        _ = apply { $0.flag = all ? .none : flag; if flag == .pick { $0.album = album } }
    }

    /// Star buttons: sets the rating on all targets, or clears it if every target already has it.
    func setStarsAll(_ n: Int) {
        let t = keyTargets; guard !t.isEmpty else { return }
        let all = t.allSatisfy { mark($0).stars == n }
        _ = apply { $0.stars = all ? 0 : n }
    }

    func setShoot(_ on: Bool) { _ = apply { $0.shoot = on } }

    // MARK: Selection (⌘-click, ⇧-click, ⇧-arrows, ⌘A)

    func click(_ pos: Int, command: Bool, shift: Bool) {
        guard let p = photo(at: pos) else { return }
        if command {
            var s = selection
            if s.isEmpty, let c = currentPhoto, c.id != p.id { s.insert(c.id) }
            if s.contains(p.id) {
                // Deselecting: the cursor moves to the nearest photo still selected, so the photo you
                // just removed never looks selected.
                s.remove(p.id)
                setSelection(s)
                let still = visible.indices.filter { s.contains(photos[visible[$0]].id) }
                if let near = still.min(by: { abs($0 - pos) < abs($1 - pos) }) { select(near) }
            } else {
                s.insert(p.id)
                setSelection(s)
                anchor = pos
                select(pos)
            }
        } else if shift {
            extend(to: pos)
        } else {
            setSelection([])
            anchor = pos
            select(pos)
        }
    }

    /// Selects from the anchor (or current photo) to `pos`, and moves there.
    func extend(to pos: Int) {
        guard !visible.isEmpty else { return }
        let to = min(max(pos, 0), visible.count - 1)
        let from = anchor ?? current
        if anchor == nil { anchor = current }
        setSelection(Set((min(from, to)...max(from, to)).map { photos[visible[$0]].id }))
        select(to)
    }

    func selectAll() {
        setSelection(Set(visible.map { photos[$0].id }))
        anchor = 0
    }

    func clearSelection() { setSelection([]) }

    private func setSelection(_ s: Set<String>) {
        let changed = s.symmetricDifference(selection)
        selection = s
        if !changed.isEmpty {
            NotificationCenter.default.post(name: .marksChanged, object: self, userInfo: ["ids": changed])
        }
    }

    /// One-time list of photos wrongly suggested as couple shoot (other people), offered at launch.
    func offerPendingShootRemovals() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AlbumPicker", isDirectory: true)
        let file = support.appendingPathComponent("couple-shoot-not-couple.txt")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let names = Set(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        let hits = photos.filter { names.contains($0.name) && mark($0).shoot }
        guard !hits.isEmpty else { try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("applied")); return }
        let alert = NSAlert()
        alert.messageText = "Untag \(hits.count) photos that are not the couple?"
        alert.informativeText = "These tagged photos show other people (guests or family), so they should be shared with family. They will be selected afterwards so you can check them."
        alert.addButton(withTitle: "Untag and Show")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var changes: [String: Mark?] = [:]
        for p in hits { var m = mark(p); m.shoot = false; changes[p.id] = m }
        change(changes, undoable: true)
        try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("applied"))
        sourceFilter = .source(.candid)
        statusFilter = .all
        mode = .grid
        setSelection(Set(hits.map(\.id)))
        if let first = hits.first, let pos = position(of: first.id) { select(pos) }
        showToast("\(hits.count) photos untagged and selected. Press S to tag them again. ⌘Z undoes it.")
    }

    /// One-time list of suggested couple-shoot photos (one file name per line), offered at launch.
    func offerPendingShootList() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AlbumPicker", isDirectory: true)
        let file = support.appendingPathComponent("couple-shoot-suggestions.txt")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let wanted = Set(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        let hits = photos.filter { wanted.contains($0.name) && !mark($0).shoot }
        let alert = NSAlert()
        alert.messageText = "Tag \(hits.count) photos as “Couple shoot”?"
        alert.informativeText = "These are the candid couple and individual photoshoot frames found by time and number of people. Tagging does not change your picks. Review them with “Couple shoot” in the sidebar and press S to untag any mistake."
        alert.addButton(withTitle: "Tag and Review")
        alert.addButton(withTitle: "Not Now")
        let answer = alert.runModal()
        guard answer == .alertFirstButtonReturn else { return }
        var changes: [String: Mark?] = [:]
        for p in hits { var m = mark(p); m.shoot = true; changes[p.id] = m }
        change(changes, undoable: true)
        try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("applied"))
        sourceFilter = .source(.candid)
        statusFilter = .shoot
        mode = .grid
        showToast("\(hits.count) photos tagged. Press S on any that should be shared with family. ⌘Z undoes all.")
    }

    /// Rotates the view of the photo (the file is untouched). `clockwise` false = counter-clockwise.
    func rotate(clockwise: Bool) {
        _ = apply { $0.rotation = ($0.rotation + (clockwise ? 90 : 270)) % 360 }
    }

    /// Moves an already-picked photo between Family and Couple.
    func toggleAlbumOfPick() {
        guard let first = keyTargets.first(where: { mark($0).flag == .pick }) else { return }
        let to = mark(first).album.other
        _ = apply { if $0.flag == .pick { $0.album = to } }
        flashOut("Moved to \(to.title)", symbol: to == .family ? "person.3.fill" : "heart.fill", tint: .systemGreen)
    }

    private func advanceAfterMark() {
        guard autoAdvance, !multi else { return }
        // In match mode, deciding on the candid side keeps you on the same moment, so you can then
        // decide the traditional one (Tab, then P/X).
        if mode == .match && compareRight { return }
        if mode == .compare && compareRight { compareRight = false }
        move(1)
    }

    /// Applies new marks, recording the previous values for undo, and saves.
    func change(_ new: [String: Mark?], undoable: Bool, clearRedo: Bool = true) {
        var before: [(String, Mark?)] = []
        for (id, m) in new {
            before.append((id, marks[id]))
            if let m, !m.isEmpty { marks[id] = m } else { marks.removeValue(forKey: id) }
        }
        if undoable {
            undoStack.append(before)
            if undoStack.count > 500 { undoStack.removeFirst() }
            if clearRedo { redoStack.removeAll() }
        }
        recomputeStats()
        store?.save(marks)
        NotificationCenter.default.post(name: .marksChanged, object: self, userInfo: ["ids": Set(new.keys)])
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func undo() { swapStacks(from: &undoStack, to: &redoStack, label: "Undone") }
    func redo() { swapStacks(from: &redoStack, to: &undoStack, label: "Redone") }

    private func swapStacks(from: inout [[(String, Mark?)]], to: inout [[(String, Mark?)]], label: String) {
        guard let step = from.popLast() else { return }
        to.append(step.map { ($0.0, marks[$0.0]) })
        var dict: [String: Mark?] = [:]
        for (id, m) in step { dict[id] = m }
        change(dict, undoable: false)
        if let first = step.first, let pos = visiblePos[first.0] { select(pos) }
        flashOut(label, symbol: "arrow.uturn.backward", tint: .secondaryLabelColor)
    }

    private func recomputeStats() {
        var s = Stats()
        for m in marks.values {
            if m.flag == .pick { if m.album == .family { s.family += 1 } else { s.couple += 1 } }
            if m.flag == .reject { s.rejected += 1 }
            if m.flag != .none { s.reviewed += 1 }
            if m.stars > 0 { s.starred += 1 }
            if m.shoot { s.shoot += 1 }
        }
        stats = s
    }

    func count(_ f: StatusFilter) -> Int {
        switch f {
        case .all: return photos.count
        case .unreviewed: return photos.count - stats.reviewed
        case .picked: return stats.picked
        case .family: return stats.family
        case .couple: return stats.couple
        case .rejected: return stats.rejected
        case .starred: return stats.starred
        case .shoot: return stats.shoot
        }
    }

    func picks(_ album: Album?) -> [Photo] {
        photos.filter { p in
            guard let m = marks[p.id], m.flag == .pick else { return false }
            return album == nil || m.album == album
        }
    }

    // MARK: Feedback

    func flashOut(_ text: String, symbol: String, tint: NSColor) {
        flashCounter += 1
        let id = flashCounter
        flash = Flash(id: id, text: text, symbol: symbol, tint: tint)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            if self?.flash?.id == id { self?.flash = nil }
        }
    }

    func showToast(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            if self?.toast == text { self?.toast = nil }
        }
    }

    func flush() { store?.flush() }
    var savedTo: [URL] { store?.locations ?? [] }
}

// MARK: - Persistence

struct SavedSelections: Codable {
    var version = 1
    var root: String
    var updated: Date
    var marks: [String: Mark]
}

/// Saves after every change (debounced 150 ms, atomic write) to Application Support, and mirrors a copy
/// to "Album Picker Data" at the top of the photo drive, so the picks travel with the drive.
final class SelectionStore {
    let root: URL
    let primary: URL
    let backup: URL?
    private let queue = DispatchQueue(label: "albumpicker.save", qos: .utility)
    private var pending: DispatchWorkItem?

    init(root: URL) {
        self.root = root
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AlbumPicker", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let fileName = "\(root.lastPathComponent) – selections.json"
        primary = support.appendingPathComponent("\(stableHash(root.path))-\(fileName)")
        let rv = try? root.resourceValues(forKeys: [.volumeURLKey, .volumeIsRootFileSystemKey])
        if let vol = rv?.volume, rv?.volumeIsRootFileSystem != true {
            backup = vol.appendingPathComponent("Album Picker Data", isDirectory: true).appendingPathComponent(fileName)
        } else {
            backup = nil
        }
    }

    var locations: [URL] { [primary] + (backup.map { [$0] } ?? []) }

    func load() -> [String: Mark] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let candidates = locations.compactMap { url -> SavedSelections? in
            guard let d = try? Data(contentsOf: url) else { return nil }
            return try? dec.decode(SavedSelections.self, from: d)
        }
        return candidates.max { $0.updated < $1.updated }?.marks ?? [:]
    }

    func save(_ marks: [String: Mark]) {
        pending?.cancel()
        let snapshot = SavedSelections(root: root.path, updated: Date(), marks: marks)
        let item = DispatchWorkItem { [locations] in
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let data = try? enc.encode(snapshot) else { return }
            for url in locations {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: url, options: .atomic)
            }
        }
        pending = item
        queue.asyncAfter(deadline: .now() + 0.15, execute: item)
    }

    /// Writes any pending save now (called on quit).
    func flush() {
        if let item = pending, !item.isCancelled {
            queue.sync { item.perform() }
            item.cancel()
        } else {
            queue.sync {}
        }
    }
}

struct CachedMeta: Codable {
    var size: Int64
    var modified: Double
    var meta: PhotoMeta?
}

struct MetaCache {
    let url: URL
    init(root: URL) {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AlbumPicker", isDirectory: true)
        try? FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        url = caches.appendingPathComponent("meta-\(stableHash(root.path)).json")
    }
    func load() -> [String: CachedMeta] {
        guard let d = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: CachedMeta].self, from: d)) ?? [:]
    }
    func save(_ photos: [Photo]) {
        var out: [String: CachedMeta] = [:]
        for p in photos {
            out[p.id] = CachedMeta(size: p.jpgSize + p.rawSize, modified: p.modified.timeIntervalSince1970, meta: p.meta)
        }
        if let d = try? JSONEncoder().encode(out) { try? d.write(to: url, options: .atomic) }
    }
}


/// Works out how far each camera's clock is from the main camera's, from when the photographers shot.
/// Both photographers fire at the same events (garland, thali, a group on stage), so their bursts line up
/// once the right shift is applied. Only a clear, sharp peak is accepted; otherwise the camera keeps 0.
enum ClockDetect {
    static func offsets(_ photos: [Photo]) -> [String: Double] {
        var times: [String: [Double]] = [:]
        var sourceOf: [String: Source] = [:]
        for p in photos {
            guard let d = p.meta?.date, let cam = p.meta?.camera else { continue }
            times[cam, default: []].append(d.timeIntervalSinceReferenceDate)
            sourceOf[cam] = p.source
        }
        // Reference: the busiest traditional camera (or the busiest camera if none).
        let trad = times.filter { sourceOf[$0.key] == .traditional }
        guard let ref = (trad.isEmpty ? times : trad).max(by: { $0.value.count < $1.value.count })?.key,
              let refTimes = times[ref] else { return [:] }
        var out: [String: Double] = [:]
        for (cam, t) in times where cam != ref && t.count >= 30 {
            if let o = best(refTimes, t) { out[cam] = o }
        }
        return out
    }

    /// Shift (seconds) to add to `other` so its activity lines up with `ref`; nil if no clear peak.
    static func best(_ ref: [Double], _ other: [Double]) -> Double? {
        let bin = 5.0, maxShift = 1800.0
        let lo = max(ref.min()!, other.min()!) - maxShift, hi = min(ref.max()!, other.max()!) + maxShift
        guard hi - lo > 3600 else { return nil }   // need real overlap
        let n = Int((hi - lo) / bin) + 1
        func series(_ xs: [Double]) -> [Double] {
            var s = [Double](repeating: 0, count: n)
            for x in xs where x >= lo && x < hi { s[Int((x - lo) / bin)] = 1 }   // activity, not burst size
            var sm = s
            for i in 1..<(n - 1) { sm[i] = s[i - 1] + s[i] + s[i + 1] }
            let mean = sm.reduce(0, +) / Double(n)
            return sm.map { $0 - mean }
        }
        let a = series(ref), b = series(other)
        let k = Int(maxShift / bin)
        var scores: [(Int, Double)] = []
        for sh in -k...k {
            var v = 0.0
            if sh >= 0 { for i in 0..<(n - sh) { v += a[i] * b[i + sh] } }
            else { for i in (-sh)..<n { v += a[i] * b[i + sh] } }
            scores.append((sh, v))
        }
        guard let top = scores.max(by: { $0.1 < $1.1 }), top.1 > 0 else { return nil }
        // Sharpness: the best score more than a minute away must be clearly lower.
        let far = scores.filter { abs($0.0 - top.0) * Int(bin) > 60 }.map(\.1).max() ?? 0
        guard top.1 >= far * 1.25 else { return nil }
        // `other` at time t+shift matches ref at t, so add -shift to other's clock.
        return -Double(top.0) * bin
    }
}

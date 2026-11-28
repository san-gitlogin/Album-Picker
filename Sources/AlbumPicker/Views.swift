import AppKit
import SwiftUI

let loupeBackground = Color(white: 0.085)

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 320)
        } detail: {
            detail
                .inspector(isPresented: $model.showInfo) {
                    InfoPanel()
                        .inspectorColumnWidth(min: 250, ideal: 280, max: 360)
                }
        }
        .toolbar { toolbar }
        .navigationTitle(model.root?.lastPathComponent ?? "Album Picker")
        .navigationSubtitle(subtitle)
        .overlay { FlashView() }
        .overlay(alignment: .bottom) { ToastView() }
        .overlay { if model.showHelp { HelpOverlay() } }
        .sheet(isPresented: $model.showExport) { ExportSheet() }
        .onChange(of: model.mode) { _, m in if m == .match { model.compareRight = false; model.resetMatch() } }
    }

    private var subtitle: String {
        guard model.state == .ready else { return "" }
        return "\(model.stats.picked) picked · \(model.count(.unreviewed)) not reviewed"
    }

    @ViewBuilder private var detail: some View {
        switch model.state {
        case .empty:
            ContentUnavailableView {
                if model.pendingRoot != nil {
                    Label("Waiting for the photo drive", systemImage: "externaldrive.badge.questionmark")
                } else {
                    Label("Open your photos folder", systemImage: "photo.stack")
                }
            } description: {
                if let p = model.pendingRoot {
                    Text("Plug in “\(p.pathComponents.dropFirst(2).first ?? "the drive")”. “\(p.lastPathComponent)” opens by itself, with your picks.")
                } else {
                    Text("The originals are only read, never changed.")
                }
            } actions: {
                Button("Open Folder…") { openFolderPanel(model) }.keyboardShortcut("o")
            }
        case .scanning:
            ProgressView("Finding photos…").controlSize(.large)
        case .indexing(let done, let total):
            VStack(spacing: 10) {
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                    .frame(width: 280)
                Text("Reading capture times · \(done.formatted()) of \(total.formatted())")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
        case .failed(let msg):
            ContentUnavailableView(msg, systemImage: "exclamationmark.triangle")
        case .ready:
            VStack(spacing: 0) {
                if model.driveMissing { DriveBanner() }
                Group {
                    if model.visible.isEmpty {
                        ContentUnavailableView("Nothing here", systemImage: "line.3.horizontal.decrease.circle",
                                               description: Text("No photos match “\(model.statusFilter.title)” in this folder."))
                    } else {
                        switch model.mode {
                        case .grid: ThumbStrip(model: model, horizontal: false, size: model.thumbSize)
                        case .loupe: LoupeView()
                        case .compare: CompareView()
                        case .match: MatchView()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(model.mode == .grid ? Color(nsColor: .windowBackgroundColor) : loupeBackground)
                if model.mode != .grid && model.mode != .match && model.showFilmstrip && !model.visible.isEmpty {
                    Divider()
                    ThumbStrip(model: model, horizontal: true, size: 78)
                        .frame(height: 88)
                        .background(Color(white: 0.06))
                }
                StatusBar()
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        @Bindable var model = model
        ToolbarItem(placement: .navigation) {
            Picker("View", selection: $model.mode) {
                Label("Grid", systemImage: "square.grid.3x3").tag(ViewMode.grid)
                Label("Loupe", systemImage: "photo").tag(ViewMode.loupe)
                Label("Compare", systemImage: "rectangle.split.2x1").tag(ViewMode.compare)
                Label("Match", systemImage: "clock.arrow.2.circlepath").tag(ViewMode.match)
            }
            .pickerStyle(.segmented)
            .help("Grid G · Loupe E · Compare C · Match traditional ↔ candid V")
        }
        ToolbarItem {
            Picker("Picking for", selection: $model.target) {
                Label("Family", systemImage: "person.3.fill").labelStyle(.titleAndIcon).tag(Album.family)
                Label("Couple", systemImage: "heart.fill").labelStyle(.titleAndIcon).tag(Album.couple)
            }
            .pickerStyle(.segmented)
            .help("P puts the photo into this album · T switches")
        }
        ToolbarItem {
            if model.mode == .grid {
                Slider(value: $model.thumbSize, in: 110...420) { Text("Size") }
                    .frame(width: 110)
                    .help("Thumbnail size")
                    .onChange(of: model.thumbSize) { _, v in UserDefaults.standard.set(v, forKey: "thumbSize") }
            } else {
                Toggle(isOn: $model.showRAW) { Label("RAW", systemImage: "camera.aperture") }
                    .toggleStyle(.button)
                    .help("R · show the RAW file rendered by macOS instead of the camera JPG")
            }
        }
        ToolbarItem {
            Menu {
                Picker("Sort by", selection: $model.sort) {
                    ForEach(SortOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("Move to next photo after Pick/Reject", isOn: $model.autoAdvance)
                Toggle("Filmstrip in Loupe", isOn: $model.showFilmstrip)
            } label: {
                Label("Options", systemImage: "line.3.horizontal.decrease.circle")
            }
        }
        ToolbarItem {
            GoToField { model.find($0) }
                .frame(width: 190)
        }
        ToolbarItem {
            Button { model.showExport = true } label: { Label("Export", systemImage: "square.and.arrow.up") }
                .help("Export picks (⌘E)")
                .disabled(model.stats.picked == 0 || model.driveMissing)
        }
        ToolbarItem {
            Button { model.showInfo.toggle() } label: { Label("Info", systemImage: "info.circle") }
                .help("Info panel (I)")
        }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            if model.state == .ready {
                Section("Album") { TargetsCard() }
                Section("Show") {
                    ForEach(StatusFilter.allCases, id: \.self) { f in
                        row(f.title, symbol: f.symbol, count: model.count(f), active: model.statusFilter == f,
                            tint: f == .family ? .blue : f == .couple ? .pink : f == .rejected ? .red : f == .picked ? .green : f == .shoot ? .purple : nil) {
                            model.statusFilter = f
                        }
                    }
                }
                Section("Photos") {
                    row("Everything", symbol: "tray.full", count: model.photos.count, active: model.sourceFilter == .all, tint: nil) {
                        model.sourceFilter = .all
                    }
                    ForEach(model.groups, id: \.0) { source, groups in
                        row(source.title, symbol: source == .candid ? "camera" : "person.2.crop.square.stack",
                            count: model.count(.source(source)), active: model.sourceFilter == .source(source), tint: nil) {
                            model.sourceFilter = .source(source)
                        }
                        ForEach(groups, id: \.self) { g in
                            row(g, symbol: "sdcard", count: model.count(.group(source, g)),
                                active: model.sourceFilter == .group(source, g), tint: nil) {
                                model.sourceFilter = .group(source, g)
                            }
                            .padding(.leading, 14)
                        }
                    }
                }
                Section {
                    SavedNote()
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ title: String, symbol: String, count: Int, active: Bool, tint: Color?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(tint ?? .secondary)
                Text(title).lineLimit(1)
                Spacer()
                Text(count.formatted()).monospacedDigit().foregroundStyle(.secondary).font(.callout)
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 6).fill(active ? Color.accentColor.opacity(0.28) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
    }
}

struct TargetsCard: View {
    @Environment(AppModel.self) private var model
    @State private var editing = false

    var body: some View {
        let s = model.stats, t = model.targets
        VStack(alignment: .leading, spacing: 10) {
            meter("Family", value: s.family, lo: t.familyMin, hi: t.familyMax, tint: .blue)
            meter("Couple", value: s.couple, lo: max(0, t.totalMin - t.familyMax), hi: max(0, t.totalMax - t.familyMin), tint: .pink)
            meter("Album total", value: s.picked, lo: t.totalMin, hi: t.totalMax, tint: .green)
            HStack {
                Text("Reviewed \(s.reviewed.formatted()) of \(model.photos.count.formatted())")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Targets…") { editing = true }.buttonStyle(.link).font(.caption)
                    .popover(isPresented: $editing) { TargetsEditor().padding() }
            }
        }
        .padding(.vertical, 6)
    }

    private func meter(_ title: String, value: Int, lo: Int, hi: Int, tint: Color) -> some View {
        let state: (String, Color) = value > hi ? ("\(value - hi) over", .orange)
            : value >= lo ? ("in range", .green) : ("\(lo - value) to go", .secondary)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.callout.weight(.medium))
                Spacer()
                Text("\(value)").font(.title3.weight(.semibold)).monospacedDigit()
                Text("/ \(lo)–\(hi)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            GeometryReader { g in
                let w = g.size.width
                let scale = CGFloat(max(hi, 1)) * 1.12
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Rectangle().fill(Color.green.opacity(0.22))
                        .frame(width: w * CGFloat(hi - lo) / scale).offset(x: w * CGFloat(lo) / scale)
                    Capsule().fill(value > hi ? Color.orange : tint)
                        .frame(width: max(4, min(w, w * CGFloat(value) / scale)))
                }
            }
            .frame(height: 6)
            .clipShape(Capsule())
            Text(state.0).font(.caption2).foregroundStyle(state.1)
        }
    }
}

struct TargetsEditor: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Stepper("Family at least \(model.targets.familyMin)", value: $model.targets.familyMin, in: 0...2000, step: 10)
            Stepper("Family at most \(model.targets.familyMax)", value: $model.targets.familyMax, in: 0...2000, step: 10)
            Stepper("Album at least \(model.targets.totalMin)", value: $model.targets.totalMin, in: 0...4000, step: 10)
            Stepper("Album at most \(model.targets.totalMax)", value: $model.targets.totalMax, in: 0...4000, step: 10)
        }
        .frame(width: 260)
    }
}

struct SavedNote: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Saved after every change", systemImage: "checkmark.icloud")
                .font(.caption).foregroundStyle(.secondary)
            if let backup = model.savedTo.last {
                Button("Show saved picks in Finder") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
                    .buttonStyle(.link).font(.caption)
            }
            if model.warmed < model.photos.count {
                Text("Preparing thumbnails \(model.warmed.formatted()) / \(model.photos.count.formatted())")
                    .font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
            }
        }
    }
}

// MARK: - Loupe & compare

/// Keeps the next few photos decoded so arrow keys never wait.
func prefetch(around pos: Int, model: AppModel) {
    let pipe = ImagePipeline.shared
    var keys = Set<ImagePipeline.PreviewKey>()
    let order = [0, 1, 2, -1, 3, 4, -2]
    var list: [Photo] = []
    for d in order { if let p = model.photo(at: pos + d) { list.append(p) } }
    if model.mode == .compare, let p = model.photo(at: pos + 5) { list.append(p) }
    for p in list { keys.insert(pipe.previewKey(p, raw: model.showRAW, full: false)) }
    if let p = model.photo(at: model.actionPos) { keys.insert(pipe.previewKey(p, raw: model.showRAW, full: true)) }
    if model.mode == .compare, let p = model.photo(at: pos) { keys.insert(pipe.previewKey(p, raw: model.showRAW, full: true)) }
    pipe.setWanted(keys)
    for (i, p) in list.enumerated() {
        pipe.preview(p, raw: model.showRAW, full: false, urgent: i == 0 || (model.mode == .compare && i == 1))
    }
}

struct LoupeView: View {
    @Environment(AppModel.self) private var model
    @State private var zoom = ZoomState()

    var body: some View {
        let p = model.currentPhoto
        PhotoPane(photo: p, raw: model.showRAW, rotation: p.map { model.mark($0).rotation } ?? 0, reloadToken: model.reloadToken, zoom: $zoom)
            .overlay(alignment: .topLeading) { if let p { PhotoHUD(photo: p, focused: false) } }
            .overlay(alignment: .topTrailing) { if zoom.zoom > 0 { ZoomBadge(zoom: zoom.zoom) } }
            .onAppear { prefetch(around: model.current, model: model) }
            .onChange(of: model.current) { old, new in
                if abs(new - old) > 1 { zoom = ZoomState() }   // stay zoomed only when stepping through a burst
                prefetch(around: new, model: model)
            }
            .onChange(of: model.showRAW) { prefetch(around: model.current, model: model) }
            .onReceive(NotificationCenter.default.publisher(for: .toggleZoom)) { _ in
                zoom = zoom.zoom > 0 ? ZoomState() : ZoomState(zoom: 1, center: zoom.center)
            }
    }
}

struct CompareView: View {
    @Environment(AppModel.self) private var model
    @State private var zoom = ZoomState()

    var body: some View {
        let a = model.photo(at: model.current), b = model.photo(at: model.current + 1)
        HStack(spacing: 2) {
            pane(a, right: false)
            pane(b, right: true)
        }
        .overlay(alignment: .top) { if zoom.zoom > 0 { ZoomBadge(zoom: zoom.zoom).padding(.top, 8) } }
        .onAppear { prefetch(around: model.current, model: model) }
        .onChange(of: model.current) { prefetch(around: model.current, model: model) }
        .onChange(of: model.compareRight) { prefetch(around: model.current, model: model) }
        .onReceive(NotificationCenter.default.publisher(for: .toggleZoom)) { _ in
            zoom = zoom.zoom > 0 ? ZoomState() : ZoomState(zoom: 1, center: zoom.center)
        }
    }

    @ViewBuilder private func pane(_ p: Photo?, right: Bool) -> some View {
        let focused = model.compareRight == right
        PhotoPane(photo: p, raw: model.showRAW, rotation: p.map { model.mark($0).rotation } ?? 0, reloadToken: model.reloadToken, zoom: $zoom) { model.compareRight = right }
            .overlay(alignment: .topLeading) { if let p { PhotoHUD(photo: p, focused: focused) } }
            .overlay {
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(focused ? Color.accentColor : .clear, lineWidth: 2)
                    .allowsHitTesting(false)
            }
            .overlay { if p == nil { Text("End of list").foregroundStyle(.secondary) } }
    }
}

extension Notification.Name {
    static let toggleZoom = Notification.Name("AP.toggleZoom")
}

struct ZoomBadge: View {
    let zoom: CGFloat
    var body: some View {
        Text(abs(zoom - 1) < 0.01 ? "100%" : "\(Int((zoom * 100).rounded()))%")
            .font(.caption.weight(.semibold)).monospacedDigit()
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(10)
    }
}

struct PhotoHUD: View {
    @Environment(AppModel.self) private var model
    let photo: Photo
    let focused: Bool

    var body: some View {
        let m = model.mark(photo)
        HStack(spacing: 8) {
            Text(photo.name).font(.system(.callout, design: .monospaced).weight(.semibold))
            if let pos = model.position(of: photo.id) {
                Text("\((pos + 1).formatted()) / \(model.visible.count.formatted())")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            switch m.flag {
            case .pick:
                Label(m.album.title, systemImage: m.album == .family ? "person.3.fill" : "heart.fill")
                    .font(.caption.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.green))
            case .reject:
                Label("Rejected", systemImage: "xmark").font(.caption.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.red))
            case .none: EmptyView()
            }
            if m.stars > 0 { Text(String(repeating: "★", count: m.stars)).foregroundStyle(.yellow).font(.caption) }
            if m.shoot {
                Label("Couple shoot", systemImage: "camera.macro").font(.caption.weight(.bold)).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(Color.purple))
            }
            if model.showRAW && photo.hasRaw {
                Text("RAW").font(.caption2.weight(.heavy)).padding(.horizontal, 5).padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(.orange)).foregroundStyle(.orange)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
        .environment(\.colorScheme, .dark)
        .padding(10)
        .allowsHitTesting(false)
    }
}

// MARK: - Info panel

struct InfoPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let p = model.actionPhoto {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Histogram(photo: p).frame(height: 70)
                    MarkControls(photo: p)
                    Divider()
                    details(p)
                }
                .padding(14)
            }
        } else {
            ContentUnavailableView("No photo", systemImage: "photo")
        }
    }

    private func details(_ p: Photo) -> some View {
        let m = p.meta
        var exposure: [String] = []
        if let e = m?.exposure { exposure.append(e >= 1 ? String(format: "%.1f s", e) : "1/\(Int((1 / e).rounded())) s") }
        if let a = m?.aperture { exposure.append(String(format: "f/%.1f", a)) }
        if let i = m?.iso { exposure.append("ISO \(i)") }
        if let f = m?.focal { exposure.append("\(Int(f.rounded())) mm") }
        return VStack(alignment: .leading, spacing: 10) {
            info("Photo", p.name, mono: true)
            info("From", p.label)
            if let d = m?.date { info("Captured", Scanner.displayDate.string(from: d)) }
            if let m, m.width > 0 { info("Size", "\(m.width) × \(m.height)  ·  \(String(format: "%.1f", Double(m.width * m.height) / 1e6)) MP") }
            if !exposure.isEmpty { info("Exposure", exposure.joined(separator: "  ·  ")) }
            if let c = m?.camera { info("Camera", c) }
            if let l = m?.lens, !l.isEmpty { info("Lens", l) }
            VStack(alignment: .leading, spacing: 3) {
                Text("Files").font(.caption).foregroundStyle(.secondary)
                if let j = p.jpg { fileRow(j, size: p.jpgSize) }
                if let r = p.raw { fileRow(r, size: p.rawSize) }
            }
        }
    }

    private func info(_ k: String, _ v: String, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k).font(.caption).foregroundStyle(.secondary)
            Text(v).font(mono ? .system(.body, design: .monospaced) : .body).textSelection(.enabled)
        }
    }

    private func fileRow(_ url: URL, size: Int64) -> some View {
        HStack {
            Text(url.lastPathComponent).font(.system(.callout, design: .monospaced))
            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless).help("Show in Finder")
        }
    }
}

struct MarkControls: View {
    @Environment(AppModel.self) private var model
    let photo: Photo

    var body: some View {
        // Everything here acts on all selected photos when several are selected, exactly like the keys.
        let t = model.selection.count > 1 ? model.keyTargets : [photo]
        let marks = t.map { model.mark($0) }
        let all: ((Mark) -> Bool) -> Bool = { f in !marks.isEmpty && marks.allSatisfy(f) }
        let shootAll = all { $0.shoot }, shootSome = marks.contains { $0.shoot }
        let stars = all { $0.stars == marks.first?.stars } ? (marks.first?.stars ?? 0) : 0
        VStack(spacing: 8) {
            if t.count > 1 {
                Label("\(t.count) photos selected — buttons apply to all", systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(Color.accentColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 6) {
                pill("Family", "person.3.fill", on: all { $0.flag == .pick && $0.album == .family }, tint: .blue) { model.setFlag(.pick, album: .family) }
                pill("Couple", "heart.fill", on: all { $0.flag == .pick && $0.album == .couple }, tint: .pink) { model.setFlag(.pick, album: .couple) }
                pill("Reject", "xmark", on: all { $0.flag == .reject }, tint: .red) { model.setFlag(.reject, album: .family) }
            }
            HStack(spacing: 2) {
                ForEach(1...5, id: \.self) { n in
                    Button { model.setStarsAll(n) } label: {
                        Image(systemName: n <= stars ? "star.fill" : "star")
                            .foregroundStyle(n <= stars ? Color.yellow : .secondary)
                            .frame(width: 26, height: 22)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                if marks.contains(where: { $0.flag != .none }) {
                    Button("Clear") { model.setFlag(.none, album: .family) }.buttonStyle(.link).font(.caption)
                }
            }
            Button { model.setShoot(!shootAll) } label: {
                HStack(spacing: 6) {
                    Image(systemName: shootAll ? "checkmark.square.fill" : shootSome ? "minus.square.fill" : "square")
                        .foregroundStyle(shootSome ? Color.purple : .secondary)
                    Label("Couple shoot — not for family (S)", systemImage: "camera.macro").font(.callout)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("coupleShootToggle")
        }
    }

    private func pill(_ t: String, _ s: String, on: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(t, systemImage: s).font(.callout.weight(.semibold))
                .labelStyle(PillLabel())
                .lineLimit(1).fixedSize()
                .frame(maxWidth: .infinity).padding(.vertical, 6)
                .foregroundStyle(on ? .white : .primary)
                .background(RoundedRectangle(cornerRadius: 7).fill(on ? tint : Color.primary.opacity(0.07)))
        }
        .buttonStyle(.plain)
    }
}

/// RGB histogram from the cached thumbnail (cheap: ~140k pixels).
struct Histogram: View {
    let photo: Photo
    @State private var bins: [[Double]] = []
    @State private var forID: String?

    var body: some View {
        Canvas { ctx, size in
            guard bins.count == 3 else { return }
            let colors: [Color] = [.red, .green, .blue]
            for (c, b) in bins.enumerated() {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for (i, v) in b.enumerated() {
                    path.addLine(to: CGPoint(x: size.width * CGFloat(i) / CGFloat(b.count - 1), y: size.height * (1 - v)))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.closeSubpath()
                ctx.fill(path, with: .color(colors[c].opacity(0.55)))
            }
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.35)))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: photo.id) { await compute() }
    }

    private func compute() async {
        let p = photo
        let result: [[Double]] = await Task.detached(priority: .utility) {
            guard let img = ImagePipeline.shared.loadThumb(p) else { return [] }
            let w = img.width, h = img.height
            // Let CoreGraphics own the pixel buffer. (Passing `&array` here gives a pointer that is only
            // valid during the init call; drawing through it later corrupts the heap.)
            guard let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let raw = cg.data else { return [] }
            cg.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            let data = UnsafeBufferPointer(start: raw.assumingMemoryBound(to: UInt8.self), count: cg.bytesPerRow * h)
            var b = [[Double]](repeating: [Double](repeating: 0, count: 64), count: 3)
            var i = 0
            let rowBytes = cg.bytesPerRow
            while i < data.count {
                if i % rowBytes >= w * 4 { i += 4; continue }
                b[0][Int(data[i]) >> 2] += 1; b[1][Int(data[i + 1]) >> 2] += 1; b[2][Int(data[i + 2]) >> 2] += 1
                i += 4
            }
            let peak = max(1, b.flatMap { $0.dropFirst().dropLast() }.max() ?? 1)
            return b.map { $0.map { min(1, $0 / peak) } }
        }.value
        bins = result
    }
}

// MARK: - Status, flash, toast, help

struct StatusBar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 14) {
            if model.selection.count > 1 {
                Label("\(model.selection.count) selected", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor).fontWeight(.semibold)
                Text("S couple shoot · P pick · X reject · Esc clear").foregroundStyle(.secondary)
            } else if let p = model.currentPhoto {
                Text("\((model.current + 1).formatted()) of \(model.visible.count.formatted())").monospacedDigit()
                Text(p.name).font(.system(.caption, design: .monospaced))
                Text(p.label).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    hint("P", "pick"); hint("X", "reject"); hint("U", "clear"); hint("1–5", "stars")
                    hint("Space", model.mode == .grid ? "view" : "zoom"); hint("?", "all keys")
                }
                HStack(spacing: 14) { hint("P", "pick"); hint("X", "reject"); hint("?", "all keys") }
                hint("?", "keys")
            }
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(.bar)
    }

    private func hint(_ k: String, _ t: String) -> some View {
        HStack(spacing: 4) {
            Text(k).font(.caption2.weight(.semibold)).padding(.horizontal, 4).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.1)))
            Text(t).foregroundStyle(.secondary)
        }
    }
}

struct FlashView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ZStack {
            if let f = model.flash {
                HStack(spacing: 10) {
                    Image(systemName: f.symbol).font(.system(size: 22, weight: .bold))
                    Text(f.text).font(.title3.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 22).padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: f.tint).opacity(0.88)))
                .shadow(radius: 12)
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                .id(f.id)
            }
        }
        .animation(.easeOut(duration: 0.14), value: model.flash)
        .allowsHitTesting(false)
    }
}

struct ToastView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ZStack {
            if let t = model.toast {
                Text(t).padding(.horizontal, 16).padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, 44)
        .animation(.easeOut(duration: 0.2), value: model.toast)
    }
}

struct HelpOverlay: View {
    @Environment(AppModel.self) private var model
    static let keys: [(String, [(String, String)])] = [
        ("Decide", [("P", "Pick into the album chosen in the toolbar"), ("X", "Reject"), ("U", "Clear pick/reject"),
                    ("1 – 5", "Stars (press again to remove)"), ("T", "Switch Family ↔ Couple for P"),
                    ("M", "Move a picked photo to the other album"), ("S", "Couple shoot on/off (kept out of family share)"), ("⌘Z  ⇧⌘Z", "Undo  Redo")]),
        ("Move", [("← →", "Previous / next"), ("↑ ↓", "Row up / down in Grid"), ("N", "Next photo not reviewed yet"),
                  ("Home  End", "First / last"), ("⌘-click  ⇧-click", "Select several (⇧← → ↑ ↓ extends)"),
                  ("⌘A  Esc", "Select all in view / clear selection"), ("⌘F", "Go to a photo by name or number")]),
        ("View", [("G", "Grid"), ("E  or  ↩", "Loupe (one big photo)"), ("C", "Compare two side by side"), ("V", "Match: traditional ↔ candid at the same moment"),
                  ("↑ ↓", "Match: previous / next shot on the right"),
                  ("Tab", "Compare/Match: switch which side keys act on"), ("Space  or  Z", "Zoom to 100% / fit (or click the photo)"),
                  ("R", "Show the RAW instead of the JPG"), ("[  ]", "Rotate view (files untouched)"), ("F", "Full screen"), ("I", "Info panel"), ("B", "Filmstrip"),
                  ("Esc", "Back to Grid")]),
    ]

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea().onTapGesture { model.showHelp = false }
            VStack(alignment: .leading, spacing: 18) {
                Text("Keyboard").font(.title2.weight(.bold))
                HStack(alignment: .top, spacing: 36) {
                    ForEach(Self.keys, id: \.0) { section, rows in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section).font(.headline).foregroundStyle(.secondary)
                            ForEach(rows, id: \.0) { k, d in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(k).font(.system(.callout, design: .rounded).weight(.bold))
                                        .frame(width: 92, alignment: .leading)
                                    Text(d).font(.callout)
                                }
                            }
                        }
                    }
                }
                Text("Press ? or Esc to close").font(.caption).foregroundStyle(.secondary)
            }
            .padding(28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .shadow(radius: 30)
        }
    }
}

// MARK: - Export / import

struct ExportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var scope: ExportScope = .family
    @State private var writeList = true
    @State private var copyFiles = true
    @State private var includeRAW = true
    @State private var destination: URL?
    @State private var running = false
    @State private var progress = 0.0
    @State private var status = ""
    @State private var result: ExportResult?
    @State private var exporter: Exporter?
    @State private var started = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export picks").font(.title2.weight(.bold))
            if let result { done(result) } else if running { working } else { form }
        }
        .padding(24)
        .frame(width: 540)
        .onAppear {
            if destination == nil, let r = model.root { destination = Exporter.defaultDestination(for: r) }
            if model.stats.family == 0 && model.stats.couple > 0 { scope = .couple }
        }
    }

    private var plan: (photos: Int, files: Int, bytes: Int64) {
        let list = scope.album.map { model.picks($0) } ?? model.picks(nil)
        let files = Exporter.files(for: list, includeRAW: includeRAW)
        let bytes = list.reduce(Int64(0)) { t, p in
            t + (p.jpg != nil ? p.jpgSize : 0) + (p.raw != nil && (includeRAW || p.jpg == nil) ? p.rawSize : 0)
        }
        return (list.count, files.count, bytes)
    }

    private var form: some View {
        let pl = plan
        let error = destination.flatMap { d in model.root.flatMap { Exporter.validate(d, root: $0) } }
        return VStack(alignment: .leading, spacing: 14) {
            Picker("Export", selection: $scope) {
                Text("Family (\(model.stats.family))").tag(ExportScope.family)
                Text("Couple (\(model.stats.couple))").tag(ExportScope.couple)
                Text("All picks (\(model.stats.picked))").tag(ExportScope.all)
            }
            .pickerStyle(.segmented)
            Toggle("List of photo names (CSV for a spreadsheet + plain text)", isOn: $writeList)
            Toggle("Copy the photos into the folder", isOn: $copyFiles)
            Toggle("Include RAW files (.CR3) with the JPGs", isOn: $includeRAW)
                .disabled(!copyFiles).padding(.leading, 20)
            VStack(alignment: .leading, spacing: 4) {
                Text("Save to").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(destination?.path ?? "—").font(.callout).lineLimit(2).truncationMode(.middle)
                    Spacer()
                    Button("Choose…") { choose() }
                }
                Text("Inside it: \(scope == .all ? "“Family” and “Couple” folders" : "a “\(scope.album!.title)” folder"), plus the lists. Photos are copied, then each copy is checked byte-for-byte against the original.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            Divider()
            HStack {
                Text(copyFiles ? "\(pl.photos) photos · \(pl.files) files · \(ByteCountFormatter.string(fromByteCount: pl.bytes, countStyle: .file))"
                               : "\(pl.photos) photos")
                    .foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Export") { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(pl.photos == 0 || error != nil || (!writeList && !copyFiles) || destination == nil)
            }
        }
    }

    private var working: some View {
        VStack(alignment: .leading, spacing: 10) {
            ProgressView(value: progress)
            HStack {
                Text(status).font(.callout).lineLimit(1).truncationMode(.middle).monospacedDigit()
                Spacer()
                if progress > 0.02 {
                    let elapsed = Date().timeIntervalSince(started)
                    let left = elapsed / progress - elapsed
                    Text("about \(Duration.seconds(left).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))) left")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack { Spacer(); Button("Stop") { exporter?.cancel() } }
        }
    }

    private func done(_ r: ExportResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(r.errors.isEmpty ? "Export finished" : "Finished with problems",
                  systemImage: r.errors.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(.headline).foregroundStyle(r.errors.isEmpty ? .green : .orange)
            Text("\(r.photos) photos. \(r.copied) files copied and verified (\(ByteCountFormatter.string(fromByteCount: r.bytes, countStyle: .file)))\(r.skippedIdentical > 0 ? ", \(r.skippedIdentical) already there and identical" : "").")
                .fixedSize(horizontal: false, vertical: true)
            ForEach(r.errors.prefix(8), id: \.self) { Text($0).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([r.folder]) }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.directoryURL = destination?.deletingLastPathComponent()
        if panel.runModal() == .OK, let u = panel.url { destination = u }
    }

    private func start() {
        guard let destination else { return }
        let opts = ExportOptions(scope: scope, writeList: writeList, copyFiles: copyFiles, includeRAW: includeRAW, destination: destination)
        let snapshot = Exporter.plan(scope, model: model)
        let ex = Exporter()
        exporter = ex
        running = true
        started = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            var last = Date.distantPast
            let r = ex.run(opts, plan: snapshot) { p, s in
                let now = Date()
                guard now.timeIntervalSince(last) > 0.1 || p >= 1 else { return }
                last = now
                DispatchQueue.main.async { progress = p; status = s }
            }
            DispatchQueue.main.async { result = r; running = false }
        }
    }
}

func openFolderPanel(_ model: AppModel) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.prompt = "Open Photos"
    panel.message = "Choose the folder that holds the wedding photos. Nothing inside it will be changed."
    if panel.runModal() == .OK, let u = panel.url { model.open(u) }
}

func importSelectionPanel(_ model: AppModel) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = true
    panel.allowedContentTypes = [.plainText, .commaSeparatedText, .text, .folder]
    panel.prompt = "Import"
    panel.message = "Choose the photographers’ list (TXT/CSV of photo names or numbers) or a folder of their chosen photos."
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let report = Importer.read(url, photos: model.photos)
    let alert = NSAlert()
    if report.matched.isEmpty {
        alert.messageText = "No matching photos found"
        alert.informativeText = "Nothing in “\(url.lastPathComponent)” matched a photo name in this folder."
        alert.runModal()
        return
    }
    let alreadyFamily = report.matched.filter { model.mark($0).flag == .pick && model.mark($0).album == .family }.count
    alert.messageText = "Mark \(report.matched.count) photos as Couple picks?"
    var info = "Found \(report.matched.count) matching photos in “\(url.lastPathComponent)”."
    if alreadyFamily > 0 { info += "\n\(alreadyFamily) of them are currently Family picks and will be kept as Family." }
    if !report.unmatched.isEmpty {
        info += "\n\nNot found (\(report.unmatched.count)): " + report.unmatched.prefix(15).joined(separator: ", ") + (report.unmatched.count > 15 ? "…" : "")
    }
    alert.informativeText = info
    alert.addButton(withTitle: "Mark as Couple")
    alert.addButton(withTitle: "Cancel")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    var changes: [String: Mark?] = [:]
    for p in report.matched {
        var m = model.mark(p)
        if m.flag == .pick && m.album == .family { continue }
        m.flag = .pick
        m.album = .couple
        changes[p.id] = m
    }
    model.change(changes, undoable: true)
    model.showToast("\(changes.count) photos marked as Couple picks. ⌘Z undoes it.")
}

/// "Go to photo" box. A plain NSSearchField: SwiftUI's .searchable toolbar item crashes inside
/// Observation when the toolbar rebuilds (seen on macOS 15.8, no race in our code under TSan).
struct GoToField: NSViewRepresentable {
    let onSubmit: (String) -> Void

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var onSubmit: (String) -> Void = { _ in }
        @objc func submit(_ sender: NSSearchField) {
            let text = sender.stringValue
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            onSubmit(text)
            sender.stringValue = ""
            GoToField.release(sender)
        }

        /// Hands the keyboard back to culling. Done on the next turn: ending editing inside the action
        /// lets the field take focus straight back.
        static func releaseNow(_ f: NSSearchField) {
            guard let w = f.window else { return }
            f.abortEditing()
            w.makeFirstResponder(w.contentView)
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            if sel == #selector(NSResponder.cancelOperation(_:)) {
                if let f = control as? NSSearchField { f.stringValue = ""; GoToField.release(f) }
                return true
            }
            return false
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func release(_ f: NSSearchField) {
        DispatchQueue.main.async { Coordinator.releaseNow(f) }
    }

    func makeNSView(context: Context) -> NSSearchField {
        let f = NSSearchField()
        f.placeholderString = "Go to photo, e.g. 1234"
        f.sendsWholeSearchString = true
        f.sendsSearchStringImmediately = false
        f.target = context.coordinator
        f.action = #selector(Coordinator.submit(_:))
        f.delegate = context.coordinator
        f.identifier = NSUserInterfaceItemIdentifier("goto")
        return f
    }

    func updateNSView(_ f: NSSearchField, context: Context) { context.coordinator.onSubmit = onSubmit }
}

struct PillLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon.imageScale(.small); configuration.title }
    }
}

struct DriveBanner: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "externaldrive.badge.exclamationmark").font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text("The photo drive is disconnected").font(.callout.weight(.semibold))
                Text("Only small previews can be shown. Plug “\(model.root?.pathComponents.dropFirst(2).first ?? "the drive")” back in and full quality returns by itself. Your picks are safe.")
                    .font(.caption)
            }
            Spacer()
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color.orange)
    }
}


// MARK: - Match view

/// Two sides of the same moment. Left: your current photo and the other shots from its photographer
/// around then. Right: the other photographer's shots around then. Times are clock-corrected per camera.
struct MatchView: View {
    @Environment(AppModel.self) private var model
    @State private var leftZoom = ZoomState()
    @State private var rightZoom = ZoomState()

    var body: some View {
        let same = model.currentSame
        let other = model.currentMatches
        let left = model.leftPhoto
        let right = model.matchPhoto
        VStack(spacing: 0) {
            LinkBar(left: left, right: right)
            HStack(spacing: 2) {
                pane(left, zoom: $leftZoom, right: false)
                if let right { pane(right, zoom: $rightZoom, right: true) } else { noMatch(model.currentPhoto) }
            }
            Divider()
            MatchControls(count: other.count, other: model.currentPhoto.map { model.matchSource(for: $0) } ?? .candid)
            HStack(spacing: 2) {
                MatchStrip(title: (model.currentPhoto?.source ?? .traditional).title, matches: same,
                           selected: model.leftIndex, focused: !model.compareRight, anchor: left) { i in
                    model.leftIndex = i; model.compareRight = false
                }
                MatchStrip(title: (model.currentPhoto.map { model.matchSource(for: $0) } ?? .candid).title, matches: other,
                           selected: model.matchIndex, focused: model.compareRight, anchor: left) { i in
                    model.matchIndex = i; model.compareRight = true
                }
            }
            .frame(height: 122)
            .background(Color(white: 0.06))
        }
        .onAppear { prefetchMatch() }
        .onChange(of: model.current) { leftZoom = ZoomState(); rightZoom = ZoomState(); prefetchMatch() }
        .onChange(of: model.matchIndex) { rightZoom = ZoomState(); prefetchMatch() }
        .onChange(of: model.leftIndex) { leftZoom = ZoomState(); prefetchMatch() }
        .onChange(of: model.matchWindow) { model.resetMatch() }
        .onReceive(NotificationCenter.default.publisher(for: .toggleZoom)) { _ in
            if model.compareRight {
                rightZoom = rightZoom.zoom > 0 ? ZoomState() : ZoomState(zoom: 1, center: rightZoom.center)
            } else {
                leftZoom = leftZoom.zoom > 0 ? ZoomState() : ZoomState(zoom: 1, center: leftZoom.center)
            }
        }
    }

    static func deltaText(_ d: Double) -> String {
        let a = Int(abs(d).rounded())
        let sign = d < 0 ? "−" : "+"
        return a < 60 ? "\(sign)\(a)s" : "\(sign)\(a / 60)m \(a % 60)s"
    }

    static let time: DateFormatter = {
        let f = DateFormatter(); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "h:mm:ss a"; return f
    }()

    @ViewBuilder private func pane(_ p: Photo?, zoom: Binding<ZoomState>, right: Bool) -> some View {
        let focused = model.compareRight == right
        PhotoPane(photo: p, raw: model.showRAW, rotation: p.map { model.mark($0).rotation } ?? 0,
                  reloadToken: model.reloadToken, zoom: zoom) { model.compareRight = right }
            .overlay(alignment: .topLeading) { if let p { PhotoHUD(photo: p, focused: focused) } }
            .overlay(alignment: .topTrailing) { if let p { TimeBadge(photo: p) } }
            .overlay {
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(focused ? Color.accentColor : .clear, lineWidth: 2)
                    .allowsHitTesting(false)
            }
    }

    private func noMatch(_ left: Photo?) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "clock.badge.questionmark").font(.system(size: 34)).foregroundStyle(.secondary)
            Text(left?.meta?.date == nil ? "This photo has no capture time"
                 : "No \(left.map { model.matchSource(for: $0).title.lowercased() } ?? "") photo within ±\(Self.windowText(model.matchWindow))")
                .font(.headline)
            if model.matchWindow < 1800 {
                Button("Look wider (±\(Self.windowText(Self.wider(model.matchWindow))))") { model.matchWindow = Self.wider(model.matchWindow) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    static let windows: [Double] = [30, 60, 120, 300, 600, 1800]
    static func wider(_ w: Double) -> Double { windows.first { $0 > w } ?? w }
    static func windowText(_ w: Double) -> String { w < 60 ? "\(Int(w)) s" : "\(Int(w / 60)) min" }

    private func prefetchMatch() {
        let pipe = ImagePipeline.shared
        var list: [Photo] = []
        if let p = model.leftPhoto { list.append(p) }
        let m = model.currentMatches, same = model.currentSame
        if m.indices.contains(model.matchIndex) { list.append(m[model.matchIndex].photo) }
        for d in [1, -1] where m.indices.contains(model.matchIndex + d) { list.append(m[model.matchIndex + d].photo) }
        for d in [1, -1] where same.indices.contains(model.leftIndex + d) { list.append(same[model.leftIndex + d].photo) }
        if let n = model.photo(at: model.current + 1) { list.append(n) }
        var keys = Set(list.map { pipe.previewKey($0, raw: model.showRAW, full: false) })
        for p in list.prefix(2) { keys.insert(pipe.previewKey(p, raw: model.showRAW, full: true)) }
        pipe.setWanted(keys)
        for (i, p) in list.enumerated() { pipe.preview(p, raw: model.showRAW, full: false, urgent: i < 2) }
    }
}

/// Top-right of a frame: the time the camera recorded, and the corrected time if its clock was off.
struct TimeBadge: View {
    @Environment(AppModel.self) private var model
    let photo: Photo
    var body: some View {
        let off = model.offset(for: photo.meta?.camera ?? "")
        VStack(alignment: .trailing, spacing: 1) {
            if let d = photo.meta?.date {
                Label(MatchView.time.string(from: d), systemImage: "clock")
                    .font(.callout.weight(.semibold)).monospacedDigit()
                if off != 0 {
                    Text("= \(MatchView.time.string(from: d.addingTimeInterval(off))) on the main clock")
                        .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Text(photo.meta?.camera ?? photo.source.title).font(.caption2).foregroundStyle(.secondary)
        }
        .lineLimit(1).fixedSize()
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
        .environment(\.colorScheme, .dark)
        .padding(10)
        .allowsHitTesting(false)
    }
}

/// The link between the two frames: both camera times and how far apart they really are.
struct LinkBar: View {
    @Environment(AppModel.self) private var model
    let left: Photo?
    let right: Photo?
    var body: some View {
        HStack(spacing: 10) {
            side(left, alignment: .trailing)
            Image(systemName: "arrow.left.and.right").font(.callout.weight(.bold)).foregroundStyle(.secondary)
            side(right, alignment: .leading)
            if let l = left, let r = right, let a = model.adjustedTime(l), let b = model.adjustedTime(r) {
                let gap = b - a
                Text(abs(gap) < 1 ? "same second" : "\(MatchView.deltaText(gap)) apart")
                    .font(.callout.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Capsule().fill(abs(gap) <= 10 ? Color.green.opacity(0.35) : abs(gap) <= 60 ? Color.yellow.opacity(0.3) : Color.orange.opacity(0.3)))
                let l = model.offset(for: l.meta?.camera ?? ""), rr = model.offset(for: r.meta?.camera ?? "")
                if l != 0 || rr != 0 {
                    Text("after clock fix").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(Color(white: 0.1))
    }

    @ViewBuilder private func side(_ p: Photo?, alignment: HorizontalAlignment) -> some View {
        if let p, let d = p.meta?.date {
            HStack(spacing: 5) {
                Text(p.source.title).foregroundStyle(.secondary)
                Text(MatchView.time.string(from: d)).fontWeight(.semibold).monospacedDigit()
            }
            .font(.callout)
        } else {
            Text("—").foregroundStyle(.secondary)
        }
    }
}

struct MatchControls: View {
    @Environment(AppModel.self) private var model
    let count: Int
    let other: Source
    @State private var showClocks = false

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 12) {
            Text("Showing shots within").font(.callout).foregroundStyle(.secondary)
            Picker("", selection: $model.matchWindow) {
                ForEach(MatchView.windows, id: \.self) { Text("±" + MatchView.windowText($0)).tag($0) }
            }
            .labelsHidden().frame(width: 90)
            Button("Camera clocks…") { showClocks = true }
                .popover(isPresented: $showClocks) { ClockOffsets().padding() }
            Spacer()
            Text("↑ ↓ step the highlighted side · Tab switch side · ← → next photo · P / X decide")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }
}

/// Camera clock corrections: detected automatically, adjustable by hand.
struct ClockOffsets: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Camera clocks").font(.headline)
            Text("Each camera's clock was compared with the main traditional camera by lining up when both photographers shot. If a moment still looks off, shift that camera.")
                .font(.caption).foregroundStyle(.secondary).frame(width: 380, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(model.cameras, id: \.self) { cam in
                let v = model.offset(for: cam)
                let manual = model.clockOffsets[cam] != nil
                let auto = model.autoOffsets[cam]
                HStack {
                    Text(cam).frame(width: 150, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(v == 0 ? "no shift" : MatchView.deltaText(v)).monospacedDigit()
                        Text(manual ? "set by you" : auto != nil ? "detected" : "").font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(width: 90, alignment: .trailing)
                    Stepper("", onIncrement: { set(cam, v + 10) }, onDecrement: { set(cam, v - 10) }).labelsHidden()
                    Menu("More") {
                        Button("+1 minute") { set(cam, v + 60) }
                        Button("−1 minute") { set(cam, v - 60) }
                        Button("+1 day") { set(cam, v + 86400) }
                        Button("−1 day") { set(cam, v - 86400) }
                        Button("+30 days") { set(cam, v + 30 * 86400) }
                        Button("−30 days") { set(cam, v - 30 * 86400) }
                        Divider()
                        Button(auto != nil ? "Back to detected (\(MatchView.deltaText(auto!)))" : "Reset") { clear(cam) }
                    }
                    .frame(width: 80)
                }
            }
        }
    }
    private func set(_ cam: String, _ v: Double) {
        var o = model.clockOffsets
        o[cam] = v
        model.clockOffsets = o
        model.resetMatch()
    }
    private func clear(_ cam: String) {
        var o = model.clockOffsets
        o[cam] = nil
        model.clockOffsets = o
        model.resetMatch()
    }
}

struct MatchStrip: View {
    @Environment(AppModel.self) private var model
    let title: String
    let matches: [(photo: Photo, delta: Double)]
    let selected: Int
    let focused: Bool
    let anchor: Photo?
    let onSelect: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle().fill(focused ? Color.accentColor : .clear).frame(width: 7, height: 7)
                Text("\(title) · \(matches.count)").font(.caption.weight(.semibold))
                    .foregroundStyle(focused ? .primary : .secondary)
            }
            .padding(.leading, 10).padding(.top, 4)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: true) {
                    LazyHStack(spacing: 4) {
                        ForEach(Array(matches.enumerated()), id: \.element.photo.id) { i, m in
                            cell(i, m)
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .onChange(of: selected) { _, i in scroll(proxy, i, animated: true) }
                .onChange(of: model.current) { scroll(proxy, selected, animated: false) }
                .onAppear { scroll(proxy, selected, animated: false) }
            }
        }
        .frame(maxWidth: .infinity)
        .background(focused ? Color.accentColor.opacity(0.06) : .clear)
    }

    private func scroll(_ proxy: ScrollViewProxy, _ i: Int, animated: Bool) {
        guard matches.indices.contains(i) else { return }
        let id = matches[i].photo.id
        if animated { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id, anchor: .center) } }
        else { proxy.scrollTo(id, anchor: .center) }
    }

    private func cell(_ i: Int, _ m: (photo: Photo, delta: Double)) -> some View {
        let isSel = i == selected
        let mark = model.mark(m.photo)
        // Δt against the photo now shown on the left, so both strips read on the same scale.
        let d: Double = {
            guard let a = anchor.flatMap(model.adjustedTime), let b = model.adjustedTime(m.photo) else { return m.delta }
            return b - a
        }()
        return VStack(spacing: 2) {
            ThumbImage(photo: m.photo, rotation: mark.rotation)
                .frame(width: 96, height: 64)
                .opacity(mark.flag == .reject ? 0.35 : 1)
                .overlay(alignment: .topLeading) { flagBadge(mark) }
            Text(abs(d) < 0.5 ? "this one" : MatchView.deltaText(d)).font(.caption2.weight(.semibold)).monospacedDigit()
                .foregroundStyle(isSel ? .primary : .secondary)
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 6).fill(isSel ? Color.accentColor.opacity(0.35) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isSel ? Color.accentColor : .clear, lineWidth: 2))
        .id(m.photo.id)
        .onTapGesture { onSelect(i) }
    }

    @ViewBuilder private func flagBadge(_ m: Mark) -> some View {
        switch m.flag {
        case .pick:
            Text(m.album == .family ? "✓ F" : "✓ C").font(.caption2.weight(.heavy)).foregroundStyle(.white)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(Capsule().fill(m.album == .family ? Color.blue : Color.pink)).padding(3)
        case .reject:
            Text("✕").font(.caption2.weight(.heavy)).foregroundStyle(.white)
                .padding(.horizontal, 4).padding(.vertical, 1).background(Capsule().fill(Color.red)).padding(3)
        case .none: EmptyView()
        }
    }
}

/// SwiftUI thumbnail from the shared cache, rotated as the reviewer set it.
struct ThumbImage: View {
    let photo: Photo
    let rotation: Int
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Color.white.opacity(0.04)
            if let image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit) }
        }
        .task(id: "\(photo.id)|\(rotation)") {
            let p = photo, r = rotation
            image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let img = ImagePipeline.shared.loadThumb(p) else { return nil }
                return r == 0 ? img : rotated(img, degrees: r)
            }.value
        }
    }
}

/// Rotates a small image clockwise by 90/180/270 degrees.
func rotated(_ img: CGImage, degrees: Int) -> CGImage? {
    let quarter = degrees % 180 != 0
    let w = quarter ? img.height : img.width, h = quarter ? img.width : img.height
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
    ctx.rotate(by: -CGFloat(degrees) * .pi / 180)
    ctx.draw(img, in: CGRect(x: -CGFloat(img.width) / 2, y: -CGFloat(img.height) / 2, width: CGFloat(img.width), height: CGFloat(img.height)))
    return ctx.makeImage()
}

import AppKit
import SwiftUI

/// Thumbnail cell: image, file name, pick/reject badge, album tag, stars. All layers, no drawRect.
final class ThumbCell: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("ThumbCell")
    private let card = CALayer()
    private let imageLayer = CALayer()
    private let nameLayer = CATextLayer()
    private let badge = CATextLayer()
    private let albumTag = CATextLayer()
    private let starsLayer = CATextLayer()
    private let rawTag = CATextLayer()
    private let shootTag = CATextLayer()
    private var op: Operation?
    private(set) var photoID: String?
    var compact = false
    private var rotation = 0
    var onClick: ((NSEvent) -> Void)?
    var position = 0

    override func loadView() {
        let v = ClickView()
        v.wantsLayer = true
        v.onMouseDown = { [weak self] e in
            guard let self else { return }
            self.onClick?(e)
        }
        view = v
        let root = v.layer!
        card.cornerRadius = 7
        card.borderWidth = 0
        root.addSublayer(card)
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.minificationFilter = .trilinear
        card.addSublayer(imageLayer)
        for t in [nameLayer, badge, albumTag, starsLayer, rawTag, shootTag] {
            t.contentsScale = 2
            t.alignmentMode = .center
            t.truncationMode = .middle
            card.addSublayer(t)
        }
        nameLayer.fontSize = 11
        nameLayer.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        nameLayer.foregroundColor = NSColor.secondaryLabelColor.cgColor
        badge.fontSize = 13
        badge.font = NSFont.systemFont(ofSize: 13, weight: .heavy)
        badge.foregroundColor = NSColor.white.cgColor
        badge.cornerRadius = 11
        albumTag.fontSize = 10
        albumTag.font = NSFont.systemFont(ofSize: 10, weight: .bold)
        albumTag.foregroundColor = NSColor.white.cgColor
        albumTag.cornerRadius = 4
        starsLayer.fontSize = 11
        starsLayer.foregroundColor = NSColor.systemYellow.cgColor
        starsLayer.alignmentMode = .right
        rawTag.fontSize = 8.5
        rawTag.font = NSFont.systemFont(ofSize: 8.5, weight: .bold)
        rawTag.foregroundColor = NSColor.white.withAlphaComponent(0.9).cgColor
        rawTag.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
        rawTag.cornerRadius = 3
        rawTag.string = "RAW"
        shootTag.fontSize = 9
        shootTag.font = NSFont.systemFont(ofSize: 9, weight: .bold)
        shootTag.foregroundColor = NSColor.white.cgColor
        shootTag.backgroundColor = NSColor.systemPurple.cgColor
        shootTag.cornerRadius = 3
        shootTag.string = "SHOOT"
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutLayers()
    }

    private func layoutLayers() {
        let scale = view.window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = view.bounds
        card.frame = b.insetBy(dx: 3, dy: 3)
        let labelH: CGFloat = compact ? 0 : 18
        let c = card.bounds
        let r = CGRect(x: 6, y: labelH + 4, width: c.width - 12, height: c.height - labelH - 10)
        let quarter = rotation % 180 != 0
        imageLayer.transform = CATransform3DMakeRotation(-CGFloat(rotation) * .pi / 180, 0, 0, 1)
        imageLayer.bounds = CGRect(x: 0, y: 0, width: quarter ? r.height : r.width, height: quarter ? r.width : r.height)
        imageLayer.position = CGPoint(x: r.midX, y: r.midY)
        nameLayer.frame = CGRect(x: 4, y: 3, width: c.width - 8, height: 15)
        nameLayer.isHidden = compact
        badge.frame = CGRect(x: 9, y: c.height - 31, width: 22, height: 22)
        albumTag.frame = CGRect(x: c.width - 27, y: c.height - 27, width: 18, height: 16)
        starsLayer.frame = CGRect(x: c.width - 70, y: labelH + 7, width: 62, height: 14)
        rawTag.frame = CGRect(x: 9, y: labelH + 8, width: 26, height: 12)
        shootTag.frame = CGRect(x: compact ? 4 : 39, y: labelH + 8, width: 40, height: 12)
        rawTag.isHidden = rawTag.isHidden || compact || c.width < 110
        for t in [nameLayer, badge, albumTag, starsLayer, rawTag, shootTag] { t.contentsScale = scale }
        // Badge text is vertically centred by nudging the layer's text baseline.
        CATransaction.commit()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        op?.cancel()
        op = nil
        photoID = nil
        imageLayer.contents = nil
    }

    func configure(_ p: Photo, mark: Mark, current: Bool, selected: Bool = false) {
        if photoID != p.id {
            photoID = p.id
            op?.cancel()
            if let img = ImagePipeline.shared.cachedThumb(p) {
                imageLayer.contents = img
            } else {
                imageLayer.contents = nil
                let id = p.id
                op = ImagePipeline.shared.thumb(p) { [weak self] img in
                    guard let self, self.photoID == id else { return }
                    let t = CATransition(); t.duration = 0.12
                    self.imageLayer.add(t, forKey: "fade")
                    self.imageLayer.contents = img
                }
            }
            nameLayer.string = p.name
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        card.backgroundColor = (current || selected)
            ? NSColor.controlAccentColor.withAlphaComponent(current ? (dark ? 0.32 : 0.22) : (dark ? 0.22 : 0.15)).cgColor
            : (dark ? NSColor.white.withAlphaComponent(0.05) : NSColor.black.withAlphaComponent(0.05)).cgColor
        card.borderColor = (current ? NSColor.controlAccentColor : NSColor.controlAccentColor.withAlphaComponent(0.7)).cgColor
        card.borderWidth = current ? 3 : (selected ? 2 : 0)
        imageLayer.opacity = mark.flag == .reject ? 0.32 : 1
        switch mark.flag {
        case .pick:
            badge.isHidden = false
            badge.string = "✓"
            badge.backgroundColor = NSColor.systemGreen.cgColor
            albumTag.isHidden = false
            albumTag.string = mark.album == .family ? "F" : "C"
            albumTag.backgroundColor = (mark.album == .family ? NSColor.systemBlue : NSColor.systemPink).cgColor
        case .reject:
            badge.isHidden = false
            badge.string = "✕"
            badge.backgroundColor = NSColor.systemRed.cgColor
            albumTag.isHidden = true
        case .none:
            badge.isHidden = true
            albumTag.isHidden = true
        }
        rotation = mark.rotation
        starsLayer.string = mark.stars > 0 ? String(repeating: "★", count: mark.stars) : ""
        rawTag.isHidden = !p.hasRaw
        shootTag.isHidden = !mark.shoot
        CATransaction.commit()
        layoutLayers()
    }
}

final class ClickView: NSView {
    var onMouseDown: ((NSEvent) -> Void)?
    override func mouseDown(with event: NSEvent) { onMouseDown?(event) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Grid (vertical) or filmstrip (horizontal) over `model.visible`.
struct ThumbStrip: NSViewRepresentable {
    let model: AppModel
    let horizontal: Bool
    let size: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(model: model, horizontal: horizontal) }

    func makeNSView(context: Context) -> NSScrollView {
        let c = context.coordinator
        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = horizontal ? .horizontal : .vertical
        layout.minimumInteritemSpacing = horizontal ? 2 : 4
        layout.minimumLineSpacing = horizontal ? 2 : 4
        layout.sectionInset = horizontal ? NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
                                         : NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        let cv = NSCollectionView()
        cv.collectionViewLayout = layout
        cv.isSelectable = false
        cv.backgroundColors = [.clear]
        cv.register(ThumbCell.self, forItemWithIdentifier: ThumbCell.id)
        cv.dataSource = c
        cv.delegate = c
        let scroll = NSScrollView()
        scroll.documentView = cv
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = !horizontal
        scroll.hasHorizontalScroller = horizontal
        scroll.autohidesScrollers = true
        c.collection = cv
        c.layout = layout
        c.observe()
        // Re-measure columns whenever the visible width changes (window resize, sidebar/inspector toggles).
        scroll.contentView.postsFrameChangedNotifications = true
        c.tokens.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                                                               object: scroll.contentView, queue: .main) { [weak c] _ in
            c?.apply(size: nil)
        })
        c.apply(size: size)
        DispatchQueue.main.async { c.scrollToCurrent(animated: false, center: true) }
        return scroll
    }

    func updateNSView(_ v: NSScrollView, context: Context) {
        context.coordinator.apply(size: size)
    }

    static func dismantleNSView(_ v: NSScrollView, coordinator: Coordinator) {
        coordinator.tokens.forEach(NotificationCenter.default.removeObserver)
    }

    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
        let model: AppModel
        let horizontal: Bool
        weak var collection: NSCollectionView?
        weak var layout: NSCollectionViewFlowLayout?
        var tokens: [NSObjectProtocol] = []
        private var size: CGFloat = 0
        private var lastWidth: CGFloat = 0

        init(model: AppModel, horizontal: Bool) { self.model = model; self.horizontal = horizontal }

        func observe() {
            let nc = NotificationCenter.default
            tokens.append(nc.addObserver(forName: .visibleChanged, object: model, queue: .main) { [weak self] _ in
                self?.collection?.reloadData()
                self?.scrollToCurrent(animated: false, center: true)
            })
            tokens.append(nc.addObserver(forName: .marksChanged, object: model, queue: .main) { [weak self] n in
                guard let self, let ids = n.userInfo?["ids"] as? Set<String> else { return }
                for id in ids { if let pos = self.model.position(of: id) { self.refresh(pos) } }
            })
            tokens.append(nc.addObserver(forName: .currentChanged, object: model, queue: .main) { [weak self] n in
                guard let self else { return }
                if let old = n.userInfo?["old"] as? Int { self.refresh(old) }
                if let new = n.userInfo?["new"] as? Int { self.refresh(new) }
                self.scrollToCurrent(animated: false, center: self.horizontal)
            })
        }

        func apply(size newSize: CGFloat?) {
            guard let layout, let cv = collection else { return }
            let size = newSize ?? self.size
            let width = cv.enclosingScrollView?.contentSize.width ?? 0
            guard size > 0, width > 40 || horizontal else { self.size = size; return }
            guard size != self.size || width != lastWidth else { return }
            self.size = size
            lastWidth = width
            if horizontal {
                layout.itemSize = NSSize(width: size * 1.25, height: size)
            } else {
                // Stretch items so columns fill the width exactly; report the column count for ↑/↓.
                let inner = max(0, width - 24)
                let cols = max(1, Int((inner + 4) / (size + 4)))
                let w = floor((inner - CGFloat(cols - 1) * 4) / CGFloat(cols))
                layout.itemSize = NSSize(width: w, height: floor(w * 0.82) + 20)
                model.gridColumns = cols
            }
            layout.invalidateLayout()
            if !horizontal { DispatchQueue.main.async { self.scrollToCurrent(animated: false, center: false) } }
        }

        func refresh(_ pos: Int) {
            guard let cv = collection, pos >= 0, pos < model.akCount,
                  let cell = cv.item(at: IndexPath(item: pos, section: 0)) as? ThumbCell,
                  let p = model.akPhoto(at: pos) else { return }
            cell.configure(p, mark: model.akMark(p), current: pos == model.akCurrent, selected: model.akSelected(p))
        }

        func scrollToCurrent(animated: Bool, center: Bool) {
            guard let cv = collection, (0..<model.akCount).contains(model.akCurrent) else { return }
            let ip = IndexPath(item: model.akCurrent, section: 0)
            cv.layoutSubtreeIfNeeded()
            guard let attrs = cv.layoutAttributesForItem(at: ip) else { return }
            let visibleRect = cv.visibleRect
            if !center && visibleRect.insetBy(dx: 0, dy: 8).contains(attrs.frame) { return }
            if center || !visibleRect.intersects(attrs.frame) {
                var r = visibleRect
                if horizontal { r.origin.x = attrs.frame.midX - r.width / 2 } else { r.origin.y = attrs.frame.midY - r.height / 2 }
                let maxX = max(0, cv.frame.width - r.width), maxY = max(0, cv.frame.height - r.height)
                r.origin.x = min(max(0, r.origin.x), maxX)
                r.origin.y = min(max(0, r.origin.y), maxY)
                if animated { cv.animator().scroll(r.origin) } else { cv.scroll(r.origin) }
            } else {
                cv.scrollToItems(at: [ip], scrollPosition: horizontal ? .nearestVerticalEdge : .nearestHorizontalEdge)
            }
        }

        func collectionView(_ cv: NSCollectionView, numberOfItemsInSection section: Int) -> Int { model.akCount }

        func collectionView(_ cv: NSCollectionView, itemForRepresentedObjectAt ip: IndexPath) -> NSCollectionViewItem {
            let cell = cv.makeItem(withIdentifier: ThumbCell.id, for: ip) as! ThumbCell
            cell.compact = horizontal
            cell.position = ip.item
            cell.onClick = { [weak self, weak cell] e in
                guard let self, let cell else { return }
                let f = e.modifierFlags
                self.model.click(cell.position, command: f.contains(.command), shift: f.contains(.shift))
                if e.clickCount >= 2, !self.horizontal, !f.contains(.command), !f.contains(.shift) { self.model.mode = .loupe }
            }
            if let p = model.akPhoto(at: ip.item) {
                cell.configure(p, mark: model.akMark(p), current: ip.item == model.akCurrent, selected: model.akSelected(p))
            }
            return cell
        }
    }
}

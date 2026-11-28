import AppKit
import SwiftUI

/// Zoom state shared between compare panes: 0 = fit, otherwise magnification relative to 1:1,
/// with the view centre as a fraction of the image.
struct ZoomState: Equatable {
    var zoom: CGFloat = 0
    var center = CGPoint(x: 0.5, y: 0.5)
}

/// Shows one photo. Fit to window, or zoomed with pan. Layer-backed: no redraw cost while panning.
final class ZoomView: NSView {
    private let imageLayer = CALayer()
    private(set) var image: CGImage?
    private var pixelSize = CGSize.zero
    private var state = ZoomState()
    /// View-only rotation in degrees. Layout works in the rotated ("shown") size.
    var rotation = 0 {
        didSet { if rotation != oldValue { state = ZoomState(); layoutImage() } }
    }
    private var quarter: Bool { rotation % 180 != 0 }
    private var shown: CGSize { quarter ? CGSize(width: pixelSize.height, height: pixelSize.width) : pixelSize }
    private var downPoint: NSPoint?
    private var dragged = false
    var onZoomChange: ((ZoomState) -> Void)?
    var onNeedsFullRes: (() -> Void)?
    var onClick: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        imageLayer.contentsGravity = .resize
        imageLayer.minificationFilter = .trilinear
        imageLayer.magnificationFilter = .linear
        imageLayer.shadowColor = NSColor.black.cgColor
        imageLayer.shadowOpacity = 0.45
        imageLayer.shadowRadius = 14
        imageLayer.shadowOffset = .zero
        layer?.addSublayer(imageLayer)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var isZoomed: Bool { state.zoom > 0 }

    /// `pixels` is the photo's full oriented size, so a low-res preview still zooms to true 1:1.
    func show(_ img: CGImage?, pixels: CGSize) {
        image = img
        pixelSize = pixels.width > 0 ? pixels : CGSize(width: img?.width ?? 0, height: img?.height ?? 0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = img
        imageLayer.isHidden = img == nil
        CATransaction.commit()
        layoutImage()
        requestFullResIfNeeded()
    }

    func apply(_ s: ZoomState) {
        guard s != state else { return }
        state = s
        layoutImage()
        requestFullResIfNeeded()
    }

    private var backing: CGFloat { window?.backingScaleFactor ?? 2 }
    private var fitScale: CGFloat {
        guard shown.width > 0, shown.height > 0 else { return 1 }
        let b = bounds.insetBy(dx: 12, dy: 12)
        return max(0.0001, min(b.width / shown.width, b.height / shown.height))
    }
    /// Points per image pixel at 1:1 (one image pixel per screen pixel).
    private var oneToOne: CGFloat { 1 / backing }
    private var scale: CGFloat { state.zoom > 0 ? oneToOne * state.zoom : fitScale }

    override func layout() {
        super.layout()
        layoutImage()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        imageLayer.contentsScale = backing
        layoutImage()
    }

    private func layoutImage() {
        guard shown.width > 0 else { return }
        let s = scale
        let w = shown.width * s, h = shown.height * s
        var x = bounds.midX - w / 2, y = bounds.midY - h / 2
        if state.zoom > 0 {
            x = bounds.midX - state.center.x * w
            y = bounds.midY - state.center.y * h
            if w <= bounds.width { x = bounds.midX - w / 2 } else { x = min(0, max(bounds.width - w, x)) }
            if h <= bounds.height { y = bounds.midY - h / 2 } else { y = min(0, max(bounds.height - h, y)) }
        }
        let f = CGRect(x: x, y: y, width: w, height: h).integral
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Rotate via the layer transform: bounds are the unrotated size, position is the shown frame's centre.
        imageLayer.transform = CATransform3DMakeRotation(CGFloat(rotation) * .pi / 180, 0, 0, 1)
        imageLayer.bounds = CGRect(x: 0, y: 0, width: quarter ? f.height : f.width, height: quarter ? f.width : f.height)
        imageLayer.position = CGPoint(x: f.midX, y: f.midY)
        imageLayer.shadowOpacity = state.zoom > 0 ? 0 : 0.45
        CATransaction.commit()
    }

    private func clampCenter() {
        let s = scale
        let w = shown.width * s, h = shown.height * s
        guard w > 0, h > 0 else { return }
        let hx = min(0.5, bounds.width / 2 / w), hy = min(0.5, bounds.height / 2 / h)
        state.center.x = min(1 - hx, max(hx, state.center.x))
        state.center.y = min(1 - hy, max(hy, state.center.y))
    }

    private func changed() {
        clampCenter()
        layoutImage()
        onZoomChange?(state)
        requestFullResIfNeeded()
    }

    private func requestFullResIfNeeded() {
        guard state.zoom > 0, let img = image else { return }
        if CGFloat(max(img.width, img.height)) < max(pixelSize.width, pixelSize.height) * 0.99 { onNeedsFullRes?() }
    }

    /// Image fraction under a point in view coordinates.
    private func fraction(at p: NSPoint) -> CGPoint {
        let f = imageLayer.frame
        guard f.width > 0, f.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: min(1, max(0, (p.x - f.minX) / f.width)), y: min(1, max(0, (p.y - f.minY) / f.height)))
    }

    /// Fit ↔ 1:1. Zooming in keeps the clicked spot under the pointer.
    func toggleZoom(at viewPoint: NSPoint? = nil) {
        if state.zoom > 0 {
            state.zoom = 0
            state.center = CGPoint(x: 0.5, y: 0.5)
        } else {
            let p = viewPoint ?? NSPoint(x: bounds.midX, y: bounds.midY)
            let frac = fraction(at: p)
            state.zoom = 1
            let w = shown.width * scale, h = shown.height * scale
            state.center = CGPoint(x: frac.x + (bounds.midX - p.x) / w, y: frac.y + (bounds.midY - p.y) / h)
        }
        changed()
    }

    override func mouseDown(with event: NSEvent) {
        downPoint = convert(event.locationInWindow, from: nil)
        dragged = false
        if state.zoom > 0 { NSCursor.closedHand.push() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let d = downPoint else { return }
        let p = convert(event.locationInWindow, from: nil)
        if hypot(p.x - d.x, p.y - d.y) > 3 { dragged = true }
        guard state.zoom > 0, dragged else { return }
        let w = shown.width * scale, h = shown.height * scale
        state.center.x -= event.deltaX / w
        state.center.y -= event.deltaY / h
        changed()
    }

    override func mouseUp(with event: NSEvent) {
        if state.zoom > 0 { NSCursor.pop() }
        defer { downPoint = nil }
        guard !dragged else { return }
        onClick?()
        toggleZoom(at: convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        guard state.zoom > 0 else { super.scrollWheel(with: event); return }
        let w = shown.width * scale, h = shown.height * scale
        let k: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        state.center.x -= event.scrollingDeltaX * k / w
        state.center.y -= event.scrollingDeltaY * k / h
        changed()
    }

    override func magnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let before = fraction(at: p)
        let current = state.zoom > 0 ? state.zoom : fitScale / oneToOne
        let next = min(4, current * (1 + event.magnification))
        if next <= fitScale / oneToOne {
            state.zoom = 0
            state.center = CGPoint(x: 0.5, y: 0.5)
        } else {
            state.zoom = next
            let w = shown.width * scale, h = shown.height * scale
            state.center = CGPoint(x: before.x + (bounds.midX - p.x) / w, y: before.y + (bounds.midY - p.y) / h)
        }
        changed()
    }

    override func resetCursorRects() {
        if state.zoom > 0 { addCursorRect(bounds, cursor: .openHand) }
    }
}

// MARK: - SwiftUI bridge

/// One photo pane. Loads the screen preview at once, the full-resolution file only when zoomed.
struct PhotoPane: NSViewRepresentable {
    let photo: Photo?
    let raw: Bool
    var rotation = 0
    var reloadToken = 0
    @Binding var zoom: ZoomState
    var onClick: () -> Void = {}

    final class Coordinator {
        var photoID: String?
        var raw = false
        var hasFull = false
        var reloadToken = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ZoomView {
        let v = ZoomView(frame: .zero)
        return v
    }

    func updateNSView(_ v: ZoomView, context: Context) {
        let c = context.coordinator
        v.onClick = onClick
        v.rotation = rotation
        v.onZoomChange = { s in DispatchQueue.main.async { if zoom != s { zoom = s } } }
        guard let photo else {
            c.photoID = nil
            v.show(nil, pixels: .zero)
            return
        }
        let pixels = CGSize(width: photo.meta?.width ?? 0, height: photo.meta?.height ?? 0)
        let pipe = ImagePipeline.shared
        let wantRaw = raw && photo.hasRaw
        if c.photoID != photo.id || c.raw != wantRaw || c.reloadToken != reloadToken {
            c.reloadToken = reloadToken
            c.photoID = photo.id
            c.raw = wantRaw
            c.hasFull = false
            let id = photo.id
            // Best image available right now: full → screen preview → thumbnail. Never a blank frame.
            let full = pipe.cachedPreview(pipe.previewKey(photo, raw: wantRaw, full: true))
            let screen = pipe.cachedPreview(pipe.previewKey(photo, raw: wantRaw, full: false))
            let fallback = wantRaw ? pipe.cachedPreview(pipe.previewKey(photo, raw: false, full: false)) : nil
            v.show(full ?? screen ?? fallback ?? pipe.cachedThumb(photo), pixels: pixels)
            v.apply(zoom)
            if full != nil { c.hasFull = true }
            if screen == nil && full == nil {
                pipe.preview(photo, raw: wantRaw, full: false, urgent: true) { img in
                    if img == nil { appModel.checkDrive() }
                    guard c.photoID == id, c.raw == wantRaw, !c.hasFull, let img else { return }
                    v.show(img, pixels: pixels)
                }
            }
        } else {
            v.apply(zoom)
        }
        v.onNeedsFullRes = {
            guard !c.hasFull else { return }
            let id = photo.id
            pipe.preview(photo, raw: wantRaw, full: true, urgent: true) { img in
                guard c.photoID == id, c.raw == wantRaw, let img else { return }
                c.hasFull = true
                v.show(img, pixels: pixels)
            }
        }
        if zoom.zoom > 0 { v.onNeedsFullRes?() }
    }
}

import AppKit
import SwiftUI

let appModel = AppModel()

@main
struct AlbumPickerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        if CommandLine.arguments.contains("--selftest") {
            SelfTest.run()
            exit(0)
        }
    }

    var body: some Scene {
        Window("Album Picker", id: "main") {
            ContentView()
                .environment(appModel)
                .frame(minWidth: 1100, minHeight: 680)
        }
        .defaultSize(width: 1500, height: 940)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Photos Folder…") { openFolderPanel(appModel) }.keyboardShortcut("o")
            }
            CommandGroup(after: .newItem) {
                Divider()
                Button("Export Picks…") { appModel.showExport = true }.keyboardShortcut("e")
                    .disabled(appModel.stats.picked == 0 || appModel.driveMissing)
                Button("Import Couple Selection…") { importSelectionPanel(appModel) }.keyboardShortcut("i", modifiers: [.command, .shift])
                    .disabled(appModel.state != .ready)
            }
            CommandGroup(after: .pasteboard) {
                Button("Select All Photos") {
                    if let w = NSApp.keyWindow, w.firstResponder is NSText {
                        NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
                    } else {
                        appModel.selectAll()
                    }
                }
                .keyboardShortcut("a")
                Button("Deselect All") { appModel.clearSelection() }.keyboardShortcut("d")
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { appModel.undo() }.keyboardShortcut("z").disabled(!appModel.canUndo)
                Button("Redo") { appModel.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!appModel.canRedo)
            }
            CommandMenu("Photo") {
                Button("Pick") { appModel.pick() }
                Button("Reject") { appModel.reject() }
                Button("Clear Pick/Reject") { appModel.unflag() }
                Button("Move Pick to Other Album") { appModel.toggleAlbumOfPick() }
                Divider()
                Button("Next Not Reviewed") { appModel.nextUnreviewed() }
                Button("Go to Photo…") { focusSearch() }.keyboardShortcut("f")
            }
            CommandGroup(before: .toolbar) {
                Button("Grid") { appModel.mode = .grid }.keyboardShortcut("1")
                Button("Loupe") { appModel.mode = .loupe }.keyboardShortcut("2")
                Button("Compare") { appModel.mode = .compare }.keyboardShortcut("3")
                Button("Match Traditional ↔ Candid") { appModel.enterMatch() }.keyboardShortcut("4")
                Divider()
            }
            CommandGroup(replacing: .help) {
                Button("Keyboard Shortcuts") { appModel.showHelp = true }.keyboardShortcut("/", modifiers: [.command, .shift])
            }
        }
    }
}

func focusSearch() {
    // The toolbar "go to" field is the window's only NSSearchField.
    func find(_ v: NSView) -> NSSearchField? {
        if let s = v as? NSSearchField { return s }
        for sub in v.subviews { if let s = find(sub) { return s } }
        return nil
    }
    guard let w = NSApp.keyWindow ?? NSApp.mainWindow else { return }
    let roots = [w.contentView?.superview].compactMap { $0 }
    for r in roots { if let s = find(r) { w.makeFirstResponder(s); return } }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var monitor: Any?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        if let screen = NSScreen.screens.max(by: { $0.frame.width < $1.frame.width }) {
            ImagePipeline.shared.screenPixels = Int(max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            Keys.handle(e, appModel) ? nil : e
        }
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--open"), i + 1 < args.count {
            appModel.open(URL(fileURLWithPath: args[i + 1]))
        } else if let last = UserDefaults.standard.string(forKey: "lastRoot") {
            if FileManager.default.fileExists(atPath: last) {
                appModel.open(URL(fileURLWithPath: last))
            } else {
                appModel.pendingRoot = URL(fileURLWithPath: last)
            }
        }
    }

    func applicationWillTerminate(_ n: Notification) { appModel.flush() }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

enum Keys {
    /// Single-key shortcuts. Returns true when the key was used.
    static func handle(_ e: NSEvent, _ m: AppModel) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        guard mods.isEmpty, m.state == .ready else { return false }
        guard let w = NSApp.keyWindow, w.attachedSheet == nil, w.isMainWindow || w.title == "Album Picker" else { return false }
        if w.firstResponder is NSText { return false }   // typing in the search field
        if m.showHelp {
            if e.keyCode == 53 || e.charactersIgnoringModifiers == "?" || e.charactersIgnoringModifiers == "/" { m.showHelp = false }
            return true
        }
        let grid = m.mode == .grid
        let shift = e.modifierFlags.contains(.shift)
        let arrows: [UInt16: Int] = [123: -1, 124: 1, 126: grid ? -m.gridColumns : -1, 125: grid ? m.gridColumns : 1]
        if let d = arrows[e.keyCode], m.mode != .match || e.keyCode == 123 || e.keyCode == 124 {
            if shift { m.extend(to: m.current + d); return true }
            if !m.selection.isEmpty { m.clearSelection() }
        }
        if e.keyCode == 53, !m.selection.isEmpty { m.clearSelection(); return true }
        switch e.keyCode {
        case 123: m.move(-1); return true
        case 124: m.move(1); return true
        case 126: if m.mode == .match { m.stepMatch(-1) } else { m.move(grid ? -m.gridColumns : -1) }; return true
        case 125: if m.mode == .match { m.stepMatch(1) } else { m.move(grid ? m.gridColumns : 1) }; return true
        case 115: m.select(0); return true
        case 119: m.select(m.visible.count - 1); return true
        case 116: m.move(grid ? -m.gridColumns * 4 : -10); return true
        case 121: m.move(grid ? m.gridColumns * 4 : 10); return true
        case 36, 76: if grid { m.mode = .loupe }; return true
        case 53: if !grid { m.mode = .grid }; return true
        case 48: if m.mode == .compare || m.mode == .match { m.compareRight.toggle() }; return true
        case 49:
            if grid { m.mode = .loupe } else { NotificationCenter.default.post(name: .toggleZoom, object: nil) }
            return true
        default: break
        }
        guard let ch = e.charactersIgnoringModifiers?.lowercased(), ch.count == 1 else { return false }
        switch ch {
        case "p": m.pick()
        case "x": m.reject()
        case "u": m.unflag()
        case "1", "2", "3", "4", "5": m.setStars(Int(ch)!)
        case "0": if let p = m.actionPhoto, m.mark(p).stars > 0 { m.setStars(m.mark(p).stars) }
        case "t":
            m.target = m.target.other
            m.flashOut("Picking for \(m.target.title)", symbol: m.target == .family ? "person.3.fill" : "heart.fill", tint: .controlAccentColor)
        case "m": m.toggleAlbumOfPick()
        case "s": m.toggleShoot()
        case "]": m.rotate(clockwise: true)
        case "[": m.rotate(clockwise: false)
        case "n": m.nextUnreviewed()
        case "g": m.mode = .grid
        case "e": m.mode = .loupe
        case "c": m.mode = .compare; m.compareRight = false
        case "v": m.enterMatch()
        case "z": if !grid { NotificationCenter.default.post(name: .toggleZoom, object: nil) }
        case "r": m.showRAW.toggle(); m.flashOut(m.showRAW ? "Showing RAW" : "Showing JPG", symbol: "camera.aperture", tint: .systemOrange)
        case "i": m.showInfo.toggle()
        case "b": m.showFilmstrip.toggle()
        case "f": w.toggleFullScreen(nil)
        case "?", "/": m.showHelp = true
        default: return false
        }
        return true
    }
}

import SwiftUI
import Combine
import AppKit
import ProcInspectorCore

/// NSApplication-based entry point: proper GUI lifecycle, menu bar, dock icon.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var mainWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        // App draws its own phosphor-on-black theme; force dark appearance so
        // system controls (menu labels, pickers) don't render black-on-black.
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // Icon: generate a simple phosphor glyph if no bundle icon exists.
        if NSApp.applicationIconImage == nil {
            NSApp.applicationIconImage = makeIcon()
        }
        setupMainMenu()
        showMainWindow()
        maybeSnapshot()
    }

    /// Dev utility: PROCINSPECTOR_SNAPSHOT=/path/out.png renders the main
    /// window to PNG after telemetry warms up, then quits. Headless-safe —
    /// does not require screen-recording permission.
    private func maybeSnapshot() {
        guard let path = ProcessInfo.processInfo.environment["PROCINSPECTOR_SNAPSHOT"],
              !path.isEmpty else { return }
        let delay = ProcessInfo.processInfo.environment["PROCINSPECTOR_SNAPSHOT_DELAY"]
            .flatMap(TimeInterval.init) ?? 6
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let view = self?.mainWindow?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
            }
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    private func makeIcon() -> NSImage {
        let size = NSSize(width: 64, height: 64)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor(calibratedRed: 0.04, green: 0.04, blue: 0.04, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        let green = NSColor(calibratedRed: 0, green: 1, blue: 0.2, alpha: 1)
        green.setStroke()
        let path = NSBezierPath()
        path.lineWidth = 3
        path.move(to: NSPoint(x: 10, y: 44))
        path.line(to: NSPoint(x: 22, y: 30))
        path.line(to: NSPoint(x: 32, y: 40))
        path.line(to: NSPoint(x: 44, y: 18))
        path.line(to: NSPoint(x: 54, y: 26))
        path.stroke()
        img.unlockFocus()
        return img
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        // App menu
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Process Inspector", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Process Inspector", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)
        // Edit menu (copy/paste for text fields)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
    }

    func showMainWindow() {
        if mainWindow == nil {
            let hosting = NSHostingView(rootView: MainWindowView())
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = RootAccess.isRoot ? "Process Inspector [ROOT]" : "Process Inspector"
            window.contentView = hosting
            window.minSize = NSSize(width: 900, height: 500)
            window.appearance = NSAppearance(named: .darkAqua)
            // Persist frame (position + size) across launches.
            window.setFrameAutosaveName("ProcInspectorMain")
            if !window.setFrameUsingName("ProcInspectorMain", force: false) {
                window.center()
            }
            mainWindow = window
        }
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()

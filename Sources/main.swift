import AppKit
import SwiftUI
import ServiceManagement

let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "T3 Now"
let demo = CommandLine.arguments.contains("--demo")

/// The list under the menu bar icon. Takes keyboard input without activating the app, so the app you are in keeps focus.
final class DropDown: NSPanel {
    var onCancel: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel() }
    override func keyDown(with e: NSEvent) { e.keyCode == 53 ? onCancel() : super.keyDown(with: e) }   // Esc
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    let model = Model()
    let launched = Date()
    var item: NSStatusItem!
    var dropDown: DropDown?   // both exist only while shown, so a closed list costs nothing
    var panel: NSPanel?
    var outsideClicks: Any?
    var opened = Date.distantPast
    var lastApp: NSRunningApplication?   // the app you were in before this one

    /// Off: the list drops down from the menu bar. On: it is a window that stays on top.
    var floating: Bool {
        get { UserDefaults.standard.bool(forKey: "floatingWindow") }
        set { UserDefaults.standard.set(newValue, forKey: "floatingWindow") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.imagePosition = .imageLeading
        lastApp = NSWorkspace.shared.frontmostApplication
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app != .current else { return }
            self.lastApp = app
            // Opening from a launcher can briefly pass focus around.
            if Date().timeIntervalSince(self.opened) > 0.5 { self.closeDropDown() }
        }
        model.changed = { [weak self] in self?.badge() }
        if demo { model.loadDemo(); badge() } else { model.start() }
        if floating || demo { show() }
    }

    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if Date().timeIntervalSince(launched) < 1.5 { return false }   // stay quiet at login
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.show() }   // let the app switch finish first
        return false
    }

    func host() -> NSHostingController<ListView> {
        let h = NSHostingController(rootView: ListView(model: model))
        h.sizingOptions = [.preferredContentSize]
        return h
    }

    func show() {
        if demo { floating ? showPanel() : showDropDown(); return }
        model.appear { [self] in floating ? showPanel() : showDropDown() }
    }

    func showDropDown() {
        guard dropDown == nil else { return }
        opened = Date()
        let p = DropDown(contentRect: .init(x: 0, y: 0, width: 340, height: 120),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.onCancel = { [weak self] in self?.closeDropDown() }
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.cornerCurve = .continuous
        background.layer?.masksToBounds = true
        let list = host()
        list.view.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(list.view)
        NSLayoutConstraint.activate([
            list.view.topAnchor.constraint(equalTo: background.topAnchor),
            list.view.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            list.view.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            list.view.trailingAnchor.constraint(equalTo: background.trailingAnchor)])
        let controller = NSViewController()
        controller.view = background
        controller.addChild(list)
        p.contentViewController = controller
        p.delegate = self
        dropDown = p
        p.layoutIfNeeded()
        placeDropDown()
        p.makeKeyAndOrderFront(nil)
        p.invalidateShadow()
        item.button?.highlight(true)
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.closeDropDown()
        }
    }

    /// Centered under the icon, inside the screen. The top edge stays put when the content grows.
    func placeDropDown() {
        guard let p = dropDown else { return }
        let icon = item.button?.window?.frame
        guard let v = (item.button?.window?.screen ?? NSScreen.main)?.visibleFrame else { return }
        let x = min(max((icon?.midX ?? v.maxX) - p.frame.width / 2, v.minX + 8), v.maxX - p.frame.width - 8)
        p.setFrameTopLeftPoint(.init(x: x, y: v.maxY - 6))
    }

    func closeDropDown() {
        guard let p = dropDown else { return }
        dropDown = nil
        if let o = outsideClicks { NSEvent.removeMonitor(o); outsideClicks = nil }
        p.delegate = nil
        p.close()
        item.button?.highlight(false)
        model.disappear()
        if NSApp.isActive { lastApp?.activate() }   // only when a launcher activated us
    }

    func showPanel() {
        if let panel { panel.orderFrontRegardless(); return }
        let p = NSPanel(contentRect: .init(x: 0, y: 0, width: 340, height: 120),
                        styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
        p.title = appName
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentViewController = host()
        if !p.setFrameUsingName("List"), let v = NSScreen.main?.visibleFrame {
            p.setFrameTopLeftPoint(.init(x: v.maxX - 350, y: v.maxY - 12))
        }
        p.setFrameAutosaveName("List")
        p.delegate = self
        panel = p
        keepVisible()
        p.orderFrontRegardless()
    }
    func closePanel() { panel?.close() }
    func windowWillClose(_ n: Notification) {
        guard n.object as? NSPanel === panel else { return }
        panel?.delegate = nil
        panel = nil
        model.disappear()
    }
    func windowDidResize(_ n: Notification) { DispatchQueue.main.async { self.keepVisible(); self.placeDropDown(); self.dropDown?.invalidateShadow() } }
    /// The window grows with its content. Push it back if that takes it off the screen.
    func keepVisible() {
        guard let panel, let v = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        var o = panel.frame.origin
        o.y = min(max(o.y, v.minY + 8), v.maxY - panel.frame.height)
        o.x = min(max(o.x, v.minX), v.maxX - panel.frame.width)
        if o != panel.frame.origin { panel.setFrameOrigin(o) }
    }

    /// Bolt and number working, or a bubble and number waiting for you. Kept narrow: macOS hides wide items at the notch.
    func badge() {
        let asks = model.asking.count + model.questions.count
        let work = model.working.filter { $0.state != .queued }.count
        var text = "\(asks > 0 ? asks : work)"
        if case .rows = model.snap {} else { text = "–" }
        let tip = tr("\(asks) waiting for you, \(work) working", "\(asks) venter på svar, \(work) jobber")
        let img = NSImage(systemSymbolName: asks > 0 ? "exclamationmark.bubble.fill" : work > 0 ? "bolt.fill" : "bolt",
                          accessibilityDescription: tip)
        img?.isTemplate = true
        item.button?.image = img
        item.button?.title = text
        item.button?.toolTip = tip
    }

    @objc func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp { return menu() }
        if floating { panel != nil ? closePanel() : show() } else { dropDown != nil ? closeDropDown() : show() }
    }

    func menu() {
        closeDropDown()
        let m = NSMenu()
        func add(_ title: String, _ action: Selector, on: Bool) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self; i.state = on ? .on : .off
            m.addItem(i)
        }
        add(tr("Show as Window", "Vis som eget vindu"), #selector(toggleFloating), on: floating)
        add(tr("Start at Login", "Start ved innlogging"), #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled)
        m.addItem(.separator())
        m.addItem(withTitle: tr("Quit \(appName)", "Avslutt \(appName)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        m.delegate = self
        item.menu = m
        item.button?.performClick(nil)
    }
    func menuDidClose(_ m: NSMenu) { item.menu = nil }

    @objc func toggleFloating() {
        closeDropDown(); closePanel()
        floating.toggle()
        if floating { show() }
    }
    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSAlert(error: error).runModal() }
    }
}

if CommandLine.arguments.contains("--list") {   // print what the app sees, without starting it
    let t = Date(), store = Store()
    guard store.open() else { print("no database at \(userdata.path)"); exit(1) }
    if case .rows(let r) = store.live() { r.forEach { print($0.state, "|", $0.title, "|", $0.detail, "|", elapsed($0.since, Date())) } }
    else { print("unreadable format"); exit(1) }
    store.questions()?.forEach { print("question |", $0.title, "|", $0.text) }
    store.recent()?.prefix(12).forEach { print("recent |", $0.title, "|", elapsed($0.at, Date())) }
    print("ms:", Int(Date().timeIntervalSince(t) * 1000))
    exit(0)
}
let delegate = App()
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()

import AppKit
import SwiftUI
import ServiceManagement
import Carbon.HIToolbox

let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "T3 Now"
let demo = CommandLine.arguments.contains("--demo")

/// The list under the menu bar icon. Takes keyboard input without activating the app, so the app you are in keeps focus.
final class DropDown: NSPanel {
    var onCancel: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel() }
    override func keyDown(with e: NSEvent) { e.keyCode == 53 ? onCancel() : super.keyDown(with: e) }   // Esc
}

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = Model()
    let launched = Date()
    var item: NSStatusItem!
    var dropDown: DropDown?   // both exist only while shown, so a closed list costs nothing
    var panel: NSPanel?
    var outsideClicks: Any?
    var opened = Date.distantPast
    var lastApp: NSRunningApplication?   // the app you were in before this one
    var anchor: (x: CGFloat, screen: NSScreen)?   // where the list hangs

    /// Off: the list drops down from the menu bar. On: it is a window that stays on top.
    var floating: Bool {
        get { UserDefaults.standard.bool(forKey: "floatingWindow") }
        set { UserDefaults.standard.set(newValue, forKey: "floatingWindow") }
    }

    /// Hyper + T (⌃⌥⇧⌘T) opens and closes the list. Turn it off from the right-click menu.
    var hotKey: EventHotKeyRef?
    var hotKeyOn: Bool {
        get { UserDefaults.standard.object(forKey: "hotKey") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "hotKey") }
    }
    static var pressed: () -> Void = {}

    func setHotKey() {
        if let hotKey { UnregisterEventHotKey(hotKey); self.hotKey = nil }
        guard hotKeyOn, !demo else { return }
        var ref: EventHotKeyRef?
        let mods = UInt32(cmdKey | controlKey | optionKey | shiftKey)
        let rc = RegisterEventHotKey(UInt32(kVK_ANSI_T), mods, EventHotKeyID(signature: 0x5433_4E57, id: 1),
                                     GetApplicationEventTarget(), 0, &ref)
        if rc == noErr { hotKey = ref } else { NSLog("T3 Now: Hyper+T is taken (\(rc))") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { App.pressed() }
            return noErr
        }, 1, &spec, nil, nil)
        App.pressed = { [weak self] in self?.toggle() }
        setHotKey()

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])   // react to the press, like other menus
        item.button?.imagePosition = .imageLeading
        lastApp = NSWorkspace.shared.frontmostApplication
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app != .current else { return }
            self.lastApp = app
            // Close when you switch app from the keyboard. Apps also come forward on their own; that must not close the list.
            let typed = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
            if Date().timeIntervalSince(self.opened) > 0.5, typed < 1 { self.closeDropDown() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.closeDropDown() }
        threadOpened = { [weak self] in self?.closeDropDown(returnFocus: false) }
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
        floating ? showPanel() : showDropDown()
        if !demo { model.appear() }
    }

    func showDropDown() {
        guard dropDown == nil else { return }
        opened = Date()
        anchor = findAnchor()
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
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            // macOS also reports clicks on our own icon here. Those are handled in `clicked`.
            guard let self, !self.isOnIcon(e.locationInWindow) else { return }
            self.closeDropDown()
        }
    }

    /// The menu bar strip of a screen, also when the bar is hidden in full screen.
    func menuBar(_ s: NSScreen) -> NSRect {
        let h = max(NSStatusBar.system.thickness, s.safeAreaInsets.top, s.frame.maxY - s.visibleFrame.maxY)
        return NSRect(x: s.frame.minX, y: s.frame.maxY - h, width: s.frame.width, height: h + 1)
    }

    /// Every screen can show the icon, but AppKit only gives the position on one. Follow the pointer if it is on a menu bar.
    func findAnchor() -> (x: CGFloat, screen: NSScreen)? {
        let mouse = NSEvent.mouseLocation, icon = item.button?.window
        if let icon, let s = icon.screen, icon.frame.insetBy(dx: -2, dy: -8).contains(mouse) { return (icon.frame.midX, s) }
        if let e = NSApp.currentEvent, e.type == .leftMouseDown, let s = NSScreen.screens.first(where: { menuBar($0).contains(mouse) }) {
            return (mouse.x, s)
        }
        guard let s = icon?.screen ?? NSScreen.main else { return nil }
        return (icon?.frame.midX ?? s.visibleFrame.maxX, s)
    }

    /// Takes the spot that was clicked, in screen coordinates. The pointer may have moved on since.
    func isOnIcon(_ spot: NSPoint) -> Bool {
        guard let anchor else { return false }
        let half = (item.button?.window?.frame.width ?? 40) / 2 + 2
        return menuBar(anchor.screen).contains(spot) && abs(spot.x - anchor.x) <= half
    }

    /// Centered under the icon, inside the screen. The top edge stays put when the content grows.
    func placeDropDown() {
        guard let p = dropDown, let anchor else { return }
        let v = anchor.screen.visibleFrame
        let x = min(max(anchor.x - p.frame.width / 2, v.minX + 8), v.maxX - p.frame.width - 8)
        p.setFrameTopLeftPoint(.init(x: x, y: min(v.maxY, menuBar(anchor.screen).minY) - 6))
    }

    func closeDropDown(returnFocus: Bool = true) {
        guard let p = dropDown else { return }
        dropDown = nil
        if let o = outsideClicks { NSEvent.removeMonitor(o); outsideClicks = nil }
        p.delegate = nil
        p.close()
        item.button?.highlight(false)
        model.disappear()
        if returnFocus, NSApp.isActive { lastApp?.activate() }   // only when a launcher activated us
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
        let e = NSApp.currentEvent
        if e?.type == .rightMouseDown || e?.modifierFlags.contains(.control) == true { return menu() }
        toggle()
    }

    func toggle() {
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
        add(tr("Hyper + T Opens the List", "Hyper + T åpner listen"), #selector(toggleHotKey), on: hotKeyOn)
        add(tr("Start at Login", "Start ved innlogging"), #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled)
        m.addItem(.separator())
        m.addItem(withTitle: tr("Quit \(appName)", "Avslutt \(appName)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        // After this click is finished. Setting `item.menu` for one click instead would lose every second right-click.
        DispatchQueue.main.async { [self] in
            guard let b = item.button else { return }
            b.highlight(true)
            m.popUp(positioning: nil, at: NSPoint(x: 0, y: b.isFlipped ? b.bounds.maxY + 5 : b.bounds.minY - 5), in: b)
            b.highlight(false)
        }
    }

    @objc func toggleFloating() {
        closeDropDown(); closePanel()
        floating.toggle()
        if floating { show() }
    }
    @objc func toggleHotKey() { hotKeyOn.toggle(); setHotKey() }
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
if let kind: Nudge = CommandLine.arguments.contains("--wake-check") ? .work
    : CommandLine.arguments.contains("--mandate-check") ? .mandate : nil {   // what a button would do, without sending anything
    let t = Date(), store = Store()
    if store.open() { ((kind == .mandate ? store.asking() ?? [] : []) + (store.idle() ?? [])).forEach { print("idle |", $0.provider, "|", $0.status, "|", $0.title) } }
    do {
        if case .done(let w, let q, _) = try Wake.go(kind, hidden: Set(UserDefaults.standard.stringArray(forKey: "hiddenQuestions") ?? []), send: false) {
            w.forEach { print("WAKE |", $0.title, "|", $0.why) }
            print("woken:", w.count, "out of quota:", q)
        }
    } catch { print("error:", (error as? WakeError)?.text ?? "\(error)"); exit(1) }
    print("s:", Int(Date().timeIntervalSince(t)))
    exit(0)
}
let delegate = App()
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.accessory)
NSApplication.shared.run()

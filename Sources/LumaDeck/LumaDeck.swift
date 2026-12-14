import AppKit
import SwiftUI
import Carbon.HIToolbox
import DeckCore

@main
enum LumaDeck {
    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if let arg = args.first, !arg.hasPrefix("-") || arg == "--help" {
            exit(CLI.run(arg == "--help" ? ["help"] : args))
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private let deck = Deck()
    private let panel = NSPopover()
    private var item: NSStatusItem!
    private var window: NSWindow?
    private var prompt: NSPanel?
    private var indicator: NSPanel?
    private var hideIndicator: Timer?
    private var shortcuts: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        deck.open = { [weak self] page in self?.show(page) }
        deck.quit = { NSApp.terminate(nil) }
        deck.showPrompt = { [weak self] visible in self?.confirm(visible) }
        deck.hud = { [weak self] icon, title, value in self?.hud(icon, title, value) }
        deck.registerKeys = { [weak self] in self?.registerKeys() }
        AppTheme.update()
        setupMenu()
        panel.behavior = .transient
        panel.animates = false
        panel.contentViewController = NSHostingController(rootView: QuickPanel().environmentObject(deck))
        panel.delegate = self
        deck.start()
        registerKeys()
        let event = NSAppleEventManager.shared().currentAppleEvent
        let isLogin = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !isLogin && !CommandLine.arguments.contains("--background") { show(.overview) }
    }

    private func setupMenu() {
        let menu = NSMenu()
        let appItem = menu.addItem(withTitle: "LumaDeck", action: nil, keyEquivalent: "")
        let appMenu = NSMenu()
        let quick = appMenu.addItem(withTitle: "Быстрые настройки", action: #selector(toggleMenu), keyEquivalent: "b")
        quick.target = self
        appMenu.addItem(withTitle: "Закрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(
            withTitle: "Завершить LumaDeck", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let edit = menu.addItem(withTitle: "Правка", action: nil, keyEquivalent: "")
        let editing = NSMenu(title: "Правка")
        for (title, action, key) in [
            ("Отменить", "undo:", "z"), ("Вырезать", "cut:", "x"), ("Копировать", "copy:", "c"),
            ("Вставить", "paste:", "v"), ("Выделить всё", "selectAll:", "a"),
        ] {
            editing.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        edit.submenu = editing
        NSApp.mainMenu = menu
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "display", accessibilityDescription: "LumaDeck")
            button.image?.isTemplate = true
            button.toolTip = "LumaDeck"
            button.target = self
            button.action = #selector(toggleMenu)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    @objc private func toggleMenu() {
        guard let button = item.button else { return }
        if let prompt { prompt.makeKeyAndOrderFront(nil); return }
        if panel.isShown { panel.performClose(nil); return }
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.option) == true {
            show(deck.page)
            return
        }
        deck.refresh()
        NSApp.activate(ignoringOtherApps: true)
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        panel.contentViewController?.view.window?.makeKey()
    }

    private func show(_ page: Page) {
        panel.performClose(nil)
        if let prompt { prompt.makeKeyAndOrderFront(nil); return }
        deck.page = page
        deck.refresh()
        if window == nil {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 690),
                styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            win.title = "LumaDeck"
            win.titlebarAppearsTransparent = true
            win.titleVisibility = .hidden
            win.isReleasedWhenClosed = false
            win.delegate = self
            let hosting = NSHostingView(rootView: Dashboard().environmentObject(deck))
            hosting.safeAreaRegions = []
            win.contentView = hosting
            win.setContentSize(NSSize(width: 900, height: 690))
            win.contentMinSize = NSSize(width: 854, height: 628)
            win.center()
            window = win
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func confirm(_ visible: Bool) {
        panel.performClose(nil)
        prompt?.orderOut(nil)
        prompt = nil
        guard visible else { return }
        let win = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        win.title = "LumaDeck"
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(rootView: Confirmation().environmentObject(deck))
        win.setContentSize(win.contentView!.fittingSize)
        win.level = .floating
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.center()
        prompt = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show(deck.page)
        return true
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if !deck.locked { deck.light.refresh() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        for key in shortcuts { UnregisterEventHotKey(key) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
        deck.stop()
    }

    private func registerKeys() {
        for key in shortcuts { UnregisterEventHotKey(key) }
        shortcuts = []
        guard deck.preferences.shortcuts else { return }
        if eventHandler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(
                GetApplicationEventTarget(),
                { _, event, opaque in
                    guard let event, let opaque else { return OSStatus(eventNotHandledErr) }
                    var key = EventHotKeyID()
                    let result = GetEventParameter(
                        event, EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID), nil,
                        MemoryLayout<EventHotKeyID>.size, nil, &key)
                    guard result == noErr, key.signature == 0x4c554d41 else { return OSStatus(eventNotHandledErr) }
                    let delegate = Unmanaged<AppDelegate>.fromOpaque(opaque).takeUnretainedValue()
                    let action = key.id
                    Task { @MainActor in delegate.action(action) }
                    return noErr
                }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        }
        let keys = [kVK_ANSI_L, kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow, kVK_ANSI_0]
        for (idx, code) in keys.enumerated() {
            var token: EventHotKeyRef?
            let key = EventHotKeyID(signature: 0x4c554d41, id: UInt32(idx))
            let status = RegisterEventHotKey(
                UInt32(code), UInt32(controlKey | optionKey), key,
                GetApplicationEventTarget(), 0, &token)
            guard status == noErr, let token, eventHandler != nil else {
                deck.message = "Не удалось назначить все сочетания. Проверьте конфликты с другими приложениями."
                continue
            }
            shortcuts.append(token)
        }
    }

    private func action(_ id: UInt32) {
        guard !deck.locked else { return }
        if id == 0 {
            if window?.isKeyWindow == true { window?.orderOut(nil) } else { show(deck.page) }
            return
        }
        if id == 5 {
            deck.light.restoreAll()
            hud("arrow.counterclockwise", "Эффекты сброшены", nil)
            return
        }
        guard let screen = deck.current, screen.active else { return }
        if id == 1 || id == 2 {
            deck.light.refresh()
            deck.adjust(deck.light.brightness(screen.id) + (id == 1 ? 0.05 : -0.05), \.brightness, screen)
            let value = deck.light.brightness(screen.id)
            hud("sun.max.fill", "Яркость  \(Int((value*100).rounded())) %", value)
        } else {
            let sizes = screen.sizes.filter { deck.hasStar($0, for: screen) }
            guard !sizes.isEmpty else { hud("star", "Нет избранных режимов", nil); return }
            let index = sizes.firstIndex { $0 == screen.current?.size } ?? (id == 3 ? 0 : -1)
            let next = (index + (id == 3 ? -1 : 1) + sizes.count) % sizes.count
            if let mode = screen.mode(for: sizes[next]) { deck.useMode(mode, screen: screen) }
        }
    }

    private func hud(_ icon: String, _ title: String, _ value: Double?) {
        guard
            let screen = NSScreen.screens.first(where: {
                $0.deviceDescription[.init("NSScreenNumber")] as? UInt32 == deck.selected
            }) ?? NSScreen.main
        else { return }
        indicator?.orderOut(nil)
        hideIndicator?.invalidate()
        let rect = NSRect(x: screen.frame.midX - 128, y: screen.visibleFrame.minY + 64, width: 256, height: 78)
        let win = NSPanel(
            contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.level = .statusBar
        win.ignoresMouseEvents = true
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.contentView = NSHostingView(
            rootView: VStack(spacing: 10) {
                Label(title, systemImage: icon).lineLimit(1).font(.headline)
                if let value { ProgressView(value: value).tint(.lagoon) }
            }.frame(width: 206).frame(width: 256, height: 78).floatingPane(radius: 24))
        win.orderFrontRegardless()
        indicator = win
        hideIndicator = Timer.scheduledTimer(withTimeInterval: 1.35, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.indicator?.orderOut(nil); self?.indicator = nil
            }
        }
    }
}

@MainActor enum AppTheme {
    static func update() {
        switch UserDefaults.standard.string(forKey: "LumaDeck.Appearance") {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }
}

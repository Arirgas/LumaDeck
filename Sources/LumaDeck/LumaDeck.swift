import LumaLanguage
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
    static weak var currentDeck: Deck?
    private let deck = Deck()
    private var requestedPage: Page?
    private var control: ControlPort?

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.last, url.scheme?.lowercased() == "lumadeck", let name = url.host?.lowercased() else {
            return
        }
        let page: Page
        if name == "console" {
            guard let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                query.count == 1, query.first?.name == "command", let text = query.first?.value,
                (try? HTTPCommand(line: text)) != nil
            else { return }
            // A URL may originate from a web page. Only prefill the command,
            // never run it without an explicit user action in the console.
            deck.console.line = text
            page = .automation
        } else if let match = Page.allCases.first(where: { String(describing: $0) == name }) {
            page = match
        } else {
            return
        }
        if Self.currentDeck != nil { show(page) } else { requestedPage = page }
    }

    private let panel = NSPopover()
    private var item: NSStatusItem!
    private var window: NSWindow?
    private var pinned: NSPanel?
    private let media = MediaKeys()
    private var prompt: NSPanel?
    private var indicator: NSPanel?
    private var hideIndicator: Timer?
    private var hideMenuLabel: Timer?
    private var shortcuts: [EventHotKeyRef] = []
    private var routes = ShortcutRoutes()
    private var eventHandler: EventHandlerRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        deck.open = { [weak self] page in self?.show(page) }
        deck.showRemote = { [weak self] screen in self?.pin(screen) }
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
        Self.currentDeck = deck
        control = ControlPort(deck)
        if control == nil {
            deck.logEvent(
                L10n.text(
                    "Канал управления занят. Закройте второй экземпляр LumaDeck и откройте приложение заново.",
                    "The control channel is busy. Quit the other copy of LumaDeck, then reopen the app."))
        }
        deck.start()
        media.start(deck: deck, action: { [weak self] id in self?.action(id) })
        registerKeys()
        let event = NSAppleEventManager.shared().currentAppleEvent
        let isLogin = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !isLogin && !CommandLine.arguments.contains("--background") { show(requestedPage ?? .overview) }
    }

    private func setupMenu() {
        let menu = NSMenu()
        let appItem = menu.addItem(withTitle: "LumaDeck", action: nil, keyEquivalent: "")
        let appMenu = NSMenu()
        let quick = appMenu.addItem(
            withTitle: L10n.text("Быстрые настройки", "Quick Settings"), action: #selector(toggleMenu),
            keyEquivalent: "b")
        quick.target = self
        appMenu.addItem(
            withTitle: L10n.text("Закрыть окно", "Close Window"), action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w")
        appMenu.addItem(
            withTitle: L10n.text("Завершить LumaDeck", "Quit LumaDeck"), action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q")
        appItem.submenu = appMenu
        let edit = menu.addItem(withTitle: L10n.text("Правка", "Edit"), action: nil, keyEquivalent: "")
        let editing = NSMenu(title: L10n.text("Правка", "Edit"))
        for (title, action, key) in [
            (L10n.text("Отменить", "Undo"), "undo:", "z"), (L10n.text("Вырезать", "Cut"), "cut:", "x"),
            (L10n.text("Копировать", "Copy"), "copy:", "c"),
            (L10n.text("Вставить", "Paste"), "paste:", "v"),
            (L10n.text("Выделить всё", "Select All"), "selectAll:", "a"),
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
        routes.reset()
        deck.registerKeys = {}
        for key in shortcuts { UnregisterEventHotKey(key) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
        Self.currentDeck = nil
        control = nil
        media.stop()
        pinned?.close()
        deck.stop()
    }

    private func pin(_ screen: Screen) {
        guard !screen.builtin, screen.active, screen.isCurrent else { return }
        pinned?.close()
        let win = NSPanel(
            contentRect: .init(x: 0, y: 0, width: 482, height: 630),
            styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        win.title = L10n.text("Пульт · ", "Remote · ") + screen.name
        win.contentView = NSHostingView(
            rootView: PinnedRemote(displayID: screen.id, key: screen.key).environmentObject(deck))
        win.contentMinSize = NSSize(width: 426, height: 360)
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.isReleasedWhenClosed = false
        win.isFloatingPanel = true
        win.hidesOnDeactivate = false
        win.level = .floating
        win.delegate = self
        win.center()
        pinned = win
        win.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSWindow, closing === pinned {
            pinned?.contentView = nil; pinned = nil
        }
    }

    private func registerKeys() {
        routes.reset()
        deck.actions.cancel()
        for key in shortcuts { UnregisterEventHotKey(key) }
        shortcuts = []
        guard deck.preferences.shortcuts, !ShortcutRecorder.isRecording else { return }
        if eventHandler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let installed = InstallEventHandler(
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
                    Task { @MainActor in delegate.dispatchShortcut(action) }
                    return noErr
                }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
            guard installed == noErr, eventHandler != nil else {
                deck.message = L10n.text(
                    "Не удалось подключить обработчик сочетаний клавиш.",
                    "Couldn’t start the keyboard shortcut handler.")
                return
            }
        }
        let actions = deck.keyActions
        for action in actions where action.binding.enabled {
            guard ShortcutInput.supported(action.binding),
                ShortcutInput.conflict(action.binding, id: action.id, among: actions) == nil,
                let code = UInt32(exactly: action.binding.code),
                let modifiers = UInt32(exactly: action.binding.modifier)
            else {
                deck.message = L10n.text(
                    "Проверьте сочетание для «\(action.label)» в настройках.",
                    "Check the shortcut for “\(action.label)” in Settings.")
                continue
            }
            var token: EventHotKeyRef?
            let key = EventHotKeyID(signature: 0x4c554d41, id: routes.reserve(action))
            let status = RegisterEventHotKey(code, modifiers, key, GetApplicationEventTarget(), 0, &token)
            guard status == noErr, let token else {
                routes.discard(key.id)
                deck.message =
                    L10n.text(
                        "Не удалось назначить \(ShortcutInput.label(action.binding)) для «\(action.label)». Проверьте конфликты с другими приложениями.",
                        "Couldn’t assign \(ShortcutInput.label(action.binding)) to “\(action.label)”. Check whether another app uses this shortcut."
                    )
                continue
            }
            shortcuts.append(token)
        }
    }

    private func dispatchShortcut(_ token: UInt32) {
        guard !deck.locked, deck.preferences.shortcuts, !ShortcutRecorder.isRecording, NSApp.modalWindow == nil,
            let entry = routes.resolve(token, among: deck.keyActions)
        else { return }
        if let index = UInt32(entry.id), index < KeyBinding.bases.count {
            action(index)
        } else if let profileID = entry.profile {
            if let profile = deck.preferences.profiles.first(where: { $0.id == profileID }) { deck.apply(profile) }
        } else if let controlID = entry.control {
            if let item = deck.preferences.accessories?.first(where: { $0.id == controlID && $0.enabled }),
                let s = deck.available.first(where: { $0.key == item.key })
            {
                deck.integrations.run(item, s)
            }
        } else if let custom = deck.preferences.actions?.first(where: { $0.id.uuidString == entry.id }) {
            // A custom action has its own pointer/main/selected/fixed screen policy.
            deck.performShortcut(custom)
        }
    }

    private func action(_ id: UInt32) {
        guard !deck.locked else { return }
        if id == 0 {
            if window?.isKeyWindow == true { window?.orderOut(nil) } else { show(deck.page) }
            return
        }
        if id == 5 {
            deck.curtains.clear()
            deck.light.restoreAll()
            hud("arrow.counterclockwise", L10n.text("Эффекты сброшены", "Adjustments reset"), nil)
            return
        }
        if deck.preferences.followPointer == true { deck.selectPointerDisplay() }
        if id == 6 { show(.remote); return }
        if id == 8 { show(.profiles); return }
        if id == 9 { show(.sound); return }
        if id == 10 { show(.monitor); return }
        if id == 11 {
            if let night = deck.light.nightShift(), deck.light.setNightShift(!night) {
                hud(
                    "moon.fill",
                    night
                        ? L10n.text("Night Shift выключен", "Night Shift Off")
                        : L10n.text("Night Shift включён", "Night Shift On"), nil)
            } else {
                hud("moon", L10n.text("Night Shift недоступен", "Night Shift Unavailable"), nil)
            }
            return
        }
        if (12...14).contains(id) {
            let ok = id == 12 ? deck.mixer.volumeUp() : id == 13 ? deck.mixer.volumeDown() : deck.mixer.toggleMute()
            guard ok else { show(.sound); return }
            let value = deck.mixer.isMuted ? 0 : deck.mixer.volume
            hud(
                deck.mixer.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                L10n.text("Звук  \(Int((value*100).rounded())) %", "Volume  \(Int((value*100).rounded()))%"), value)
            return
        }
        if id == 15, let s = deck.current { deck.curtains.flip(s); return }
        guard let screen = deck.current, screen.active else { return }
        if id == 16 {
            if !screen.builtin {
                pin(screen)
            } else if let tv = deck.available.first(where: {
                !$0.builtin && !deck.studio.virtualDisplayIDs.contains($0.id)
            }) {
                pin(tv)
            } else {
                show(.remote)
            }
            return
        }
        if id == 17 || id == 18 {
            let t = min(9000, max(2500, deck.light.settings(screen.id).temperature + (id == 17 ? -250 : 250)))
            deck.adjust(t, \.temperature, screen)
            hud("thermometer.medium", L10n.text("\(Int(t)) К", "\(Int(t)) K"), (t - 2500) / 6500)
            return
        }
        if id == 19 {
            let paths = deck.preferences.displayOptions?[screen.key]?.favoriteICC ?? []
            let ordered = paths.compactMap { path in deck.profiles.first(where: { $0.id == path }) }
            guard !ordered.isEmpty else {
                hud("star", L10n.text("Нет избранных ICC", "No favorite ICC profiles"), nil); return
            }
            let next = ((ordered.firstIndex(where: { $0.id == screen.customICC }) ?? -1) + 1) % ordered.count
            deck.changeICC(screen, url: ordered[next].url)
            return
        }
        if id == 20 {
            let minutes = deck.tools.until == nil ? 60 : 0
            deck.tools.prevent(for: minutes, deck: deck)
            hud(
                "moon.zzz",
                minutes > 0
                    ? L10n.text("Без сна на час", "Display sleep paused for one hour")
                    : L10n.text("Таймер снят", "Timer canceled"), nil)
            return
        }
        if id == 21 { deck.applyAdaptive(automatic: false); return }
        if id == 22 { deck.studio.stopPreview(); return }
        if id == 23 { show(.studio); return }
        if id == 7 {
            if screen.hdr >= 0 {
                deck.changeHDR(screen, to: screen.hdr == 0)
            } else {
                hud("display", L10n.text("HDR недоступен", "HDR unavailable"), nil)
            }
            return
        }
        if id == 1 || id == 2 {
            deck.light.refresh()
            deck.adjust(deck.light.brightness(screen.id) + (id == 1 ? 0.05 : -0.05), \.brightness, screen)
            let value = deck.light.brightness(screen.id)
            if deck.preferences.showNits == true, let nits = deck.light.nits(screen.id) {
                hud(
                    "sun.max.fill",
                    L10n.text(
                        "Яркость ≈ \(Int(nits.rounded())) нит",
                        "Brightness ≈ \(Int(nits.rounded())) \(nits.rounded() == 1 ? "nit" : "nits")"), value)
            } else {
                hud(
                    "sun.max.fill",
                    L10n.text("Яркость  \(Int((value*100).rounded())) %", "Brightness  \(Int((value*100).rounded()))%"),
                    value)
            }
        } else {
            let sizes = screen.sizes.filter { deck.hasStar($0, for: screen) }
            guard !sizes.isEmpty else {
                hud("star", L10n.text("Нет избранных режимов", "No favorite display modes"), nil); return
            }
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
        if deck.preferences.menuFeedback == true {
            hideMenuLabel?.invalidate()
            item.button?.title = "  " + String(title.prefix(28))
            hideMenuLabel = Timer.scheduledTimer(withTimeInterval: 1.8, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.item.button?.title = "" }
            }
        }
        if deck.preferences.externalFeedback == true {
            var info: [String: Any] = ["symbol": icon, "title": title, "display": Int(deck.selected)]
            if let value { info["value"] = value }
            DistributedNotificationCenter.default().postNotificationName(
                .init("org.lumadeck.macos.hud"), object: nil, userInfo: info, deliverImmediately: true)
        }
        guard deck.preferences.hudStyle != "off" else { return }
        let compact = deck.preferences.hudStyle == "compact"
        let interactive = deck.preferences.hudLocation == "notch"
        let height: CGFloat = interactive ? 54 : compact ? 46 : 78
        var y = screen.visibleFrame.minY + 64
        if deck.preferences.hudLocation == "top" { y = screen.visibleFrame.maxY - height - 32 }
        if deck.preferences.hudLocation == "middle" { y = screen.visibleFrame.midY - height / 2 }
        if interactive { y = screen.frame.maxY - max(23, screen.safeAreaInsets.top) - height - 4 }
        let rect = NSRect(x: screen.frame.midX - 128, y: y, width: 256, height: height)
        let win = NSPanel(
            contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.level = .statusBar
        win.ignoresMouseEvents = !interactive
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if interactive {
            let speaker = icon.hasPrefix("speaker.")
            win.contentView = NSHostingView(
                rootView:
                    HStack(spacing: 8) {
                        Button { [weak self] in
                            self?.action(speaker ? 13 : 2)
                        } label: {
                            Image(systemName: "minus")
                        }.glassAction()
                        Button { [weak self] in
                            self?.show(speaker ? .sound : .overview)
                        } label: {
                            Label(title, systemImage: icon).lineLimit(1).minimumScaleFactor(0.75).frame(width: 142)
                        }.buttonStyle(.plain)
                        Button { [weak self] in
                            self?.action(speaker ? 12 : 1)
                        } label: {
                            Image(systemName: "plus")
                        }.glassAction()
                    }.frame(width: 256, height: height).floatingPane(radius: 23))
        } else {
            win.contentView = NSHostingView(
                rootView: VStack(spacing: 10) {
                    Label(title, systemImage: icon).lineLimit(1).font(.headline)
                    if let value, !compact { ProgressView(value: value).tint(.lagoon) }
                }.frame(width: 206).frame(width: 256, height: height).floatingPane(radius: 24))
        }
        win.orderFrontRegardless()
        indicator = win
        hideIndicator = Timer.scheduledTimer(withTimeInterval: interactive ? 3.0 : 1.35, repeats: false) {
            [weak self] _ in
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

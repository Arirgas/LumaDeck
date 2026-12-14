import AppKit
import LumaLanguage

@MainActor
private final class PictureCommand: NSMenuItem {
    let run: () -> Void
    init(_ title: String, checked: Bool = false, perform: @escaping () -> Void) {
        run = perform
        super.init(title: title, action: #selector(execute), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("Unavailable") }
    @objc private func execute() { run() }
}

extension CaptureSession {
    /// Build menus on demand. A command only holds the stream for the
    /// lifetime of the menu. No shortcut is installed outside the preview.
    func pictureMenu(_ other: [CaptureSession]) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.addItem(
            PictureCommand(frozen ? L10n.text("Продолжить", "Resume") : L10n.text("Стоп-кадр", "Pause")) {
                self.toggleFreeze()
            })
        menu.addItem(
            PictureCommand(L10n.text("Отразить по горизонтали", "Flip Horizontally"), checked: effects.mirrored) {
                self.effects.mirrored.toggle()
            })
        menu.addItem(
            PictureCommand(L10n.text("Отразить по вертикали", "Flip Vertically"), checked: effects.flipVertical) {
                self.effects.flipVertical.toggle()
            })
        menu.addItem(
            PictureCommand(L10n.text("Повернуть на 90°", "Rotate 90° Clockwise")) {
                self.effects.turn = VideoTurn(rawValue: (self.effects.turn.rawValue + 90) % 360) ?? .none
            })
        menu.addItem(
            PictureCommand(L10n.text("Ближайший пиксель", "Nearest Neighbor"), checked: effects.nearest) {
                self.effects.nearest.toggle()
            })
        menu.addItem(PictureCommand(L10n.text("Обвести область кадра…", "Select Crop Area…")) { self.beginCrop() })
        menu.addItem(
            PictureCommand(L10n.text("Показать весь кадр", "Show Full Frame")) { self.effects.crop = FrameMargins() })
        if request.targetID == 0 && (window.tabbedWindows?.count ?? 0) <= 1 {
            menu.addItem(
                PictureCommand(
                    window.styleMask.contains(.fullScreen)
                        ? L10n.text("Выйти из полноэкранного режима", "Exit Full Screen")
                        : L10n.text("На весь экран", "Enter Full Screen")
                ) {
                    self.togglePictureFullScreen()
                })
        }
        if request.targetID == 0 && !window.styleMask.contains(.fullScreen) {
            menu.addItem(.separator())
            let tabbed = (window.tabbedWindows?.count ?? 0) > 1
            if !tabbed {
                menu.addItem(
                    PictureCommand(L10n.text("Скрыть заголовок", "Hide Title Bar"), checked: style.hideTitle) {
                        self.style.hideTitle.toggle()
                    })
            }
            menu.addItem(
                PictureCommand(L10n.text("Закрепить положение", "Lock Window Position"), checked: style.lock) {
                    self.style.lock.toggle()
                })
            menu.addItem(
                PictureCommand(L10n.text("Зафиксировать размер", "Lock Window Size"), checked: style.fixedSize) {
                    self.style.fixedSize.toggle()
                })
            menu.addItem(
                PictureCommand(L10n.text("Тень", "Show Shadow"), checked: style.shadow) { self.style.shadow.toggle() })
            let levels = NSMenu()
            for level in PiPLevel.allCases {
                levels.addItem(
                    PictureCommand(level.localizedTitle, checked: level == style.level) { self.style.level = level })
            }
            let priority = NSMenuItem(title: L10n.text("Уровень", "Window Level"), action: nil, keyEquivalent: "")
            priority.submenu = levels
            menu.addItem(priority)
            if !style.fixedSize && !tabbed {
                let sizes = NSMenu()
                for scale in [25, 50, 75, 100, 125, 150, 200] {
                    sizes.addItem(
                        PictureCommand(L10n.text("\(scale) %", "\(scale)%")) {
                            self.window.setPixelScale(CGFloat(scale) / 100)
                        })
                }
                let scaling = NSMenuItem(
                    title: L10n.text("Масштаб окна", "Window Scale"), action: nil, keyEquivalent: "")
                scaling.submenu = sizes
                menu.addItem(scaling)
            }
            let candidates = other.filter {
                $0.id != id && $0.request.targetID == 0 && $0.window.isVisible
                    && !$0.window.styleMask.contains(.fullScreen)
                    && ($0.window.tabbedWindows?.count ?? 0) < 2
            }
            if !candidates.isEmpty {
                menu.addItem(
                    PictureCommand(L10n.text("Собрать во вкладки", "Merge Windows into Tabs")) {
                        self.prepareForTabs()
                        for session in candidates {
                            session.prepareForTabs()
                            self.window.addTabbedWindow(session.window, ordered: .above)
                        }
                        self.window.makeKeyAndOrderFront(nil)
                    })
            }
            if tabbed {
                menu.addItem(
                    PictureCommand(L10n.text("Обзор вкладок", "Show All Tabs")) { self.window.toggleTabOverview(nil) })
                menu.addItem(
                    PictureCommand(L10n.text("Отделить вкладку", "Move Tab to New Window")) {
                        self.window.moveTabToNewWindow(nil)
                    })
            }
            menu.addItem(.separator())
            menu.addItem(
                PictureCommand(L10n.text("Свернуть", "Minimize")) {
                    self.pointer.disable()
                    self.window.miniaturize(nil)
                })
        }
        if pointer.canReturn {
            menu.addItem(
                PictureCommand(L10n.text("Вернуть указатель", "Return Pointer")) { self.pointer.returnCursor() })
        }
        if pointer.mode != .disabled {
            menu.addItem(
                PictureCommand(L10n.text("Отключить управление мышью", "Turn Off Pointer Control")) {
                    self.pointer.disable()
                })
        }
        menu.addItem(
            PictureCommand(L10n.text("Скрыть окно", "Hide Window")) {
                self.pointer.disable()
                self.window.orderOut(nil)
            })
        menu.addItem(PictureCommand(L10n.text("Остановить показ", "Stop Stream")) { self.window.close() })
        return menu
    }

    private func prepareForTabs() {
        pointer.disable()
        style.hideTitle = false
        style.fixedSize = false
        window.tabbingMode = .preferred
    }
}

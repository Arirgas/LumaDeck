import AppKit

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
        menu.addItem(PictureCommand(frozen ? "Продолжить" : "Стоп-кадр") { self.toggleFreeze() })
        menu.addItem(
            PictureCommand("Отразить по горизонтали", checked: effects.mirrored) {
                self.effects.mirrored.toggle()
            })
        menu.addItem(
            PictureCommand("Отразить по вертикали", checked: effects.flipVertical) {
                self.effects.flipVertical.toggle()
            })
        menu.addItem(
            PictureCommand("Повернуть на 90°") {
                self.effects.turn = VideoTurn(rawValue: (self.effects.turn.rawValue + 90) % 360) ?? .none
            })
        menu.addItem(
            PictureCommand("Ближайший пиксель", checked: effects.nearest) {
                self.effects.nearest.toggle()
            })
        menu.addItem(PictureCommand("Обвести область кадра…") { self.beginCrop() })
        menu.addItem(PictureCommand("Показать весь кадр") { self.effects.crop = FrameMargins() })
        if request.targetID == 0 && (window.tabbedWindows?.count ?? 0) <= 1 {
            menu.addItem(
                PictureCommand(
                    window.styleMask.contains(.fullScreen) ? "Выйти из полноэкранного режима" : "На весь экран"
                ) {
                    self.togglePictureFullScreen()
                })
        }
        if request.targetID == 0 && !window.styleMask.contains(.fullScreen) {
            menu.addItem(.separator())
            let tabbed = (window.tabbedWindows?.count ?? 0) > 1
            if !tabbed {
                menu.addItem(
                    PictureCommand("Скрыть заголовок", checked: style.hideTitle) {
                        self.style.hideTitle.toggle()
                    })
            }
            menu.addItem(PictureCommand("Закрепить положение", checked: style.lock) { self.style.lock.toggle() })
            menu.addItem(
                PictureCommand("Зафиксировать размер", checked: style.fixedSize) { self.style.fixedSize.toggle() })
            menu.addItem(PictureCommand("Тень", checked: style.shadow) { self.style.shadow.toggle() })
            let levels = NSMenu()
            for level in PiPLevel.allCases {
                levels.addItem(
                    PictureCommand(level.rawValue, checked: level == style.level) { self.style.level = level })
            }
            let priority = NSMenuItem(title: "Уровень", action: nil, keyEquivalent: "")
            priority.submenu = levels
            menu.addItem(priority)
            if !style.fixedSize && !tabbed {
                let sizes = NSMenu()
                for scale in [25, 50, 75, 100, 125, 150, 200] {
                    sizes.addItem(PictureCommand("\(scale) %") { self.window.setPixelScale(CGFloat(scale) / 100) })
                }
                let scaling = NSMenuItem(title: "Масштаб окна", action: nil, keyEquivalent: "")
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
                    PictureCommand("Собрать во вкладки") {
                        self.prepareForTabs()
                        for session in candidates {
                            session.prepareForTabs()
                            self.window.addTabbedWindow(session.window, ordered: .above)
                        }
                        self.window.makeKeyAndOrderFront(nil)
                    })
            }
            if tabbed {
                menu.addItem(PictureCommand("Обзор вкладок") { self.window.toggleTabOverview(nil) })
                menu.addItem(PictureCommand("Отделить вкладку") { self.window.moveTabToNewWindow(nil) })
            }
            menu.addItem(.separator())
            menu.addItem(
                PictureCommand("Свернуть") {
                    self.pointer.disable()
                    self.window.miniaturize(nil)
                })
        }
        if pointer.canReturn {
            menu.addItem(PictureCommand("Вернуть указатель") { self.pointer.returnCursor() })
        }
        if pointer.mode != .disabled {
            menu.addItem(PictureCommand("Отключить управление мышью") { self.pointer.disable() })
        }
        menu.addItem(
            PictureCommand("Скрыть окно") {
                self.pointer.disable()
                self.window.orderOut(nil)
            })
        menu.addItem(PictureCommand("Остановить показ") { self.window.close() })
        return menu
    }

    private func prepareForTabs() {
        pointer.disable()
        style.hideTitle = false
        style.fixedSize = false
        window.tabbingMode = .preferred
    }
}

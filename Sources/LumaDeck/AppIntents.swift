import AppIntents
import AppKit
import Foundation

// Shared by the application and its WidgetKit extension. Only a fixed destination
// is handed across the boundary. All changes to display state run in the host.
enum LumaDestination: String, AppEnum {
    case overview, modes, light, monitor, layout, studio, profiles, remote, sound, overrides, automation, settings

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Раздел LumaDeck")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .overview: "Обзор", .modes: "Разрешение", .light: "Свет и цвет", .monitor: "Монитор",
        .layout: "Расстановка", .studio: "Студия", .profiles: "Профили", .remote: "Пульт ТВ",
        .sound: "Звук", .overrides: "Параметры EDID", .automation: "Автоматизация", .settings: "Настройки",
    ]
}

private struct LumaActionError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct OpenLumaSection: OpenIntent {
    static let title: LocalizedStringResource = "Открыть раздел LumaDeck"
    static let description = IntentDescription("Показывает выбранную страницу управления дисплеями.")

    @Parameter(title: "Раздел", default: .overview) var target: LumaDestination

    init() {}
    init(_ destination: LumaDestination) {
        target = destination
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if LUMADECK_CONTROLS
            // Normally OpenIntent is dispatched to the app. If macOS runs it in
            // the extension instead, pass a navigation-only URL to Launch Services.
            guard let url = URL(string: "lumadeck://" + target.rawValue), NSWorkspace.shared.open(url) else {
                throw LumaActionError("Не удалось открыть LumaDeck.")
            }
        #else
            let deck = try await IntentHost.current()
            deck.open(target.page)
        #endif
        return .result()
    }
}

#if !LUMADECK_CONTROLS
    import DeckCore
    import LightKit

    private extension LumaDestination {
        var page: Page {
            switch self {
            case .overview: .overview
            case .modes: .modes
            case .light: .light
            case .monitor: .monitor
            case .layout: .layout
            case .studio: .studio
            case .profiles: .profiles
            case .remote: .remote
            case .sound: .sound
            case .overrides: .overrides
            case .automation: .automation
            case .settings: .settings
            }
        }
    }

    @MainActor
    private enum IntentHost {
        static func current() async throws -> Deck {
            // An intent can arrive before applicationDidFinishLaunching on cold start.
            for _ in 0..<50 {
                if let deck = AppDelegate.currentDeck { return deck }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw LumaActionError("LumaDeck не успел запуститься. Повторите команду.")
        }

        static func ready() async throws -> Deck {
            let deck = try await current()
            guard !deck.locked else { throw LumaActionError("Завершите подтверждение настроек экрана.") }
            deck.refresh()
            return deck
        }

        static func selected(_ item: LumaDisplayOption?, in deck: Deck) throws -> Screen {
            let matches = deck.available.filter { screen in
                screen.isCurrent && (item.map { $0.id == screen.key } ?? screen.main)
            }
            guard matches.count == 1, let screen = matches.first else {
                throw LumaActionError("Экран отключён или не удалось однозначно определить его.")
            }
            return screen
        }
    }

    struct LumaDisplayOption: AppEntity {
        static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Дисплей LumaDeck")
        static let defaultQuery = LumaDisplaysQuery()
        let id: String
        let name: String
        var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
    }

    struct LumaDisplaysQuery: EntityQuery {
        @MainActor
        func suggestedEntities() async throws -> [LumaDisplayOption] {
            let screens = Screen.all().filter { $0.active && $0.mirroredBy == 0 }
            return screens.compactMap { screen in
                guard screens.filter({ $0.key == screen.key }).count == 1 else { return nil }
                let duplicates = screens.filter { $0.name == screen.name }.count > 1
                let name = duplicates ? "\(screen.name) · \(screen.id)" : screen.name
                return LumaDisplayOption(id: screen.key, name: name)
            }
        }

        func entities(for identifiers: [String]) async throws -> [LumaDisplayOption] {
            try await suggestedEntities().filter { identifiers.contains($0.id) }
        }
    }

    struct LumaReadBrightness: AppIntent {
        static let title: LocalizedStringResource = "Узнать яркость дисплея"
        static let description = IntentDescription(
            "Возвращает процент яркости панели или программный уровень LumaDeck. Без выбора используется основной экран."
        )
        @Parameter(title: "Дисплей") var display: LumaDisplayOption?

        @MainActor
        func perform() async throws -> some IntentResult & ReturnsValue<Int> {
            let deck = try await IntentHost.ready()
            let screen = try IntentHost.selected(display, in: deck)
            return .result(value: Int((deck.light.brightness(screen.id) * 100).rounded()))
        }
    }

    struct LumaWriteBrightness: AppIntent {
        static let title: LocalizedStringResource = "Установить яркость дисплея"
        static let description = IntentDescription(
            "Меняет уровень выбранного экрана в процентах. Без выбора используется основной экран. Если панель не поддерживает управление, LumaDeck использует программное затемнение."
        )
        @Parameter(title: "Дисплей") var display: LumaDisplayOption?
        @Parameter(title: "Яркость, %", inclusiveRange: (1, 100)) var percent: Int

        @MainActor
        func perform() async throws -> some IntentResult {
            guard (1...100).contains(percent) else { throw LumaActionError("Введите процент от 1 до 100.") }
            let deck = try await IntentHost.ready()
            let screen = try IntentHost.selected(display, in: deck)
            deck.light.setBrightness(Double(percent) / 100, for: screen.id)
            if let message = deck.light.notice(screen.id) { throw LumaActionError(message) }
            return .result()
        }
    }

    struct LumaSetTemperature: AppIntent {
        static let title: LocalizedStringResource = "Изменить цветовую температуру"
        static let description = IntentDescription(
            "Настраивает баланс белого на выбранном или основном дисплее. Изменение действует до сброса или выхода из приложения."
        )
        @Parameter(title: "Дисплей") var display: LumaDisplayOption?
        @Parameter(title: "Температура, К", inclusiveRange: (2500, 9000)) var kelvin: Int

        @MainActor
        func perform() async throws -> some IntentResult {
            guard (2500...9000).contains(kelvin) else {
                throw LumaActionError("Укажите температуру от 2500 до 9000 К.")
            }
            let deck = try await IntentHost.ready()
            let screen = try IntentHost.selected(display, in: deck)
            var value = deck.light.settings(screen.id)
            value.temperature = Double(kelvin)
            deck.light.apply(value, for: screen.id)
            if let message = deck.light.notice(screen.id) { throw LumaActionError(message) }
            return .result()
        }
    }

    struct LumaClearAdjustments: AppIntent {
        static let title: LocalizedStringResource = "Сбросить эффекты дисплея"
        static let description = IntentDescription(
            "Возвращает обычные цвета и отключает программное затемнение и усиление на выбранном или основном дисплее.")
        @Parameter(title: "Дисплей") var display: LumaDisplayOption?

        @MainActor
        func perform() async throws -> some IntentResult {
            let deck = try await IntentHost.ready()
            let screen = try IntentHost.selected(display, in: deck)
            deck.light.reset(screen.id)
            if let message = deck.light.notice(screen.id) { throw LumaActionError(message) }
            guard !deck.light.hasTemporaryProfile(screen.id) else {
                throw LumaActionError("Не удалось восстановить профиль. Откройте раздел «Свет и цвет».")
            }
            return .result()
        }
    }

    struct LumaSavedProfile: AppEntity {
        static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Профиль LumaDeck")
        static let defaultQuery = LumaProfilesQuery()
        let id: UUID
        let name: String
        let detail: String
        var displayRepresentation: DisplayRepresentation {
            DisplayRepresentation(title: "\(name)", subtitle: "\(detail)")
        }
    }

    struct LumaProfilesQuery: EntityQuery {
        @MainActor
        func suggestedEntities() async throws -> [LumaSavedProfile] {
            let profiles: [SceneProfile]
            if let deck = AppDelegate.currentDeck {
                profiles = deck.preferences.profiles
            } else if let saved = UserDefaults.standard.data(forKey: "LumaDeck.Preferences.v1") {
                profiles = try JSONDecoder().decode(Preferences.self, from: saved).profiles
            } else {
                profiles = []
            }
            return profiles.map {
                LumaSavedProfile(id: $0.id, name: $0.name, detail: $0.date.formatted(date: .numeric, time: .shortened))
            }
        }

        func entities(for identifiers: [UUID]) async throws -> [LumaSavedProfile] {
            try await suggestedEntities().filter { identifiers.contains($0.id) }
        }
    }

    struct LumaApplyProfile: AppIntent {
        static let title: LocalizedStringResource = "Применить профиль LumaDeck"
        static let description = IntentDescription(
            "Возвращает настройки изображения на подключённых дисплеях. При изменении разрешения или расположения нужно подтвердить выбор в LumaDeck."
        )
        @Parameter(title: "Профиль") var profile: LumaSavedProfile
        @Parameter(title: "Применить расположение и разрешение", default: false) var layout: Bool

        @MainActor
        func perform() async throws -> some IntentResult & ReturnsValue<String> {
            let deck = try await IntentHost.ready()
            guard let scene = deck.preferences.profiles.first(where: { $0.id == profile.id }) else {
                throw LumaActionError("Профиль удалён. Выберите другой профиль в команде.")
            }
            let matches = deck.available.filter { $0.isCurrent && scene.light[$0.key] != nil }
            guard !matches.isEmpty else { throw LumaActionError("Дисплеи этого профиля не подключены.") }
            deck.message = nil
            if layout {
                deck.open(.profiles)
                deck.apply(scene)
            } else {
                deck.applyLight(scene)
            }
            if let message = deck.message { throw LumaActionError(message) }
            if deck.locked { return .result(value: "Подтвердите изменения в LumaDeck.") }
            if let error = matches.compactMap({ deck.light.notice($0.id) }).first { throw LumaActionError(error) }
            return .result(value: scene.name)
        }
    }

    struct LumaShortcuts: AppShortcutsProvider {
        static var appShortcuts: [AppShortcut] {
            AppShortcut(
                intent: OpenLumaSection(),
                phrases: ["Открыть \(.applicationName)"],
                shortTitle: "Открыть дисплеи", systemImageName: "display"
            )
            AppShortcut(
                intent: LumaReadBrightness(),
                phrases: ["Узнать яркость в \(.applicationName)"],
                shortTitle: "Узнать яркость", systemImageName: "sun.max"
            )
        }
    }
#endif

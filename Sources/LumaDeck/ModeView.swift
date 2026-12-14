import LumaLanguage
import SwiftUI
import DeckCore

struct ModeView: View {
    @EnvironmentObject var deck: Deck
    let screen: Screen
    @State private var filter = 0
    @State private var search = ""
    @State private var previewWidth: Double?
    @State private var custom = false
    @State private var width = "1600"
    @State private var height = "1000"
    @State private var rate = "60"

    var filtered: [PixelSize] {
        screen.sizes.filter { size in
            let show = filter == 0 || (filter == 1 && size.isHiDPI) || (filter == 2 && deck.hasStar(size, for: screen))
            return show && (search.isEmpty || size.label.contains(search) || size.pixels.contains(search))
        }
    }

    var body: some View {
        if let current = screen.current {
            Surface {
                ModeSelectors(screen: screen)
                Divider()
                scale(current)
                if !deck.studio.virtualDisplayIDs.contains(screen.id) {
                    Divider()
                    DisclosureGroup(L10n.text("Свой размер HiDPI", "Custom HiDPI Resolution"), isExpanded: $custom) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(
                                L10n.text(
                                    "Создаёт виртуальный экран и выводит его рабочий стол на этот дисплей через видеоповтор. Возможны задержка, чёрные поля и ограничения HDR. Для возврата отключите виртуальный экран в Студии.",
                                    "LumaDeck creates a virtual display and mirrors its desktop here. You may see lag or black bars, and HDR may be limited. To switch back, disconnect the virtual display in Studio."
                                )
                            )
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            HStack {
                                TextField(L10n.text("Ширина", "Width"), text: $width).frame(width: 74)
                                Text("×")
                                TextField(L10n.text("Высота", "Height"), text: $height).frame(width: 74)
                                TextField(L10n.text("Частота", "Rate"), text: $rate).frame(width: 66)
                                Text(L10n.text("Гц", "Hz"))
                                Spacer()
                                Button(L10n.text("Попробовать", "Try It")) {
                                    guard let w = Int(width), let h = Int(height),
                                        let hz = Double(rate.replacingOccurrences(of: ",", with: ".")), hz.isFinite
                                    else {
                                        deck.message = L10n.text(
                                            "Введите размеры и частоту числами.",
                                            "Enter numbers for width, height, and refresh rate.")
                                        return
                                    }
                                    deck.custom(screen, width: w, height: h, hz: hz)
                                }
                            }
                        }.padding(.top, 8)
                    }
                }
            }
        }
        Surface {
            HStack {
                Picker(L10n.text("Показать", "Show"), selection: $filter) {
                    Text(L10n.text("Все", "All")).tag(0)
                    Text("HiDPI").tag(1)
                    Text(L10n.text("Избранное", "Favorites")).tag(2)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                TextField(L10n.text("Поиск по размеру", "Search resolutions"), text: $search).textFieldStyle(
                    .roundedBorder
                ).frame(width: 158)
            }
            HStack {
                Text(L10n.text("Рабочий стол", "Desktop")).frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.text("Буфер рендеринга", "Render Size")).frame(width: 144, alignment: .leading)
                Text(L10n.text("Частота", "Refresh Rate")).frame(width: 108, alignment: .leading)
            }.font(.caption).foregroundStyle(.secondary).padding(.leading, 32)
            if filtered.isEmpty {
                Text(L10n.text("Нет подходящих режимов", "No Matching Modes")).foregroundStyle(.secondary).padding(
                    .vertical, 10)
            }
            ForEach(filtered, id: \.self) { size in
                HStack(spacing: 10) {
                    Star(screen: screen, size: size)
                    Button {
                        if let choice = screen.mode(for: size) { deck.useMode(choice, screen: screen) }
                    } label: {
                        HStack(spacing: 7) {
                            Text(size.label).monospacedDigit().fontWeight(.medium)
                            if size.isHiDPI { Text("HiDPI").font(.caption).foregroundStyle(.secondary) }
                            if screen.current?.size == size {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.lagoon)
                            }
                            Spacer(minLength: 0)
                            Text(size.pixels).foregroundStyle(.secondary).monospacedDigit().frame(
                                width: 144, alignment: .leading)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Menu(screen.mode(for: size)?.frequency ?? "—") {
                        ForEach(screen.variants(size)) { mode in
                            Button(mode.frequency) { deck.useMode(mode, screen: screen) }
                        }
                    }.frame(width: 108)
                }
            }
        }
    }

    @ViewBuilder private func scale(_ current: Mode) -> some View {
        let options = screen.sizes.filter { $0.isHiDPI == current.size.isHiDPI }
        if options.count > 1 {
            let position = Double(options.firstIndex(of: current.size) ?? 0)
            let idx = min(options.count - 1, max(0, Int(previewWidth ?? position)))
            let size = options[idx]
            VStack(spacing: 6) {
                HStack {
                    Text(L10n.text("Крупнее текст", "Larger Text"))
                    Spacer()
                    Text(size.detail).fontWeight(.medium)
                    Spacer()
                    Text(L10n.text("Больше места", "More Space"))
                }.font(.callout)
                Slider(
                    value: .init(get: { previewWidth ?? position }, set: { previewWidth = $0 }),
                    in: 0...Double(options.count - 1), step: 1
                ) { editing in
                    if !editing {
                        let index = min(options.count - 1, max(0, Int(previewWidth ?? position)))
                        previewWidth = nil
                        if let choice = screen.mode(for: options[index]) { deck.useMode(choice, screen: screen) }
                    }
                }.accessibilityLabel(L10n.text("Масштаб рабочего стола", "Display Scale"))
            }
        }
    }
}

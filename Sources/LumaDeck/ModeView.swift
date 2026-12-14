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
                    DisclosureGroup("Свой размер HiDPI", isExpanded: $custom) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(
                                "Создаёт виртуальный экран и выводит его рабочий стол на этот дисплей через видеоповтор. Возможны задержка, чёрные поля и ограничения HDR. Для возврата отключите виртуальный экран в Студии."
                            )
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            HStack {
                                TextField("Ширина", text: $width).frame(width: 74)
                                Text("×")
                                TextField("Высота", text: $height).frame(width: 74)
                                TextField("Частота", text: $rate).frame(width: 54)
                                Text("Гц")
                                Spacer()
                                Button("Попробовать") {
                                    guard let w = Int(width), let h = Int(height), let hz = Double(rate), hz.isFinite
                                    else {
                                        deck.message = "Введите размеры и частоту числами."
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
                Picker("Показать", selection: $filter) {
                    Text("Все").tag(0)
                    Text("HiDPI").tag(1)
                    Text("Избранное").tag(2)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                TextField("Поиск по размеру", text: $search).textFieldStyle(.roundedBorder).frame(width: 158)
            }
            HStack {
                Text("Рабочий стол").frame(maxWidth: .infinity, alignment: .leading)
                Text("Буфер рендеринга").frame(width: 144, alignment: .leading)
                Text("Частота").frame(width: 108, alignment: .leading)
            }.font(.caption).foregroundStyle(.secondary).padding(.leading, 32)
            if filtered.isEmpty {
                Text("Нет подходящих режимов").foregroundStyle(.secondary).padding(.vertical, 10)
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
                    Text("Крупнее текст")
                    Spacer()
                    Text(size.detail).fontWeight(.medium)
                    Spacer()
                    Text("Больше места")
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
                }.accessibilityLabel("Масштаб рабочего стола")
            }
        }
    }
}

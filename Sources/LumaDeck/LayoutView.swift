import LumaLanguage
import SwiftUI
import DeckCore

struct LayoutView: View {
    @EnvironmentObject var deck: Deck
    @State private var positions: [String: Position] = [:]
    @State private var primary = ""
    @State private var delta: CGSize = .zero
    @State private var moving: String?
    var screens: [Screen] { deck.available }
    var body: some View {
        Surface {
            HStack {
                Text(L10n.text("Расположение экранов", "Arrange Displays")).font(.headline)
                Spacer()
                Button(L10n.text("Опознать", "Identify")) { deck.curtains.identify(screens) }
                Button(L10n.text("Сбросить", "Reset")) { reload() }
                Button(L10n.text("Применить", "Apply")) { deck.move(to: positions, main: primary) }
                    .glassAction(prominent: true).disabled(screens.count < 2)
            }
            GeometryReader { geo in
                let region = screens.reduce(CGRect.null) { $0.union(frame($1)) }
                let factor = min(
                    (geo.size.width - 80) / max(1, region.width), (geo.size.height - 60) / max(1, region.height))
                let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
                ZStack {
                    Color.clear
                    ForEach(screens) { item in
                        let rect = frame(item)
                        let isMain = item.key == primary
                        let width = max(30, rect.width * factor)
                        let height = max(24, rect.height * factor)
                        ZStack(alignment: .top) {
                            RoundedRectangle(cornerRadius: 7).fill(
                                LinearGradient(
                                    colors: isMain ? [Color(rgb: 0x39BCAF), Color(rgb: 0x165474)] : [.gray, .indigo],
                                    startPoint: .topLeading, endPoint: .bottomTrailing))
                            if isMain {
                                Capsule().fill(.white).frame(height: 4).padding(.horizontal, 7).padding(.top, 5)
                            }
                            Text(item.name).foregroundStyle(.white).font(.caption.weight(.medium))
                                .lineLimit(1).padding(5).frame(width: width, height: height)
                        }
                        .frame(width: width, height: height)
                        .position(
                            x: center.x + (rect.midX - region.midX) * factor,
                            y: center.y + (rect.midY - region.midY) * factor
                        )
                        .offset(moving == item.key ? delta : .zero)
                        .gesture(
                            DragGesture().onChanged { drag in
                                guard screens.count > 1 else { return }
                                moving = item.key
                                delta = drag.translation
                            }.onEnded { drag in
                                defer { moving = nil; delta = .zero }
                                guard screens.count > 1 else { return }
                                var x = rect.minX + drag.translation.width / factor
                                var y = rect.minY + drag.translation.height / factor
                                if let step = deck.preferences.grid, step > 0 {
                                    let unit = CGFloat(step)
                                    x = (x / unit).rounded() * unit
                                    y = (y / unit).rounded() * unit
                                }
                                for other in screens where item.key != other.key {
                                    let target = frame(other)
                                    for edge in [target.maxX, target.minX - rect.width, target.minX]
                                    where abs(x - edge) * factor < 10 { x = edge }
                                    for edge in [target.maxY, target.minY - rect.height, target.minY]
                                    where abs(y - edge) * factor < 10 { y = edge }
                                }
                                positions[item.key] = Position(CGPoint(x: x, y: y))
                            })
                    }
                }
            }.frame(height: 210).background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12)).clipped()
            if screens.count > 1 {
                HStack {
                    Picker(
                        L10n.text("Сетка", "Grid"),
                        selection: Binding(get: { deck.preferences.grid ?? 0 }, set: { deck.preferences.grid = $0 })
                    ) {
                        Text(L10n.text("Без сетки", "No Grid")).tag(0)
                        ForEach([8, 16, 32, 64, 100], id: \.self) { step in
                            Text(L10n.text("\(step) пт", "\(step) pt")).tag(step)
                        }
                    }.fixedSize()
                    Spacer()
                    Picker(L10n.text("Главный", "Main Display"), selection: $primary) {
                        ForEach(screens) { item in Text(item.name).tag(item.key) }
                    }.frame(width: 250)
                }
            } else {
                Text(
                    L10n.text(
                        "Подключите монитор или создайте виртуальный экран в Студии, чтобы настроить расположение и видеоповтор.",
                        "Connect another display or create a virtual display in Studio to arrange or mirror your screens."
                    )
                )
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(L10n.text("Открыть Студию", "Open Studio")) { deck.page = .studio }
            }
        }.onAppear { reload() }.onChange(of: Mapping.snapshot(deck.screens)) { _, _ in reload() }
        ForEach(deck.screens) { item in
            Surface {
                HStack {
                    Label(item.name, systemImage: item.icon).font(.headline)
                    Spacer()
                    if item.active && item.mirroredBy == 0 {
                        Button(
                            deck.curtains.covered(item.id)
                                ? L10n.text("Вернуть изображение", "End Blackout")
                                : L10n.text("Чёрный экран", "Blackout")
                        ) {
                            deck.curtains.flip(item)
                        }
                        .help(
                            L10n.text(
                                "Щёлкните в любом месте чёрного экрана, чтобы восстановить изображение.",
                                "Click anywhere on the black screen to bring the picture back."))
                    }
                    if !item.main && Changes.canEnable && !deck.studio.virtualDisplayIDs.contains(item.id)
                        && item.mirroredBy == 0
                    {
                        Button(item.inUse ? L10n.text("Отключить", "Disconnect") : L10n.text("Подключить", "Connect")) {
                            deck.toggleConnection(item)
                        }
                    }
                }
                if item.inUse {
                    let source = deck.screens.first(where: { $0.id == item.mirroredBy })?.key ?? ""
                    let mode = deck.option(item, \.mirror)
                    Toggle(
                        L10n.text("Защищать режим видеоповтора", "Keep mirroring settings"),
                        isOn: .init(get: { mode.wrappedValue != nil }, set: { mode.wrappedValue = $0 ? source : nil })
                    ).disabled(deck.preferences.protection != nil)
                    HStack {
                        Text(item.current?.size.detail ?? "—").foregroundStyle(.secondary)
                        Spacer()
                        if item.canRotate {
                            Menu(L10n.text("Поворот · \(item.rotation)°", "Rotation · \(item.rotation)°")) {
                                ForEach([0, 90, 180, 270], id: \.self) { degrees in
                                    Button("\(degrees)°") { deck.rotate(item, degrees: degrees) }
                                }
                            }.fixedSize()
                        }
                        if item.mirroredBy != 0 {
                            Button(L10n.text("Выключить видеоповтор", "Stop Mirroring")) {
                                deck.mirror(item, source: nil)
                            }
                        } else if screens.count > 1 {
                            Menu(L10n.text("Повторять экран", "Mirror")) {
                                ForEach(screens.filter { $0.id != item.id }) { source in
                                    Button(source.name) { deck.mirror(item, source: source) }
                                }
                            }.fixedSize()
                        }
                    }
                }
            }
        }
        AlignmentEditor()
        WindowRecallView()
    }

    private func frame(_ screen: Screen) -> CGRect {
        .init(origin: positions[screen.key]?.point ?? screen.bounds.origin, size: screen.bounds.size)
    }
    private func reload() {
        primary = screens.first(where: \.main)?.key ?? screens.first?.key ?? ""
        positions = [:]
        for item in screens { positions[item.key] = Position(item.bounds.origin) }
    }
}

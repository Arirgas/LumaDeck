import SwiftUI
import DeckCore

struct AlignmentEditor: View {
    @EnvironmentObject var deck: Deck
    @State private var rule = Placement(target: "", base: "", side: .trailing)
    var body: some View {
        Surface {
            HStack {
                Label("Привязка дисплеев", systemImage: "rectangle.split.2x1").font(.headline)
                Spacer()
                Toggle("Защита", isOn: deck.flag(\.adaptive)).toggleStyle(.switch).disabled(
                    deck.preferences.protection != nil
                )
                .onChange(of: deck.preferences.adaptive) { _, _ in deck.queueProtection() }
            }
            if deck.preferences.protection != nil {
                Text(
                    "Сейчас действует закреплённый профиль. Снимите закрепление в «Автоматизации», чтобы защищать относительные позиции."
                ).foregroundStyle(.secondary)
            }
            Picker(
                "Основной дисплей",
                selection: Binding(get: { deck.preferences.primary ?? "" }, set: { deck.preferences.primary = $0 })
            ) {
                Text("Оставить текущий").tag("")
                ForEach(deck.available) { s in Text(s.name).tag(s.key) }
                if let key = deck.preferences.primary, !key.isEmpty, !deck.available.contains(where: { $0.key == key })
                {
                    Text("Сейчас отключён").tag(key)
                }
            }
            ForEach(deck.preferences.alignment ?? []) { r in
                HStack {
                    Toggle(
                        "",
                        isOn: .init(
                            get: { r.enabled },
                            set: { v in
                                if let i = deck.preferences.alignment?.firstIndex(where: { $0.id == r.id }) {
                                    deck.preferences.alignment?[i].enabled = v
                                }
                            })
                    ).labelsHidden()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(label(r.target) + " · " + r.side.rawValue.lowercased() + " от " + label(r.base))
                        Text(
                            r.orientation.rawValue + " · " + String(Int(r.edge * 100)) + "% / "
                                + String(Int(r.anchor * 100)) + "%"
                        ).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Изменить") { rule = r }
                    Button {
                        deck.preferences.alignment?.removeAll { $0.id == r.id }
                    } label: {
                        Image(systemName: "trash")
                    }.help("Удалить правило")
                }
            }
            if deck.available.count > 1 {
                DisclosureGroup("Положение относительно другого экрана") {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("Расположить", selection: $rule.target) {
                            ForEach(deck.available) { s in Text(s.name).tag(s.key) }
                        }
                        Picker("Сторона", selection: $rule.side) {
                            ForEach(Placement.Side.allCases, id: \.self) { s in Text(s.rawValue).tag(s) }
                        }.pickerStyle(.segmented)
                        Picker("Относительно", selection: $rule.base) {
                            ForEach(deck.available) { s in Text(s.name).tag(s.key) }
                        }
                        Picker("Ориентация", selection: $rule.orientation) {
                            ForEach(Placement.Orientation.allCases, id: \.self) { s in Text(s.rawValue).tag(s) }
                        }.pickerStyle(.segmented)
                        anchor("Положение на дисплее", $rule.edge)
                        anchor("На опорном дисплее", $rule.anchor)
                        if let target = deck.available.first(where: { $0.key == rule.target }),
                            let base = deck.available.first(where: { $0.key == rule.base }), rule.base != rule.target
                        {
                            AnchorPreview(rule: rule, base: base.bounds.size, target: target.bounds.size).frame(
                                height: 128)
                        }
                        HStack {
                            Button("По центру") {
                                rule.edge = 0.5; rule.anchor = 0.5
                            }
                            Spacer()
                            Button("Запомнить привязку") {
                                var items = deck.preferences.alignment ?? []
                                items.removeAll {
                                    $0.id == rule.id || ($0.target == rule.target && $0.orientation == rule.orientation)
                                }
                                items.append(rule)
                                deck.preferences.alignment = items
                                rule.id = UUID()
                            }.disabled(
                                rule.target == rule.base || !deck.available.contains(where: { $0.key == rule.target })
                                    || !deck.available.contains(where: { $0.key == rule.base }))
                        }
                    }.padding(.top, 10)
                }
                HStack {
                    Text(
                        "После смены масштаба точки на соседних краях останутся напротив друг друга. Для сохранения новой раскладки требуется подтверждение."
                    ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Применить правила") { deck.applyAdaptive(automatic: false) }.glassAction(prominent: true)
                }
            }
        }.onAppear { reset() }.onChange(of: deck.available.map(\.key)) { _, _ in reset() }
    }
    private func anchor(_ title: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(title).frame(width: 174, alignment: .leading)
            Slider(value: value, in: 0...1, step: 0.01).accessibilityLabel(title)
            Text("\(Int((value.wrappedValue*100).rounded())) %").monospacedDigit().frame(width: 46)
        }
    }
    private func reset() {
        rule = Placement(
            target: deck.available.dropFirst().first?.key ?? "", base: deck.available.first?.key ?? "", side: .leading)
    }
    private func label(_ key: String) -> String {
        deck.screens.first(where: { $0.key == key })?.name ?? "Отключённый экран"
    }
}
private struct AnchorPreview: View {
    let rule: Placement
    let base, target: CGSize
    var body: some View {
        Canvas { ctx, size in
            let a = CGRect(origin: .zero, size: base)
            guard let origin = try? rule.origin(reference: a, size: target) else { return }
            let b = CGRect(origin: origin, size: target)
            let bounds = a.union(b)
            let scale = min((size.width - 14) / bounds.width, (size.height - 14) / bounds.height)
            ctx.translateBy(x: size.width / 2 - bounds.midX * scale, y: size.height / 2 - bounds.midY * scale)
            for (f, c) in [(a, Color.indigo), (b, Color.lagoon)] {
                let box = f.applying(.init(scaleX: scale, y: scale)).insetBy(dx: 2, dy: 2)
                ctx.fill(Path(roundedRect: box, cornerRadius: 5), with: .color(c))
            }
            let vertical = rule.side == .leading || rule.side == .trailing
            let x = vertical ? (rule.side == .leading ? 0 : a.maxX) : a.width * rule.anchor
            let y = vertical ? a.height * rule.anchor : (rule.side == .top ? 0 : a.maxY)
            ctx.fill(
                Path(ellipseIn: .init(x: x * scale - 5, y: y * scale - 5, width: 10, height: 10)), with: .color(.orange)
            )
        }.background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }
}

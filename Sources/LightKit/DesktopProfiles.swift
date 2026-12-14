import LumaLanguage
import AppKit
import LightBridge
import SwiftUI
import UniformTypeIdentifiers

/// A temporary profile has one owner and one recovery record per physical display.
/// A changed ColorSync path means a user or an app took ownership in the meantime.
struct ProfileRecord: Codable, Equatable {
    let identity: String
    let slot: String
    let previous: String
    let token: UUID

    func file(in directory: URL) -> URL {
        directory.appendingPathComponent("LumaDeck-\(token.uuidString).icc")
    }

    enum Restoration { case restore, unchanged, unavailable }
    func decision(current: String?, directory: URL) -> Restoration {
        guard let current else { return .unavailable }
        return current == file(in: directory).path ? .restore : .unchanged
    }
}

@MainActor
final class DesktopProfiles: ObservableObject {
    @Published private(set) var sessions: [CGDirectDisplayID: ProfileRecord] = [:]
    @Published private(set) var deadline: [CGDirectDisplayID: Date] = [:]
    @Published private(set) var messages: [CGDirectDisplayID: String] = [:]
    private var timers: [CGDirectDisplayID: Task<Void, Never>] = [:]
    private let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LumaDeck/TemporaryProfiles", isDirectory: true)

    private static func identity(_ id: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    private func recordURL(_ identity: String) -> URL {
        directory.appendingPathComponent(identity + ".json")
    }

    func recovery(_ id: CGDirectDisplayID) -> ProfileRecord? {
        guard let uuid = Self.identity(id), let data = try? Data(contentsOf: recordURL(uuid)),
            let saved = try? JSONDecoder().decode(ProfileRecord.self, from: data), saved.identity == uuid
        else { return nil }
        return saved
    }

    func preview(_ data: Data, on id: CGDirectDisplayID, identity: String) throws {
        guard Self.identity(id) == identity, CGDisplayIsActive(id) != 0, CGDisplayIsInMirrorSet(id) == 0,
            sessions[id] == nil, !FileManager.default.fileExists(atPath: recordURL(identity).path),
            let slot = LLProfileSlot(id), let original = LLCurrentICC(id, slot),
            original.isEmpty || FileManager.default.isReadableFile(atPath: original)
        else { throw GradeError.unavailable }
        let record = ProfileRecord(identity: identity, slot: slot, previous: original, token: UUID())
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let profileURL = record.file(in: directory)
        try data.write(to: profileURL, options: .withoutOverwriting)
        do {
            try JSONEncoder().encode(record).write(to: recordURL(identity), options: .withoutOverwriting)
        } catch {
            try? FileManager.default.removeItem(at: profileURL)
            throw error
        }
        messages[id] = nil
        sessions[id] = record
        guard LLCurrentICC(id, slot) == original, LLSetICCProfile(id, slot, profileURL) else {
            restore(id)
            throw GradeError.failed
        }
        deadline[id] = Date().addingTimeInterval(15)
        timers[id] = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            if LLCurrentICC(id, slot) != profileURL.path {
                self?.restore(id)
                self?.messages[id] = GradeError.failed.localizedDescription
                return
            }
            do { try await Task.sleep(for: .milliseconds(14500)) } catch { return }
            self?.restore(id)
        }
    }

    func keep(_ id: CGDirectDisplayID) {
        guard let record = sessions[id], Self.identity(id) == record.identity,
            LLCurrentICC(id, record.slot) == record.file(in: directory).path
        else {
            restore(id)
            return
        }
        timers.removeValue(forKey: id)?.cancel()
        deadline[id] = nil
    }

    @discardableResult
    func restore(_ id: CGDirectDisplayID, afterCrash: Bool = false) -> Bool {
        guard let entry = sessions[id] ?? (afterCrash ? recovery(id) : nil) else { return true }
        timers.removeValue(forKey: id)?.cancel()
        deadline[id] = nil
        guard Self.identity(id) == entry.identity else {
            sessions.removeValue(forKey: id)
            messages[id] = GradeError.restore.localizedDescription
            return false
        }
        messages[id] = nil
        switch entry.decision(current: LLCurrentICC(id, entry.slot), directory: directory) {
        case .unavailable:
            messages[id] = GradeError.restore.localizedDescription
            return false
        case .unchanged:
            messages[id] = GradeError.changed.localizedDescription
        case .restore:
            let previous = entry.previous.isEmpty ? nil : URL(fileURLWithPath: entry.previous)
            guard LLSetICCProfile(id, entry.slot, previous), LLCurrentICC(id, entry.slot) == entry.previous else {
                messages[id] = GradeError.restore.localizedDescription
                return false
            }
        }
        if recovery(id) == entry {
            try? FileManager.default.removeItem(at: entry.file(in: directory))
            try? FileManager.default.removeItem(at: recordURL(entry.identity))
        }
        sessions[id] = nil
        return true
    }

    func restoreAll() {
        for id in Array(sessions.keys) { restore(id) }
    }
}

@MainActor
struct DesktopGradeView: View {
    @ObservedObject var profiles: DesktopProfiles
    @ObservedObject var controller: LightController
    let id: CGDirectDisplayID
    @State private var grade = DesktopGrade()
    @State private var error: String?
    @State private var working = false
    @State private var pending: Task<Void, Never>?

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 11) {
                if profiles.sessions[id] != nil {
                    if let until = profiles.deadline[id] {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(
                                L10n.text(
                                    "Возврат к прежнему профилю через \(max(0,Int(ceil(until.timeIntervalSince(context.date))))) с",
                                    "Restoring the previous profile in \(max(0,Int(ceil(until.timeIntervalSince(context.date))))) s"
                                )
                            )
                            .monospacedDigit().font(.headline)
                        }
                    } else {
                        Label(
                            L10n.text("Временный профиль активен", "Temporary profile active"),
                            systemImage: "checkmark.circle.fill")
                    }
                    HStack {
                        Button(L10n.text("Вернуть прежний профиль", "Restore Previous Profile")) {
                            profiles.restore(id)
                        }
                        if profiles.deadline[id] != nil {
                            Button(L10n.text("Оставить до выхода", "Keep Until Quit")) { profiles.keep(id) }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                } else if profiles.recovery(id) != nil {
                    Text(
                        L10n.text(
                            "Осталась запись о временном профиле. LumaDeck проверит, нужно ли возвращать предыдущий.",
                            "LumaDeck found a temporary profile from a previous session. Check whether the original profile needs to be restored."
                        ))
                    Button(L10n.text("Проверить и восстановить", "Check and Restore")) {
                        profiles.restore(id, afterCrash: true)
                    }
                } else {
                    editor.disabled(working)
                }
                if let text = error ?? profiles.messages[id] {
                    Label(text, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Text(
                    L10n.text(
                        "Экспериментальный SDR-профиль ColorSync. Влияет на приложения с управлением цветом. HDR и отдельные приложения могут игнорировать профиль. При выходе LumaDeck возвращает исходный профиль.",
                        "This experimental SDR ColorSync profile affects color-managed apps. HDR content and some apps may ignore it. LumaDeck restores the original profile when you quit."
                    )
                )
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(9)
        } label: {
            Label(L10n.text("3D LUT рабочего стола", "Desktop 3D LUT"), systemImage: "cube.transparent").font(.headline)
        }
        .onDisappear {
            pending?.cancel()
            working = false
            if profiles.deadline[id] != nil { profiles.restore(id) }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Button(L10n.text("Открыть .cube…", "Open .cube File…")) { choose() }
                if let lut = grade.cube {
                    Text(lut.name).lineLimit(1).truncationMode(.middle)
                    Text("\(lut.dimension)³").foregroundStyle(.secondary)
                    Button(L10n.text("Убрать", "Remove")) { grade.cube = nil }.buttonStyle(.link)
                } else {
                    Text(L10n.text("Можно настроить цвет без файла.", "You can adjust colors without loading a file."))
                        .foregroundStyle(.secondary).font(.callout)
                }
            }
            Picker(L10n.text("Цветовое пространство", "Color space"), selection: $grade.p3) {
                Text("sRGB").tag(false)
                Text("Display P3").tag(true)
            }.pickerStyle(.segmented)
            gradeControl(L10n.text("Насыщенность", "Saturation"), $grade.saturation, 0...2)
            gradeControl(L10n.text("Цветовой тон", "Hue"), $grade.hue, -180...180, angle: true)
            gradeControl(L10n.text("Тени", "Shadows"), $grade.shadows, -1...1)
            gradeControl(L10n.text("Светлые тона", "Highlights"), $grade.highlights, -1...1)
            gradeControl(L10n.text("Интенсивность", "Intensity"), $grade.intensity, 0...1)
            let current = controller.settings(id)
            let conflict = current.hasColor || current.boost > 1
            if conflict {
                Text(
                    L10n.text(
                        "Перед применением ICC сбросьте цветокоррекцию и выключите усиление XDR.",
                        "Reset color adjustments and turn off XDR Boost before applying an ICC profile.")
                )
                .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Button(L10n.text("Сбросить", "Reset")) {
                    grade = DesktopGrade(); error = nil
                }
                Spacer()
                Button(L10n.text("Экспорт ICC…", "Export ICC Profile…")) { build(export: true) }
                Button(L10n.text("Примерить на 15 с", "Preview for 15 Seconds")) { build(export: false) }
                    .buttonStyle(.borderedProminent)
                    .disabled(conflict || grade.isNeutral || CGDisplayIsInMirrorSet(id) != 0)
            }
        }
    }

    private func gradeControl(
        _ label: String, _ binding: Binding<Double>, _ range: ClosedRange<Double>, angle: Bool = false
    ) -> some View {
        HStack {
            Text(label).frame(width: 120, alignment: .leading)
            Slider(value: binding, in: range, step: angle ? 1 : 0.01).accessibilityLabel(label)
            Text(
                String(Int((binding.wrappedValue * (angle ? 1 : 100)).rounded())) + (angle ? "°" : L10n.text(" %", "%"))
            )
            .monospacedDigit().foregroundStyle(.secondary).frame(width: 58, alignment: .trailing)
        }
    }

    private func choose() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .plainText]
        guard picker.runModal() == .OK, let url = picker.url else { return }
        error = nil
        working = true
        pending = Task {
            defer { working = false }
            do {
                let cube = try await Task.detached(priority: .userInitiated) { try DisplayLUT(url: url) }.value
                guard !Task.isCancelled else { return }
                grade.cube = cube
            } catch { self.error = error.localizedDescription }
        }
    }

    private func build(export: Bool) {
        let output: URL?
        if export {
            let picker = NSSavePanel()
            picker.nameFieldStringValue = "LumaDeck.icc"
            picker.allowedContentTypes = [UTType(filenameExtension: "icc") ?? .data]
            guard picker.runModal() == .OK, let url = picker.url else { return }
            output = url
        } else {
            output = nil
        }
        let identity = CGDisplayCreateUUIDFromDisplayID(id).map {
            CFUUIDCreateString(nil, $0.takeRetainedValue()) as String
        }
        working = true
        error = nil
        let request = ICCGenerator(grade: grade)
        pending = Task {
            defer { working = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) { try request.validatedData() }.value
                guard !Task.isCancelled else { return }
                if let output {
                    try data.write(to: output, options: .atomic)
                } else if let identity {
                    let settings = controller.settings(id)
                    guard !settings.hasColor, settings.boost == 1 else { throw GradeError.unavailable }
                    guard !controller.live.preparing, controller.live.members[id] == nil else {
                        error = L10n.text(
                            "Перед примеркой ICC остановите живые фильтры.",
                            "Stop live filters before previewing an ICC profile.")
                        return
                    }
                    try profiles.preview(data, on: id, identity: identity)
                } else {
                    throw GradeError.unavailable
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}

import LumaLanguage
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// The portable file embeds the optional 3D table, never an arbitrary path or
/// a request to start a capture. Validate every user-controlled range before
/// handing values to Core Image or SwiftUI.
struct LivePreset: Codable {
    static let maxBytes = 8 * 1024 * 1024
    let version: Int
    var image: LiveImage
    enum Failure: LocalizedError {
        case invalid
        var errorDescription: String? {
            L10n.text(
                "Нужен корректный пресет фильтров LumaDeck в JSON до 8 МБ.",
                "Choose a valid LumaDeck filter preset in JSON format, up to 8 MB.")
        }
    }

    init(_ value: LiveImage) {
        version = 1
        image = value
        image.strip = false
    }

    static func decode(_ data: Data) throws -> LiveImage {
        guard data.count <= maxBytes, let preset = try? JSONDecoder().decode(Self.self, from: data),
            preset.version == 1
        else { throw Failure.invalid }
        var v = preset.image
        v.strip = false
        let valid: [(Double, ClosedRange<Double>)] = [
            (v.mix, 0...1), (v.strength, 0...1), (v.sharpness, 0...2), (v.definition, 0...2),
            (v.saturation, 0...2), (v.vibrance, -1...1), (v.hue, -180...180), (v.shadow, -1...1),
            (v.highlight, 0...1), (v.contrast, 0.6...1.5), (v.gamma, 0.6...1.8), (v.exposure, -2...2),
            (v.angle, -180...180), (v.scale, 0.4...2), (v.aspect, 0.5...2), (v.offsetX, -0.5...0.5),
            (v.offsetY, -0.5...0.5), (v.trapezoidX, -0.35...0.35), (v.trapezoidY, -0.35...0.35),
            (v.width, 0.05...1), (v.height, 0.05...1), (v.left, 0...1), (v.top, 0...1), (v.edr, 1...2),
        ]
        guard valid.allSatisfy({ $0.1.contains($0.0) }) else { throw Failure.invalid }
        if let cube = v.cube {
            let n = cube.size
            guard (2...65).contains(n), cube.data.count == n * n * n * 16, cube.name.utf8.count <= 1024,
                cube.name.rangeOfCharacter(from: .controlCharacters) == nil
            else { throw Failure.invalid }
            for i in 0..<3 {
                guard (0.000001...10000000).contains(cube.slope[i]), abs(cube.offset[i]) <= 7e11 else {
                    throw Failure.invalid
                }
            }
            let validPixels = cube.data.withUnsafeBytes { bytes in
                for index in 0..<(n * n * n * 4) {
                    let sample = bytes.loadUnaligned(fromByteOffset: index * 4, as: Float.self)
                    if !(0...1).contains(sample) || (index % 4 == 3 && sample != 1) { return false }
                }
                return true
            }
            guard validPixels else { throw Failure.invalid }
        }
        return v
    }

    static func load(_ url: URL) throws -> LiveImage {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try decode(handle.read(upToCount: maxBytes + 1) ?? Data())
    }
}

@MainActor
struct LivePresetControls: View {
    @ObservedObject var desktop: LiveDesktop
    let id: CGDirectDisplayID
    @State private var work: Task<Void, Never>?

    var body: some View {
        HStack {
            Button(L10n.text("Открыть пресет…", "Open Preset…")) { choose(save: false) }
                .disabled(desktop.members[id] != nil || desktop.preparing)
                .help(
                    L10n.text(
                        "Перед загрузкой остановите сеанс, чтобы сначала проверить настройки.",
                        "Stop the current session before loading a preset so you can review its settings first."))
            Button(L10n.text("Сохранить пресет…", "Save Preset…")) { choose(save: true) }
            if work != nil { ProgressView().controlSize(.small) }
        }
        .disabled(work != nil)
        .onDisappear { work?.cancel() }
    }

    private func choose(save: Bool) {
        let picker: NSSavePanel = save ? NSSavePanel() : NSOpenPanel()
        picker.allowedContentTypes = [.json]
        if save { picker.nameFieldStringValue = "LumaDeck Filter.json" }
        guard picker.runModal() == .OK, let url = picker.url else { return }
        let current = desktop.current(id)
        desktop.warning = nil
        work = Task {
            defer { work = nil }
            do {
                if save {
                    try await Task.detached(priority: .userInitiated) {
                        try JSONEncoder().encode(LivePreset(current)).write(to: url, options: .atomic)
                    }.value
                } else {
                    let image = try await Task.detached(priority: .userInitiated) { try LivePreset.load(url) }.value
                    guard !Task.isCancelled, desktop.members[id] == nil, !desktop.preparing else { return }
                    desktop.edit(image, for: id)
                }
            } catch { if !Task.isCancelled { desktop.warning = error.localizedDescription } }
        }
    }
}

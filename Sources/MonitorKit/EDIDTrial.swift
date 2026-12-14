import Foundation

/// A dry run uses only two user-supplied byte strings. It has no hardware,
/// FileManager, UserDefaults or authorization dependencies.
struct EDIDTrial: Codable, Equatable {
    let sourceLength: Int
    let candidateLength: Int
    let changedBytes: Int
    let changedBlocks: [Int]
    let removedVIC: [Int]
    let addedVIC: [Int]
    let preferredTimingChanged: Bool
    let restoredCopy: Bool

    init(original: Data, candidate: Data) throws {
        try EDIDEditor.validate(original)
        try EDIDEditor.validate(candidate, original: original)
        // Recreate the candidate and the backup using independent encodings.
        let backup = original.base64EncodedString()
        var copy = try EDIDEditor.parse(EDIDEditor.hex(candidate))
        guard copy == candidate else { throw OverrideError("Копия EDID не прошла сверку.") }
        let oldModes = try EDIDEditor.vics(in: original)
        let newModes = try EDIDEditor.vics(in: copy)
        removedVIC = Array(oldModes.subtracting(newModes)).sorted()
        addedVIC = Array(newModes.subtracting(oldModes)).sorted()
        sourceLength = original.count
        candidateLength = copy.count
        preferredTimingChanged = original.dropFirst(54).prefix(18) != copy.dropFirst(54).prefix(18)
        let old = Array(original), new = Array(copy)
        let differences = (0..<max(old.count, new.count)).filter { index in
            index >= old.count || index >= new.count || old[index] != new[index]
        }
        changedBytes = differences.count
        changedBlocks = Array(Set(differences.map { $0 / 128 })).sorted()
        guard let decoded = Data(base64Encoded: backup) else { throw DDCError.invalidEDID }
        copy = decoded
        try EDIDEditor.validate(copy)
        guard copy == original else { throw OverrideError("Исходная копия EDID не восстановлена.") }
        restoredCopy = true
    }

    var summary: String {
        let changes = changedBlocks.map(String.init).joined(separator: ", ")
        var lines = [
            "Изменено байт — \(changedBytes). Блоки — \(changes.isEmpty ? "нет" : changes).",
            "Размер — \(sourceLength) → \(candidateLength) байт.",
        ]
        if preferredTimingChanged { lines.append("Изменено первое описание развёртки.") }
        if !removedVIC.isEmpty {
            lines.append("Убраны режимы CTA — " + removedVIC.map(String.init).joined(separator: ", "))
        }
        if !addedVIC.isEmpty {
            lines.append("Добавлены режимы CTA — " + addedVIC.map(String.init).joined(separator: ", "))
        }
        lines.append(
            "Исходная копия восстановлена побайтно в памяти. Совместимость с физическим экраном не проверялась.")
        return lines.joined(separator: "\n")
    }
}

extension MonitorControl {
    public static func previewEDID(original: Data, candidate: Data) throws -> String {
        let result = try EDIDTrial(original: original, candidate: candidate)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(result), as: UTF8.self)
    }
}

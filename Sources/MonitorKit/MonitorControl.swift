import LumaLanguage
import CoreGraphics
import Foundation
import MonitorBridge
import os

struct MonitorSnapshot {
    var edid: EDID
    var readings: [VCP: Reading] = [:]
    var inputs: [UInt16] = []
    var powerStates: [UInt16] = []
}

/// Keep the actual reading immediately preceding the write. A previous
/// UI poll can be seconds old by the time the slider is released.
struct MonitorChange {
    let code: VCP
    let previous: Reading
    let actual: Reading?

    init(_ code: VCP, value: UInt16, apply: ((Reading) throws -> UInt16) throws -> Reading?) throws {
        var initial: Reading?
        actual = try apply { current in
            initial = current
            return value
        }
        guard let initial else { throw DDCError.noReply }
        self.code = code
        previous = initial
    }

    var linkedLevels: (before: UInt16, after: UInt16, maximum: UInt16)? {
        guard let actual, code.continuous || code == .mute else { return nil }
        let mask: UInt16 = code == .mute ? 0xff : .max
        let before = previous.current & mask
        let after = actual.current & mask
        guard before != after else { return nil }
        if code.continuous {
            guard actual.maximum == previous.maximum, actual.maximum > 0,
                max(before, after) <= actual.maximum
            else { return nil }
        }
        return (before, after, actual.maximum)
    }
}

/// Serializes blocking DDC work away from Swift's cooperative thread pool.
/// Reopens the channel for each operation so disconnects do not leave a
/// long-lived IOAVService handle mapped to a different display.
public enum MonitorControl {
    private static let queue = DispatchQueue(label: "LumaDeck.MonitorKit.DDC", qos: .userInitiated)

    public static func brightness(for displayID: CGDirectDisplayID) async throws -> Double {
        try await withDisplay(displayID) { try $0.read(.brightness).normalized() }
    }

    /// Reads a named, allow-listed feature. The result is compact JSON in
    /// the device's raw units, including its reported maximum.
    public static func readVCP(_ name: String, for displayID: CGDirectDisplayID) async throws -> String {
        let custom = try NamedDDC.lookup(name, display: displayID)
        let code = try custom?.code ?? VCP.resolve(name)
        return try await withDisplay(displayID) { channel in
            try code.report(channel.read(code))
        }
    }

    /// The only write path first obtains a valid Get VCP response on this
    /// channel. An input or power switch can disconnect the Mac, so it remains unconfirmed.
    public static func setVCP(_ name: String, value: UInt16, for displayID: CGDirectDisplayID) async throws -> String {
        let custom = try NamedDDC.lookup(name, display: displayID)
        let code = try custom?.code ?? VCP.resolve(name)
        return try await withDisplay(displayID) { channel in
            let result = try channel.apply(code) { current in
                try custom?.validate(value, reading: current)
                return value
            }
            return try code.report(result, requested: value)
        }
    }

    static func identification(for id: CGDirectDisplayID) async throws -> EDID {
        try await withDisplay(id) { $0.edid }
    }

    static func virtualEDID(_ data: Data?, device: OverrideDevice, expected: [Data]) async throws {
        try await withDisplay(device.id) { channel in
            try device.requireCurrent()
            guard expected.contains(channel.edid.data), channel.edid.validBase else {
                throw OverrideError(
                    L10n.text(
                        "Данные монитора изменились. Считайте EDID заново.",
                        "The monitor data has changed. Read the EDID again."))
            }
            if let data { try EDIDEditor.validate(data, original: channel.edid.data) }
            let result = LDMVirtualEDID(channel.pointer, data as CFData?)
            guard result == 0 else {
                throw OverrideError(
                    String(
                        format: L10n.text(
                            "Драйвер отклонил подмену EDID (0x%08X).", "The driver rejected the EDID override (0x%08X)."
                        ), result))
            }
        }
    }

    /// The value is normalized to 0...1 according to the monitor's own VCP maximum.
    public static func setBrightness(_ level: Double, for displayID: CGDirectDisplayID) async throws {
        try await withDisplay(displayID) { channel in
            _ = try channel.apply(.brightness) { try $0.scale(level) }
        }
    }

    static func snapshot(for id: CGDirectDisplayID, codes: [VCP] = VCP.basic) async throws -> MonitorSnapshot {
        // A probe may include many slow features. Stop between queries when
        // SwiftUI removes the panel, including work enqueued on the DDC queue.
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withDisplay(id) { channel in
                var snapshot = MonitorSnapshot(edid: channel.edid)
                guard channel.edid.validBase else { return snapshot }
                for code in codes {
                    if cancelled.withLock({ $0 }) { throw CancellationError() }
                    snapshot.readings[code] = try? channel.read(code)
                }
                if snapshot.readings[.input] != nil, !cancelled.withLock({ $0 }) {
                    snapshot.inputs = (try? channel.options(.input)) ?? []
                }
                if let power = snapshot.readings[.power], !cancelled.withLock({ $0 }) {
                    let states = (try? channel.options(.power)) ?? []
                    snapshot.powerStates = states.filter {
                        (try? VCP.power.validatedTarget($0, current: power, inputs: states)) != nil
                    }
                }
                return snapshot
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    public static var linkedControls: [(name: String, title: String)] {
        (VCP.basic + VCP.advanced + VCP.tv + VCP.sixAxis).filter { $0.continuous || $0 == .mute }.map {
            ($0.name, $0.label)
        }
    }

    public struct LinkedReading: Sendable {
        fileprivate let code: VCP
        fileprivate let reading: Reading
        fileprivate let display: CGDirectDisplayID
        fileprivate let baseEDID: Data
        public var current: UInt16 { code == .mute ? reading.current & 255 : reading.current }
        public var maximum: UInt16 { reading.maximum }
    }

    public static func linkedReading(_ name: String, for id: CGDirectDisplayID) async throws -> LinkedReading {
        guard linkedControls.contains(where: { $0.name == name }) else { throw DDCError.unknownFeature }
        let code = try VCP.resolve(name)
        return try await withDisplay(id) { channel in
            LinkedReading(
                code: code, reading: try channel.read(code), display: id, baseEDID: channel.edid.data.prefix(128))
        }
    }

    /// Abort a delayed group write if either the sink or the knob changed
    /// after the group calculated its relative adjustment.
    public static func applyLinked(_ expected: LinkedReading, value: UInt16) async throws {
        try await withDisplay(expected.display) { channel in
            guard channel.edid.data.prefix(128) == expected.baseEDID else { throw DDCError.offline }
            _ = try channel.apply(expected.code) { current in
                guard current == expected.reading else { throw DDCError.unconfirmed }
                return value
            }
        }
    }

    static func set(_ code: VCP, value: UInt16, for id: CGDirectDisplayID, edid: EDID) async throws -> MonitorChange {
        try await withDisplay(id) { channel in
            guard channel.edid.data.prefix(128) == edid.data.prefix(128) else { throw DDCError.offline }
            return try MonitorChange(code, value: value) { try channel.apply(code, value: $0) }
        }
    }

    private static func withDisplay<T>(_ id: CGDirectDisplayID, _ action: @escaping (Channel) throws -> T) async throws
        -> T
    {
        try Task.checkCancellation()
        guard CGDisplayIsOnline(id) != 0 else { throw DDCError.offline }
        guard CGDisplayIsBuiltin(id) == 0 else { throw DDCError.internalPanel }
        let target = MonitorID(id)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(
                    with: Result {
                        let head = LDMOpenChannels()
                        defer { LDMCloseChannels(head) }
                        var cursor = head
                        var channels: [Channel] = []
                        while let item = cursor {
                            if let edid = EDID(data: LDMEDID(item) as Data) {
                                channels.append(Channel(pointer: item, edid: edid, id: id))
                            }
                            cursor = LDMNext(item)
                        }
                        guard CGDisplayIsOnline(id) != 0, MonitorID(id) == target else { throw DDCError.offline }
                        let index = try target.route(channels: channels.map(\.edid.id), online: onlineIDs())
                        return try action(channels[index])
                    })
            }
        }
    }

    private static func onlineIDs() throws -> [MonitorID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { throw DDCError.offline }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { throw DDCError.offline }
        return ids.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 }.map(MonitorID.init)
    }
}

private struct Channel {
    let pointer: OpaquePointer
    let edid: EDID
    let id: CGDirectDisplayID

    func exchange(_ request: [UInt8], capacity: Int) throws -> [UInt8] {
        guard edid.validBase else { throw DDCError.invalidEDID }
        guard CGDisplayIsOnline(id) != 0, edid.id.matches(MonitorID(id)) else { throw DDCError.offline }
        var reply = [UInt8](repeating: 0, count: capacity)
        guard LDMTransfer(pointer, request, UInt32(request.count), &reply, UInt32(capacity)) else {
            throw DDCError.noReply
        }
        return reply
    }

    func read(_ code: VCP) throws -> Reading {
        for attempt in 0..<3 {
            do {
                let bytes = try exchange(DDC.read(code), capacity: 11)
                return try DDC.parse(bytes, expecting: code)
            } catch let error as DDCError where attempt < 2 && [.noReply, .badFrame].contains(error) {
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        throw DDCError.noReply
    }

    func apply(_ code: VCP, value: (Reading) throws -> UInt16) throws -> Reading? {
        try code.update(read: { try read(code) }, value: value, inputs: { try options(code) }) { target in
            _ = try exchange(DDC.write(code, target), capacity: 0)
        }
    }

    func options(_ code: VCP) throws -> [UInt16] {
        // Cap both bytes and fragment count for malformed or unresponsive sinks.
        var data: [UInt8] = []
        for _ in 0..<32 {
            let offset = UInt16(data.count)
            let command = DDC.request([0xf3, UInt8(offset >> 8), UInt8(truncatingIfNeeded: offset)])
            let response = try exchange(command, capacity: 38)
            let fragment = try DDC.capabilityFragment(response, offset: offset)
            data += fragment
            let inputs = DDC.options(for: code, in: String(decoding: data, as: UTF8.self))
            if !inputs.isEmpty || fragment.isEmpty || fragment.contains(0) { return inputs }
        }
        return []
    }
}

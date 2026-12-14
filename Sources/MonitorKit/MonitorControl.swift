import CoreGraphics
import Foundation
import MonitorBridge

struct MonitorSnapshot {
    var edid: EDID
    var readings: [VCP: Reading] = [:]
    var inputs: [UInt16] = []
}

/// Serializes blocking DDC work away from Swift's cooperative thread pool.
/// Reopens the channel for each operation so disconnects do not leave a
/// long-lived IOAVService handle mapped to a different display.
public enum MonitorControl {
    private static let queue = DispatchQueue(label: "LumaDeck.MonitorKit.DDC", qos: .userInitiated)

    public static func brightness(for displayID: CGDirectDisplayID) async throws -> Double {
        try await withDisplay(displayID) { try $0.read(.brightness).normalized() }
    }

    /// The value is normalized to 0...1 according to the monitor's own VCP maximum.
    public static func setBrightness(_ level: Double, for displayID: CGDirectDisplayID) async throws {
        try await withDisplay(displayID) { channel in
            let current = try channel.read(.brightness)
            let desired = try current.scale(level)
            _ = try channel.apply(.brightness, value: desired, current: current)
        }
    }

    static func snapshot(for id: CGDirectDisplayID) async throws -> MonitorSnapshot {
        try await withDisplay(id) { channel in
            var snapshot = MonitorSnapshot(edid: channel.edid)
            guard channel.edid.validBase else { return snapshot }
            for code in VCP.allCases {
                snapshot.readings[code] = try? channel.read(code)
            }
            if snapshot.readings[.input] != nil {
                snapshot.inputs = (try? channel.inputs()) ?? []
            }
            return snapshot
        }
    }

    static func set(_ code: VCP, value: UInt16, for id: CGDirectDisplayID, edid: EDID) async throws -> Reading? {
        try await withDisplay(id) { channel in
            guard channel.edid.data.prefix(128) == edid.data.prefix(128) else { throw DDCError.offline }
            let current = try channel.read(code)
            return try channel.apply(code, value: value, current: current)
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

    func apply(_ code: VCP, value: UInt16, current: Reading) throws -> Reading? {
        let target: UInt16
        switch code {
        case .brightness, .contrast, .volume:
            guard value <= current.maximum else { throw DDCError.invalidValue }
            target = value
        case .input:
            guard (1...255).contains(value) else { throw DDCError.invalidValue }
            target = value
        case .mute:
            guard [1, 2].contains(value) else { throw DDCError.invalidValue }
            // MCCS 2.2 uses the high byte for screen blanking.
            target = current.current & 0xff00 | value
        }
        if target == current.current { return current }
        _ = try exchange(DDC.write(code, target), capacity: 0)
        // Switching inputs can remove the return path immediately.
        if code == .input { return nil }
        guard let actual = try? read(code), actual.current == target else { throw DDCError.unconfirmed }
        return actual
    }

    func inputs() throws -> [UInt16] {
        // Cap both bytes and fragment count for malformed or unresponsive sinks.
        var data: [UInt8] = []
        for _ in 0..<32 {
            let offset = UInt16(data.count)
            let command = DDC.request([0xf3, UInt8(offset >> 8), UInt8(truncatingIfNeeded: offset)])
            let response = try exchange(command, capacity: 38)
            let fragment = try DDC.capabilityFragment(response, offset: offset)
            data += fragment
            let inputs = DDC.inputCodes(in: String(decoding: data, as: UTF8.self))
            if !inputs.isEmpty || fragment.isEmpty || fragment.contains(0) { return inputs }
        }
        return []
    }
}

import LumaLanguage
import Foundation
import XCTest
@testable import DeviceKit

final class YamahaTests: XCTestCase {
    private let fixture = Data(
        """
        {"response_code":0,"netusb":{},"zone":[
          {"id":"main","func_list":["power","scene","volume","sound_program","mute"],"scene_num":8,
           "input_list":["hdmi1","tv","hdmi1","x&volume=up","../system"],"sound_program_list":["straight","vienna"]},
          {"id":"zone2","func_list":["mute","power","volume"],"input_list":["hdmi3","av2"],
           "sound_program_list":["stereo"],"scene_num":6},
          {"id":"zone3","func_list":["scene","sound_program"],"scene_num":4,
           "input_list":["audio1"],"sound_program_list":["munich"]},
          {"id":"zone4","func_list":["scene"],"scene_num":100000},
          {"id":"../system","func_list":["power"]}]}
        """.utf8)
    private let state = Data(#"{"response_code":0,"power":"on","mute":false,"input":"hdmi3","volume":31}"#.utf8)
    private let accepted = Data(#"{"response_code":0}"#.utf8)
    private func target() throws -> RemoteAddress { try RemoteAddress(host: "192.168.10.8", kind: .musicCast) }

    func testFeaturesAreScopedDeduplicatedAndBounded() throws {
        let zones = try YamahaReceiver.features(fixture)
        XCTAssertEqual(zones.map(\.id), YamahaID.allCases)
        XCTAssertEqual(zones[0].inputs, ["hdmi1", "tv"])
        XCTAssertEqual(zones[0].scenes, Array(1...8))
        XCTAssertEqual(zones[1].programs, [])
        XCTAssertTrue(zones[1].scenes.isEmpty)
        XCTAssertEqual(zones[2].programs, ["munich"])
        XCTAssertTrue(zones[3].scenes.isEmpty)
        XCTAssertTrue(zones[0].buttons.contains(.play))
        XCTAssertFalse(zones[1].buttons.contains(.play))
    }

    func testRequestsNeverUseUnadvertisedActionsOrZone() throws {
        let zones = try YamahaReceiver.features(fixture)
        let remote = try target()
        let paths: [(YamahaZone, YamahaAction, String)] = [
            (zones[1], .input("av2"), "zone2/setInput?input=av2"),
            (zones[2], .scene(4), "zone3/recallScene?num=4"),
            (zones[2], .program("munich"), "zone3/setSoundProgram?program=munich"),
            (zones[1], .key(.wake), "zone2/setPower?power=on"),
            (zones[1], .key(.quieter), "zone2/setVolume?volume=down"),
            (zones[3], .read, "zone4/getStatus"),
        ]
        for (zone, action, tail) in paths {
            let request = try zone.request(action, target: remote, muted: nil)
            XCTAssertEqual(request.url?.absoluteString, "http://192.168.10.8:80/YamahaExtendedControl/v1/" + tail)
            XCTAssertEqual(request.httpMethod, "GET")
        }
        for action: YamahaAction in [
            .input("hdmi1"), .input("av2&power=off"), .program("stereo"), .scene(1), .key(.play), .key(.mute),
        ] {
            XCTAssertThrowsError(try zones[1].request(action, target: remote, muted: nil))
        }
        for number in [0, 5, Int.max] {
            XCTAssertThrowsError(try zones[2].request(.scene(number), target: remote, muted: nil))
        }
        XCTAssertTrue(YamahaAction.scene(2).confirm)
        XCTAssertTrue(YamahaAction.input("av2").confirm)
        XCTAssertTrue(YamahaAction.key(.standby).confirm)
    }

    func testReadModifyReadOnlyOnSelectedZone() async throws {
        var requests = [URLRequest]()
        var replies = [fixture, state, accepted, state]
        let reply = try await YamahaReceiver.exchange(target: target(), zone: .zone2, action: .key(.mute)) { request in
            requests.append(request)
            return replies.removeFirst()
        }
        XCTAssertEqual(reply.current.id, .zone2)
        XCTAssertTrue(reply.status.contains("hdmi3"))
        XCTAssertEqual(
            requests.compactMap { $0.url?.path },
            ["system/getFeatures", "zone2/getStatus", "zone2/setMute", "zone2/getStatus"].map {
                YamahaReceiver.base + $0
            })
        XCTAssertEqual(requests[2].url?.query, "enable=true")
    }

    func testLostZoneDoesNotFallBackToMain() async throws {
        var count = 0
        do {
            _ = try await YamahaReceiver.exchange(target: target(), zone: .zone2, action: .input("av2")) { _ in
                count += 1
                return Data(#"{"response_code":0,"zone":[{"id":"main","input_list":["av2"]}]}"#.utf8)
            }
            XCTFail("Zone disappeared")
        } catch { XCTAssertTrue(error is DeviceIssue) }
        XCTAssertEqual(count, 1)
    }

    func testRejectedAndMalformedReplies() {
        for text in [#"{"response_code":false}"#, #"{"response_code":3}"#, "{}", "null"] {
            XCTAssertThrowsError(try YamahaReceiver.response(Data(text.utf8)))
        }
        XCTAssertThrowsError(
            try YamahaReceiver.features(Data(#"{"response_code":0,"zone":[{"id":"main"},{"id":"main"}]}"#.utf8)))
    }

    func testPowerReadbackFailureIsExplicit() async throws {
        var replies = [fixture, state, accepted]
        let result = try await YamahaReceiver.exchange(target: target(), zone: .zone2, action: .key(.standby)) { _ in
            guard !replies.isEmpty else { throw DeviceIssue("Offline") }
            return replies.removeFirst()
        }
        XCTAssertTrue(result.status.contains(L10n.text("не подтверждено", "Couldn’t confirm")))
    }
}

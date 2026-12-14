import XCTest
@testable import DeckCore

final class ToolProtocolTests: XCTestCase {
    private func call(
        _ s: String,
        _ execute: ([String]) throws -> String = { _ in
            XCTFail("Unexpected dispatch"); return ""
        }
    ) throws -> [String: Any] {
        let data = try XCTUnwrap(ToolProtocol.response(to: Data(s.utf8), run: execute))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    func testHandshakeAndTools() throws {
        let hello = try call(
            #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)
        XCTAssertEqual((hello["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-06-18")
        let answer = try call(#"{"jsonrpc":"2.0","id":7,"method":"tools/list"}"#)
        XCTAssertEqual(((answer["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.count, 2)
    }
    func testNoWriteViaQueryOrNotification() throws {
        let bad = try call(
            #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"display_query","arguments":{"operation":"light","target":"2","value":"1"}}}"#
        )
        XCTAssertNotNil(bad["error"])
        let notice = ToolProtocol.response(
            to: Data(
                #"{"jsonrpc":"2.0","method":"tools/call","params":{"name":"display_change","arguments":{"operation":"reset","target":"1"}}}"#
                    .utf8)
        ) { _ in
            XCTFail(); return ""
        }
        XCTAssertNil(notice)
    }
    func testDispatchAndInvalidFields() throws {
        let good = try call(
            #"{"jsonrpc":"2.0","id":42,"method":"tools/call","params":{"name":"display_change","arguments":{"operation":"light","target":"3","value":"75"}}}"#
        ) { args in
            XCTAssertEqual(args, ["light", "3", "75"])
            return "OK"
        }
        XCTAssertEqual((good["result"] as? [String: Any])?["isError"] as? Bool, false)
        XCTAssertNotNil(try call("{")["error"])
        XCTAssertNotNil(
            try call(
                #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"display_change","arguments":{"operation":"profile","target":"x","extra":"y"}}}"#
            )["error"])
    }
}

extension ToolProtocolTests {
    func testSignalReportIsReadOnly() throws {
        let msg =
            #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"display_query","arguments":{"operation":"signal","target":"3"}}}"#
        let ok = try call(msg) { args in
            XCTAssertEqual(args, ["signal", "3"]); return "{}"
        }
        XCTAssertNil(ok["error"])
        let denied = try call(msg.replacingOccurrences(of: "display_query", with: "display_change"))
        XCTAssertNotNil(denied["error"])
    }
}

import CoreGraphics
import Foundation
import XCTest

@testable import DeckCore

final class WindowPositionsTests: XCTestCase {
    let salt = UUID()
    let main = WindowDesktop(key: "M", usable: CGRect(x: 0, y: 40, width: 1000, height: 800))
    let left = WindowDesktop(key: "L", usable: CGRect(x: -2000, y: -100, width: 2000, height: 1500))

    func app(_ title: String, _ id: String? = nil, rect: CGRect, bundle: String = "test.app") -> ObservedWindow {
        ObservedWindow(bundleID: bundle, identifier: id, title: title, salt: salt, frame: rect)
    }
    func testVisibleFramesAreConvertedToAXCoordinates() {
        let visible = CGRect(x: -2000, y: 1300, width: 1000, height: 760)
        XCTAssertEqual(
            WindowDesktop.accessibilityFrame(visible, mainHeight: 1200),
            CGRect(x: -2000, y: -860, width: 1000, height: 760))
    }
    func testReturnMatchesTitlesWithoutRetainingThemInSnapshot() throws {
        let first = CGRect(x: 200, y: 240, width: 500, height: 400)
        let second = CGRect(x: -2000, y: -100, width: 500, height: 800)
        let a = app("private-document", "private-identifier", rect: first)
        let b = app("other", "private-identifier", rect: second)
        let snapshot = try XCTUnwrap(WindowSnapshot(id: salt, name: "Test", desktops: [main, left], windows: [a, b]))
        let data = try JSONEncoder().encode(snapshot)
        let encoded = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(encoded.contains("private-document"))
        XCTAssertFalse(encoded.contains("private-identifier"))
        let restored = try JSONDecoder().decode(WindowSnapshot.self, from: data)
        let doubled = WindowDesktop(key: "M", usable: CGRect(x: 1000, y: 80, width: 2000, height: 1600))
        let moves = restored.plan(desktops: [left, doubled], windows: [b, a])
        XCTAssertEqual(moves.map(\.index), [0, 1])
        XCTAssertEqual(moves.map(\.destination), [second, CGRect(x: 1400, y: 480, width: 1000, height: 800)])
        XCTAssertTrue(restored.plan(desktops: [main], windows: [a, b]).isEmpty)
    }
    func testAmbiguousAndOpposingIdentifiersAreSkipped() throws {
        let first = app("file", "tab", rect: main.usable)
        let other = app("other", "document", rect: main.usable)
        let duplicate = try XCTUnwrap(WindowSnapshot(id: salt, name: "A", desktops: [main], windows: [first, first]))
        XCTAssertTrue(duplicate.plan(desktops: [main], windows: [first, first]).isEmpty)
        let snapshot = try XCTUnwrap(WindowSnapshot(id: salt, name: "B", desktops: [main], windows: [first, other]))
        let renamed = app("other", "tab", rect: main.usable)
        let switched = app("file", "document", rect: main.usable)
        XCTAssertTrue(snapshot.plan(desktops: [main], windows: [renamed, switched]).isEmpty)
        let unrelated = app("file", "tab", rect: main.usable, bundle: "foreign.app")
        XCTAssertTrue(snapshot.plan(desktops: [main], windows: [unrelated]).isEmpty)
    }
    func testUnavailableAndOffscreenWindowsDoNotCreateUnsafePlans() throws {
        let window = app("item", rect: CGRect(x: -100, y: 60, width: 1300, height: 1000))
        XCTAssertNil(WindowDesktop.signature([left, left]))
        XCTAssertNil(WindowDesktop.signature([WindowDesktop(key: "display-1", usable: main.usable)]))
        XCTAssertNil(WindowSnapshot(id: salt, name: "x", desktops: [main], windows: [app("away", rect: left.usable)]))
        let snapshot = try XCTUnwrap(WindowSnapshot(id: salt, name: "x", desktops: [main], windows: [window]))
        let current = app("renamed", rect: main.usable)
        XCTAssertEqual(snapshot.plan(desktops: [main], windows: [current]).first?.destination, main.usable)
        XCTAssertTrue(snapshot.plan(desktops: [main], windows: [current, current]).isEmpty)
    }
    func testAutoRestoreIsExplicitAndExclusivePerTopology() throws {
        let window = app("item", rect: main.usable)
        let a = try XCTUnwrap(WindowSnapshot(id: salt, name: "a", desktops: [main], windows: [window]))
        let b = try XCTUnwrap(WindowSnapshot(id: UUID(), name: "b", desktops: [main], windows: [window]))
        let other = try XCTUnwrap(WindowSnapshot(id: UUID(), name: "c", desktops: [main, left], windows: [window]))
        XCTAssertFalse(a.automatic)
        let one = WindowSnapshot.settingAutomatic(a.id, enabled: true, in: [a, b, other])
        let two = WindowSnapshot.settingAutomatic(other.id, enabled: true, in: one)
        let swapped = WindowSnapshot.settingAutomatic(b.id, enabled: true, in: two)
        XCTAssertEqual(swapped.map(\.automatic), [false, true, true])
        XCTAssertEqual(
            WindowSnapshot.settingAutomatic(b.id, enabled: false, in: swapped).map(\.automatic), [false, false, true])
    }
}

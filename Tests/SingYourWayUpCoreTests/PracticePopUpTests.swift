import AppKit
import SwiftUI
import XCTest
@testable import SingYourWayUp

final class PracticePopUpTests: XCTestCase {
    @MainActor
    func testChoiceHandlesFullWidthAndKeepsAnExistingCustomValue() async throws {
        var selection = 7
        let binding = Binding(get: { selection }, set: { selection = $0 })
        let choice = PhraseChoice(title: "Repeat", selection: binding, options: [1, 3],
                                  width: PhraseControl.valueWidth) { String($0) }
        let host = NSHostingView(rootView: choice)
        let (popup, window) = try await mount(host)
        defer { window.contentView = nil }

        XCTAssertFalse(popup.pullsDown)
        XCTAssertEqual(popup.accessibilityLabel(), "Repeat")
        XCTAssertEqual(popup.itemTitles, ["1", "3", "7"])
        XCTAssertEqual(popup.titleOfSelectedItem, "7")
        XCTAssertEqual(popup.bounds.width, 120, accuracy: 0.5)
        XCTAssertEqual(popup.bounds.height, 34, accuracy: 0.5)
        let point = popup.convert(NSPoint(x: popup.bounds.maxX - 8, y: popup.bounds.midY), to: host.superview)
        let hit = try XCTUnwrap(host.hitTest(point))
        XCTAssertTrue(hit === popup || hit.isDescendant(of: popup))

        popup.selectItem(at: 1)
        XCTAssertTrue(popup.sendAction(popup.action, to: popup.target))
        XCTAssertEqual(selection, 3)
    }

    @MainActor
    func testActionMenuKeepsSeparatorsAndDisabledItems() async throws {
        var run = false
        let host = NSHostingView(rootView: PhraseMenu(title: "Options", items: [
            .init("Disabled", enabled: false) { XCTFail("Disabled action must not run") },
            .separator,
            .init("Use this", checked: true) { run = true }
        ]))
        let (popup, window) = try await mount(host)
        defer { window.contentView = nil }
        XCTAssertTrue(popup.pullsDown)
        XCTAssertEqual(popup.accessibilityLabel(), "Options")
        let items = try XCTUnwrap(popup.menu?.items)
        XCTAssertFalse(items[1].isEnabled)
        XCTAssertTrue(items[2].isSeparatorItem)
        XCTAssertEqual(items[3].state, .on)
        XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(items[3].action), to: items[3].target, from: items[3]))
        XCTAssertTrue(run)
    }

    @MainActor
    private func mount<Content: View>(_ host: NSHostingView<Content>) async throws -> (PracticePopUpButton, NSWindow) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 60), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        return (try XCTUnwrap(findPopUp(in: host)), window)
    }

    @MainActor
    private func findPopUp(in view: NSView) -> PracticePopUpButton? {
        if let popup = view as? PracticePopUpButton { return popup }
        return view.subviews.lazy.compactMap(findPopUp).first
    }
}

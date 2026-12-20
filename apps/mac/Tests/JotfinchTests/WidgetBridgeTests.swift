import XCTest
@testable import Jotfinch

final class WidgetBridgeTests: XCTestCase {
    func testOnlyFixedWidgetActions() throws {
        for action in [WidgetBridge.Action.newNote, .newChecklist, .openList] {
            XCTAssertEqual(WidgetBridge.action(for: action.url), action)
        }
        for input in ["jotfinch://auth/callback", "jotfinch://widget/new?id=1",
                      "jotfinch://widget/checklist#secret", "jotfinch://widget/list/extra",
                      "jotfinch://widget/%6Eew", "https://widget/new", "jotfinch://user@widget/new",
                      "jotfinch://widget:123/new", "jotfinch://widget/remove"] {
            XCTAssertNil(WidgetBridge.action(for: try XCTUnwrap(URL(string: input))))
        }
    }
}

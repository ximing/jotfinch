import Foundation

enum WidgetBridge {
    enum Action: String {
        case newNote = "jotfinch://widget/new"
        case newChecklist = "jotfinch://widget/checklist"
        case openList = "jotfinch://widget/list"

        var url: URL { URL(string: rawValue)! }
    }

    // Keep widget links independent of the signed-in account. In particular,
    // never accept note IDs, query parameters, text, paths or auth callbacks.
    static func action(for url: URL) -> Action? {
        guard url.baseURL == nil else { return nil }
        return Action(rawValue: url.absoluteString)
    }
}

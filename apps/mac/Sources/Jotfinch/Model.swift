import Foundation

func newID() -> String { UUID().uuidString.lowercased() }
func nowMillis() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

struct Run: Codable, Equatable {
    enum Size: String, Codable, CaseIterable { case s, m, l }
    var text: String
    var bold = false
    var size: Size = .m
}

struct Block: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case text, title, heading, bullet, ordered, check, image
        var isList: Bool { self == .check || self == .bullet || self == .ordered }
    }
    var id = newID()
    var type: Kind = .text
    var checked = false
    var runs: [Run] = []
    var attachmentId: String?
    var text: String { runs.map(\.text).joined() }
    var summary: String { type == .image ? "图片" : text.trimmingCharacters(in: .whitespaces) }

    mutating func append(_ run: Run) {
        guard !run.text.isEmpty else { return }
        if let last = runs.last, last.bold == run.bold, last.size == run.size {
            runs[runs.count - 1].text += run.text
        } else {
            runs.append(run)
        }
    }
}

struct Note: Codable, Equatable {
    var id = newID()
    var rev: Int64 = 0
    var updatedAt = nowMillis()
    var folder = ""
    var pinned = false
    var deleted = false
    var blocks = [Block(type: .title)]

    var lines: [String] { blocks.map(\.summary).filter { !$0.isEmpty } }
    var title: String { String((lines.first ?? "新备忘录").prefix(100)) }
    var summary: String { String(lines.dropFirst().prefix(2).joined(separator: "  ").prefix(160)) }
    var hasContent: Bool { blocks.contains { !$0.summary.isEmpty || $0.type == .check } }
    var imageIDs: Set<String> { Set(blocks.compactMap(\.attachmentId)) }

    func conflictCopy(deletedAtRemote: Bool) -> Note {
        var copy = self
        copy.id = newID()
        copy.rev = 0
        copy.deleted = false
        copy.updatedAt = nowMillis()
        if copy.blocks.first?.type == .image || copy.blocks.isEmpty {
            copy.blocks.insert(Block(type: .title), at: 0)
        }
        let label = deletedAtRemote ? "恢复副本 · " : "冲突副本 · "
        copy.blocks[0].runs.insert(Run(text: label), at: 0)
        return copy
    }
}

struct PushOperation: Codable, Equatable {
    var opId = newID()
    var note: Note
    var base: Note?
}

struct Page: Codable {
    let cursor: Int64
    let notes: [Note]
    let more: Bool
}

struct Record: Codable, Equatable {
    var note: Note
    var base: Note?
    var frozen: PushOperation?
    var rejected: Bool?
    var dirty: Bool { frozen != nil || note != base }
}

struct Summary {
    let id: String
    let title: String
    let detail: String
    let modified: Int64
    let pinned: Bool
    let folder: String
}

/// A task always refers back to its original note and paragraph.
struct Listing {
    let note: Summary
    let task: Block?
}

enum Folder: Hashable {
    case all, pinned, named(String), trash
    var name: String {
        switch self {
        case .all: return "全部备忘"
        case .pinned: return "已置顶"
        case .trash: return "最近删除"
        case let .named(value): return value.isEmpty ? "默认" : value
        }
    }
    var editableName: String? {
        guard case let .named(name) = self, !name.isEmpty else { return nil }
        return name
    }
    static func colorCode(for name: String) -> Int {
        let palette = [0x6459ED,0x3ABFA9,0x59B65A,0xED6347,0xA954D7,0xE8B807]
        return name.isEmpty ? 0xE8B807 : palette[name.utf8.reduce(0) { ($0 + Int($1)) % 6 }]
    }
}

enum FolderError: LocalizedError {
    case invalid, duplicate, missing
    var errorDescription: String? {
        switch self {
        case .invalid: return "请输入 1 到 60 个字符的文件夹名称，并避开系统分类名称。"
        case .duplicate: return "这个文件夹已存在，请换一个名称。"
        case .missing: return "找不到原文件夹，请刷新后重试。"
        }
    }
}

enum Failure: LocalizedError {
    case storage(String), invalidServer, badKey, invalidResponse, http(Int), tooLarge, hiddenAccount
    var errorDescription: String? {
        switch self {
        case let .storage(reason): return "本机存储错误 · \(reason)"
        case .invalidServer: return "请输入 HTTPS 服务地址或本机调试地址"
        case .badKey: return "同步密钥无效，请检查同步设置"
        case .invalidResponse: return "数据格式不兼容，请更新客户端"
        case let .http(code): return "服务暂不可用（\(code)）"
        case .tooLarge: return "请选择小于 10 MB 的 JPEG、PNG 或 WebP 图片"
        case .hiddenAccount: return "无法访问登录钥匙串"
        }
    }
}

import AppKit

enum MarkdownExport {
    enum ExportError: LocalizedError {
        case empty, missingImage
        var errorDescription: String? {
            switch self {
            case .empty: return "没有可以导出的备忘录。"
            case .missingImage: return "有原图尚未下载或无法读取。请联网打开这篇备忘，等图片加载后再导出。"
            }
        }
    }

    static func filename(_ title: String) -> String {
        let separators = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
        let cleaned = title.components(separatedBy: separators).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var name = ""
        for ch in cleaned {
            let fragment = String(ch)
            guard name.utf8.count + fragment.utf8.count < 160 else { break }
            name += fragment
        }
        return name.isEmpty ? "备忘" : name
    }

    static func render(_ note: Note, images: [String: String]) throws -> String {
        var result = ""
        var ordered = 0
        var previousList = false
        for block in note.blocks {
            let list = block.type.isList
            if !result.isEmpty && !(previousList && list) { result += "\n" }
            previousList = list
            if block.type != .ordered { ordered = 0 }
            switch block.type {
            case .title: result += "# "
            case .heading: result += "## "
            case .bullet: result += "- "
            case .ordered: ordered += 1; result += "\(ordered). "
            case .check: result += block.checked ? "- [x] " : "- [ ] "
            case .image:
                guard let id = block.attachmentId, let path = images[id] else { throw ExportError.missingImage }
                result += "![图片](\(path))"
            case .text: break
            }
            for run in block.runs {
                let text = run.text.replacingOccurrences(of: #"([\\*_\[\]#<>~])"#,
                                                        with: #"\\$1"#, options: .regularExpression)
                let tag = run.size == .l ? "big" : run.size == .s ? "small" : ""
                if !tag.isEmpty { result += "<" + tag + ">" }
                if run.bold, let first = text.firstIndex(where: { !$0.isWhitespace }),
                   let last = text.lastIndex(where: { !$0.isWhitespace }) {
                    result += text[..<first] + "**" + text[first...last] + "**" + text[text.index(after:last)...]
                } else { result += text }
                if !tag.isEmpty { result += "</" + tag + ">" }
            }
            result += "\n"
        }
        return result
    }

    /// Stage beside the target directory. Publishing is a single move and is
    /// deferred until the caller has checked the active account again.
    static func prepare(_ notes: [Note], originals: URL, parent: URL) throws -> URL {
        guard !notes.isEmpty else { throw ExportError.empty }
        let files = FileManager.default
        let draft = parent.appendingPathComponent(".jotfinch-export-" + newID(), isDirectory: true)
        try files.createDirectory(at: draft, withIntermediateDirectories: false, attributes: [.posixPermissions:0o700])
        do {
            var images = [String: String]()
            let assets = draft.appendingPathComponent("images", isDirectory: true)
            for (index, note) in notes.enumerated() {
                try Task.checkCancellation()
                for id in note.imageIDs where images[id] == nil {
                    try autoreleasepool {
                        guard UUID(uuidString: id) != nil else { throw ExportError.missingImage }
                        let source = originals.appendingPathComponent(id + ".image")
                        guard let props = try? source.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
                              props.isRegularFile == true, props.isSymbolicLink != true,
                              (props.fileSize ?? Int.max) <= 10 * 1024 * 1024,
                              let data = try? Data(contentsOf: source), let ext = try? ImageImport.fileExtension(for: data)
                        else { throw ExportError.missingImage }
                        if images.isEmpty { try files.createDirectory(at: assets, withIntermediateDirectories: false) }
                        let name = id + "." + ext
                        try data.write(to: assets.appendingPathComponent(name), options: .withoutOverwriting)
                        images[id] = "images/" + name
                    }
                }
                let prefix = notes.count > 1 ? "\(index + 1)-" : ""
                let path = draft.appendingPathComponent(prefix + filename(note.title) + ".md")
                let markdown = try render(note, images: images)
                try Data(markdown.utf8).write(to: path, options: .withoutOverwriting)
            }
            return draft
        } catch {
            try? files.removeItem(at: draft)
            throw error
        }
    }

    static func publish(_ draft: URL, title: String) throws -> URL {
        let parent = draft.deletingLastPathComponent()
        let file = FileManager.default
        var counter = 1
        let base = filename(title)
        while true {
            let folder = parent.appendingPathComponent(base + (counter == 1 ? "" : " \(counter)"), isDirectory:true)
            if !file.fileExists(atPath: folder.path) {
                try file.moveItem(at: draft, to: folder)
                return folder
            }
            counter += 1
        }
    }
}

extension App {
    func exportNotes(_ notes: [Note]? = nil) {
        let owner = scope
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.prompt = "导出到此处"
        picker.message = "将 Markdown 文件和原图放入新文件夹。"
        guard picker.runModal() == .OK, let parent = picker.url, owner == scope else { return }
        do {
            let batch = try notes ?? store.summaries().compactMap { try store.record($0.id)?.note }
            guard !batch.isEmpty else { throw MarkdownExport.ExportError.empty }
            let originals = store.folder
            let title = batch.count == 1 ? batch[0].title : "Jotfinch 备忘录"
            Task {
                do {
                    let draft = try await Task.detached(priority: .utility) {
                        try MarkdownExport.prepare(batch, originals: originals, parent: parent)
                    }.value
                    defer { try? FileManager.default.removeItem(at: draft) }
                    guard owner == scope else { return }
                    let folder = try MarkdownExport.publish(draft, title: title)
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                } catch {
                    guard owner == scope else { return }
                    if case MarkdownExport.ExportError.missingImage = error {
                        for id in Set(batch.flatMap(\.imageIDs)) {
                            if let url = try? store.imageURL(id), !FileManager.default.fileExists(atPath: url.path) {
                                sync.want(id)
                            }
                        }
                    }
                    fail(error)
                }
            }
        } catch { fail(error) }
    }
}

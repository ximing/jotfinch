import XCTest
@testable import Jotfinch

final class IntegrationTests: XCTestCase {
    func testSharedChecklist() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["JF_TEST_KEY_FILE"], let address = env["JF_TEST_SERVER"],
              let mode = env["JF_TEST_ACTION"] else { throw XCTSkip("Set JF_TEST_SERVER, JF_TEST_KEY_FILE and JF_TEST_ACTION for a disposable test instance.") }
        let key = try String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let service = Service(base: try Service.validate(address), key: key)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(newID())
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try Store(at: root)

        func pull() async throws {
            while true {
                let page = try await service.changes(since: store.cursor())
                try store.consume(page)
                if !page.more { return }
            }
        }
        try await pull()
        let title = env["JF_TEST_TITLE"] ?? "周末购物清单"
        let id = try store.summaries().first { $0.title == title }?.id
        if mode == "create" {
            guard id == nil else { return XCTFail("已有同名清单，避免覆盖") }
            try store.save(Note(blocks: [
                Block(type: .title, runs: [Run(text: title)]),
                Block(type: .check, runs: [Run(text: "鸡蛋")]),
                Block(type: .check, runs: [Run(text: "牛奶", bold: true)])
            ]))
        } else {
            let noteID = try XCTUnwrap(id)
            var note = try XCTUnwrap(store.record(noteID)?.note)
            let position = try XCTUnwrap(note.blocks.firstIndex { $0.type == .check && $0.text.contains("鸡蛋") })
            switch mode {
            case "check": note.blocks[position].checked = true
            case "add":
                if !note.blocks.contains(where: { $0.text == "咖啡" }) {
                    note.blocks.append(Block(type: .check, runs: [Run(text: "咖啡")]))
                }
            case "verify":
                XCTAssertTrue(note.blocks[position].checked)
                XCTAssertTrue(note.blocks.contains { $0.text == "牛奶" && $0.runs.contains { $0.bold } })
                XCTAssertEqual(note.blocks.filter { $0.text == "咖啡" }.count, 1)
                return
            default: return XCTFail("unsupported test action")
            }
            note.updatedAt = nowMillis()
            try store.save(note)
        }
        if let op = try store.next() {
            let (server, conflict) = try await service.send(op)
            XCTAssertFalse(conflict)
            XCTAssertEqual(server.blocks, op.note.blocks)
            try store.acknowledge(op, server: server, conflict: conflict)
            try await pull()
            XCTAssertEqual(try store.record(server.id)?.note, server)
            XCTAssertNil(try store.next())
        }
    }
}

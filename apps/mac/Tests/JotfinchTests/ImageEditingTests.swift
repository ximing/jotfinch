import AppKit
import XCTest
@testable import Jotfinch

/// A private pasteboard with an AppKit window coordinate. No system mouse
/// events and no access to the user's general pasteboard are required.
@MainActor
private final class EditorDrop: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    weak var draggingDestinationWindow: NSWindow?
    var draggingSourceOperationMask: NSDragOperation = .copy
    let draggedImageLocation: NSPoint = .zero
    nonisolated var draggedImage: NSImage? { nil }
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 7
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight = .none
    init(_ board: NSPasteboard, at point: NSPoint, in window: NSWindow) {
        draggingPasteboard = board
        draggingLocation = point
        draggingDestinationWindow = window
    }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem,Int,UnsafeMutablePointer<ObjCBool>) -> Void) {}
}

final class ImageEditingTests: XCTestCase {
    @MainActor private func samplePNG() throws -> Data {
        let image = NSImage(size:NSSize(width:90,height:60))
        image.lockFocus()
        NSColor.systemOrange.setFill()
        NSRect(x:0,y:0,width:90,height:60).fill()
        image.unlockFocus()
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(image.tiffRepresentation)))
        return try XCTUnwrap(bitmap.representation(using:.png,properties:[:]))
    }

    func testFinderMultipleFilesReplaceAcrossFormattedParagraphsAndUndo() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(newID())
            defer { try? FileManager.default.removeItem(at:folder) }
            let store = try Store(at:folder)
            let editor = BodyView.create(compact:false)
            editor.importImages = { try ImageImport.importImages(from:$0,into:store) }
            editor.loadImage = { try? store.imageURL($0) }
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let data = try samplePNG()
            let files = try ["相册 1.png","相册 2.png"].map { name in
                let file = folder.appendingPathComponent(name)
                try data.write(to:file)
                let item = NSPasteboardItem()
                item.setString(name,forType:.string)
                item.setString(file.absoluteString,forType:.fileURL)
                return item
            }
            XCTAssertTrue(board.writeObjects(files))
            let original = [
                Block(type:.title,runs:[Run(text:"标题")]),
                Block(type:.bullet,runs:[Run(text:"🍊你好",bold:true,size:.l),Run(text:"替换")]),
                Block(type:.text,runs:[Run(text:"选中")]),
                Block(type:.check,checked:true,runs:[Run(text:"直到"),Run(text:"剩余🌼",bold:true,size:.s)]),
                Block(type:.ordered,runs:[Run(text:"结尾")])
            ]
            editor.load(original,reset:true)
            let range = (editor.string as NSString).range(of:"替换\n选中\n直到")
            editor.setSelectedRange(range)
            XCTAssertTrue(editor.readSelection(from:board,type:.string))
            XCTAssertEqual(editor.blocks.map(\.type),[.title,.bullet,.image,.image,.check,.ordered])
            XCTAssertEqual(editor.blocks[1].id,original[1].id)
            XCTAssertEqual(editor.blocks[1].runs,[original[1].runs[0]])
            XCTAssertEqual(editor.blocks[4].id,original[3].id)
            XCTAssertEqual(editor.blocks[4].runs,[original[3].runs[1]])
            XCTAssertTrue(editor.blocks[4].checked)
            XCTAssertEqual(editor.blocks[5],original[4])
            XCTAssertEqual(editor.selectedRange().location,(editor.string as NSString).range(of:"剩余").location)
            XCTAssertFalse(editor.string.contains(".png"))
            let inserted = editor.blocks
            let ids = inserted.compactMap(\.attachmentId)
            XCTAssertEqual(Set(ids).count,2)
            for id in ids { XCTAssertEqual(try Data(contentsOf:store.imageURL(id)),data) }
            XCTAssertEqual(try store.pendingImages().count,2)
            editor.undoEdit()
            XCTAssertEqual(editor.blocks,original)
            XCTAssertEqual(editor.selectedRange(),range)
            editor.undoEdit(redo:true)
            XCTAssertEqual(editor.blocks,inserted)
        }
    }

    func testTextPasteNeverReadsPathsAndFailuresDoNotEdit() async {
        await MainActor.run {
            _ = NSApplication.shared
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let editor = BodyView.create(compact:true)
            var attempts = 0
            var errors = 0
            editor.importImages = { _ in attempts += 1; throw ImageImport.ImportError.notImage }
            editor.importFailed = { _ in errors += 1 }
            board.setString("/tmp/ordinary.png\r\n第二行\u{fffc}",forType:.string)
            XCTAssertTrue(editor.readSelection(from:board))
            XCTAssertEqual(editor.string,"/tmp/ordinary.png\n第二行")
            XCTAssertEqual(attempts,0)
            let saved = editor.blocks
            board.clearContents()
            board.setString("bad.png",forType:.string)
            board.setData(Data([0,1,2]),forType:.png)
            XCTAssertFalse(editor.readSelection(from:board))
            XCTAssertEqual(attempts,1)
            XCTAssertEqual(errors,1)
            XCTAssertEqual(editor.blocks,saved)
            editor.isEditable = false
            XCTAssertFalse(editor.readSelection(from:board))
            XCTAssertEqual(attempts,1)
            XCTAssertEqual(editor.blocks,saved)
        }
    }

    func testDropAtWindowLocationPreservesSelectionElsewhere() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setData(try samplePNG(),forType:.png)
            for compact in [true,false] {
                let editor = BodyView.create(compact:compact)
                let window = NSWindow(contentRect:NSRect(x:0,y:0,width:440,height:320),styleMask:.borderless,backing:.buffered,defer:false)
                window.contentView = editor
                window.isReleasedWhenClosed = false
                defer { window.close() }
                let id = newID()
                editor.importImages = { _ in [id] }
                let text = [Block(type:.heading,runs:[Run(text:"前后",bold:true,size:.l)]),Block(runs:[Run(text:"保留选区")])]
                editor.load(text,reset:true)
                editor.setSelectedRange((editor.string as NSString).range(of:"保留选区"))
                let manager = try XCTUnwrap(editor.layoutManager)
                let container = try XCTUnwrap(editor.textContainer)
                let glyph = manager.glyphRange(forCharacterRange:NSRange(location:1,length:1),actualCharacterRange:nil)
                let box = manager.boundingRect(forGlyphRange:glyph,in:container)
                let origin = editor.textContainerOrigin
                let point = NSPoint(x:origin.x + box.minX + 1,y:origin.y + box.midY)
                let drop = EditorDrop(board,at:editor.convert(point,to:nil),in:window)
                XCTAssertEqual(editor.draggingEntered(drop),.copy)
                XCTAssertEqual(editor.draggingUpdated(drop),.copy)
                XCTAssertTrue(editor.prepareForDragOperation(drop))
                XCTAssertTrue(editor.performDragOperation(drop))
                XCTAssertEqual(editor.blocks.map(\.text),["前","","后","保留选区"])
                XCTAssertEqual(editor.blocks[1].attachmentId,id)
                XCTAssertEqual(editor.blocks[2].runs,[Run(text:"后",bold:true,size:.l)])
                XCTAssertNotEqual(editor.blocks[0].id,editor.blocks[2].id)
                editor.undoEdit()
                XCTAssertEqual(editor.blocks,text)
                editor.isEditable = false
                XCTAssertEqual(editor.draggingEntered(drop),[])
                XCTAssertFalse(editor.performDragOperation(drop))
                XCTAssertEqual(editor.blocks,text)
            }
        }
    }
}

extension ImageEditingTests {
    func testFirstImageOnlyPasteTypingRemovalAndFilePromise() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(newID())
            defer { try? FileManager.default.removeItem(at:folder) }
            let store = try Store(at:folder)
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let bytes = try samplePNG()
            XCTAssertTrue(board.setData(bytes,forType:.png))
            XCTAssertNil(board.string(forType:.string))
            let editor = BodyView.create(compact:true)
            editor.importImages = { try ImageImport.importImages(from:$0,into:store) }
            editor.loadImage = { try? store.imageURL($0) }
            let window = NSWindow(contentRect:NSRect(x:0,y:0,width:360,height:340),styleMask:.borderless,backing:.buffered,defer:false)
            window.contentView = editor
            window.isReleasedWhenClosed = false
            defer { window.close() }
            XCTAssertTrue(editor.readSelection(from:board))
            XCTAssertEqual(editor.blocks.map(\.type),[.image,.text])
            XCTAssertEqual(editor.selectedRange().location,2)
            editor.deleteBackward(nil)
            XCTAssertEqual(editor.string,"")
            editor.undoEdit()
            XCTAssertEqual(editor.selectedRange().location,2)
            let id = try XCTUnwrap(editor.blocks[0].attachmentId)
            let file = try ImageFile(id:id,url:store.imageURL(id))
            let promise = ImagePromise(file:file)
            let provider = promise.provider()
            let filename = promise.filePromiseProvider(provider,fileNameForType:provider.fileType)
            XCTAssertTrue(filename.hasSuffix(".png"))
            let target = folder.appendingPathComponent(filename)
            var completed = false
            promise.filePromiseProvider(provider,writePromiseTo:target) { error in
                XCTAssertNil(error)
                completed = true
            }
            XCTAssertTrue(completed)
            XCTAssertEqual(try Data(contentsOf:target),bytes)
            try file.copy(to:board)
            XCTAssertEqual(board.data(forType:.png),bytes)
            editor.insertText("下午三点",replacementRange:editor.selectedRange())
            editor.insertNewline(nil)
            editor.insertText("喝茶",replacementRange:editor.selectedRange())
            XCTAssertEqual(editor.blocks.map(\.text),["","下午三点","喝茶"])
            XCTAssertEqual(editor.blocks[0].attachmentId,id)
            let afterTyping = editor.blocks
            editor.setSelectedRange(NSRange(location:1,length:0))
            editor.deleteBackward(nil)
            XCTAssertEqual(editor.blocks.map(\.text),["下午三点","喝茶"])
            XCTAssertFalse(editor.blocks.contains(where:{ $0.type == .image }))
            editor.undoEdit()
            XCTAssertEqual(editor.blocks,afterTyping)
            editor.undoEdit(redo:true)
            XCTAssertFalse(editor.blocks.contains(where:{ $0.type == .image }))
        }
    }
}

extension ImageEditingTests {
    func testPasteMenuAcceptsImageOnlyBoardAndRejectsTrash() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let data = try samplePNG()
            let editor = BodyView.create(compact:false)
            editor.pasteSource = { board }
            editor.importImages = { _ in [newID()] }
            let menu = NSMenuItem(title:"粘贴",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
            for type in [NSPasteboard.PasteboardType.png,.tiff] {
                board.clearContents()
                let payload = type == .png ? data : try XCTUnwrap(NSImage(data:data)?.tiffRepresentation)
                XCTAssertTrue(board.setData(payload,forType:type))
                XCTAssertNil(board.string(forType:.string))
                XCTAssertTrue(editor.validateMenuItem(menu))
                XCTAssertTrue(editor.validateUserInterfaceItem(menu))
                XCTAssertTrue(NSApp.sendAction(menu.action!,to:editor,from:menu))
                XCTAssertEqual(editor.blocks.filter { $0.type == .image }.count,1)
                editor.undoEdit()
            }
            editor.isEditable = false
            XCTAssertFalse(editor.validateMenuItem(menu))
            XCTAssertFalse(editor.validateUserInterfaceItem(menu))
        }
    }

    func testShortcutRequiresOptInAndKnownPhysicalCombination() {
        var shortcut = QuickShortcut()
        XCTAssertNil(shortcut.registration)
        shortcut.enabled = true
        XCTAssertEqual(shortcut.name,"⌃⌥⌘J")
        XCTAssertNotNil(shortcut.registration)
        shortcut.combination = ""
        XCTAssertNil(shortcut.registration)
        shortcut.combination = "⌃⌥⇧⌘"
        shortcut.key = "4"
        XCTAssertNotNil(shortcut.registration)
        shortcut.key = "unsupported"
        XCTAssertNil(shortcut.registration)
    }
}

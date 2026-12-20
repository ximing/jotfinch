import AppKit
import XCTest
@testable import Jotfinch

final class VisionSmokeTests: XCTestCase {
    func testRecognitionOfChineseAndEnglishInOneImage() async throws {
        guard ProcessInfo.processInfo.environment["JF_TEST_VISION"] == "1" else {
            throw XCTSkip("Set JF_TEST_VISION=1 to exercise the installed Vision models.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("jf-vision-" + newID())
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("fixture.png")
        let store = try Store(at:root)
        let done = expectation(description:"indexed")
        let index = await MainActor.run { ImageTextIndex() }
        let note = try await MainActor.run {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:1300,pixelsHigh:430,
                        bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,
                        colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = try XCTUnwrap(NSGraphicsContext(bitmapImageRep:bitmap))
            NSColor.white.setFill()
            NSRect(x:0,y:0,width:1300,height:430).fill()
            let style:[NSAttributedString.Key: Any] = [.font:NSFont.systemFont(ofSize:96,weight:.medium),
                                                       .foregroundColor:NSColor.black]
            ("山谷自行车俱乐部" as NSString).draw(at:NSPoint(x:80,y:245),withAttributes:style)
            ("BICYCLE CLUB" as NSString).draw(at:NSPoint(x:80,y:65),withAttributes:style)
            NSGraphicsContext.restoreGraphicsState()
            try XCTUnwrap(bitmap.representation(using:.png,properties:[:])).write(to:file)
            let attachment = try XCTUnwrap(ImageImport.importFiles([file],into:store).first)
            let n = Note(blocks:[Block(type:.title,runs:[Run(text:"出行")]), Block(type:.image,attachmentId:attachment)])
            try store.save(n)
            index.start(store:store) { done.fulfill() }
            return n
        }
        await fulfillment(of:[done],timeout:30)
        try await MainActor.run {
            index.stop()
            for term in ["自行车", "BICYCLE"] {
                XCTAssertEqual(try store.summaries(search:term).first?.id, note.id)
                XCTAssertEqual(try store.matchingBlock(noteID:note.id,search:term),note.blocks[1].id)
            }
        }
    }
}

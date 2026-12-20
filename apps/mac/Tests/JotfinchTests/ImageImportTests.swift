import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Jotfinch

final class ImageImportTests: XCTestCase {
    static func sample(_ type: UTType, width: Int = 320, height: Int = 102, rotated: Bool = false) throws -> Data {
        let alpha = type == .png || type == .tiff
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: alpha ? 0.5 : 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let buffer = NSMutableData()
        let dst = try XCTUnwrap(CGImageDestinationCreateWithData(buffer, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dst, try XCTUnwrap(context.makeImage()),
                                   [kCGImagePropertyOrientation: rotated ? 6 : 1] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dst))
        return buffer as Data
    }

    private func isolated(_ test: @MainActor (Store, NSPasteboard, URL) throws -> Void) async throws {
        try await MainActor.run {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("jf-import-" + newID())
            let board = NSPasteboard.withUniqueName()
            defer {
                board.releaseGlobally()
                try? FileManager.default.removeItem(at: directory)
            }
            try test(Store(at: directory.appendingPathComponent("a")), board, directory)
        }
    }

    func testFinderMultiFileKeepsOrderBytesAndOfflineOutbox() async throws {
        try await isolated { store, board, root in
            let png = try Self.sample(.png, width: 96, height: 5000)
            let jpeg = try Self.sample(.jpeg)
            let a = root.appendingPathComponent("短途旅行.jpeg")
            let b = root.appendingPathComponent("other image.png")
            try png.write(to: a)
            try jpeg.write(to: b)
            XCTAssertTrue(board.writeObjects([a as NSURL, b as NSURL]))
            XCTAssertTrue(ImageImport.canRead(board))
            let ids = try ImageImport.importImages(from: board, into: store)
            XCTAssertEqual(ids.count, 2)
            XCTAssertNotEqual(ids.first, ids.last)
            XCTAssertEqual(try Data(contentsOf: a), png)
            XCTAssertEqual(try Data(contentsOf: b), jpeg)
            try FileManager.default.removeItem(at: a)
            let reopened = try Store(at: store.folder)
            XCTAssertEqual(try Data(contentsOf: reopened.imageURL(ids[0])), png)
            XCTAssertEqual(try Data(contentsOf: reopened.imageURL(ids[1])), jpeg)
            let queue = Dictionary(uniqueKeysWithValues: try reopened.pendingImages())
            XCTAssertEqual(queue, [ids[0]:"image/png", ids[1]:"image/jpeg"])
            let other = try Store(at: root.appendingPathComponent("b"))
            XCTAssertTrue(try other.pendingImages().isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: try other.imageURL(ids[0]).path))
            try reopened.uploaded(ids[0])
            XCTAssertEqual(try reopened.pendingImages().map { $0.0 }, [ids[1]])
        }
    }

    func testAtomicFailureAndNoPathOrRemoteURLLoading() async throws {
        try await isolated { store, board, root in
            let good = root.appendingPathComponent("ok.png")
            let bad = root.appendingPathComponent("bad.png")
            try Self.sample(.png).write(to: good)
            try Data("not an image".utf8).write(to: bad)
            XCTAssertThrowsError(try ImageImport.importFiles([good,bad], into: store))
            XCTAssertTrue(try store.pendingImages().isEmpty)
            let files = try FileManager.default.contentsOfDirectory(atPath: store.folder.path)
            XCTAssertFalse(files.contains { $0.hasSuffix(".image") || $0.hasPrefix(".import-") })
            XCTAssertTrue(board.setString(good.path, forType: .string))
            XCTAssertFalse(ImageImport.canRead(board))
            XCTAssertTrue(try ImageImport.importImages(from: board, into: store).isEmpty)
            XCTAssertThrowsError(try ImageImport.importFiles([URL(string:"https://example.invalid/image.png")!],into:store))
            XCTAssertThrowsError(try ImageImport.importFiles([URL(string:"file://example.invalid/private.png")!],into:store))
            XCTAssertThrowsError(try ImageImport.importFiles([root], into: store))
            XCTAssertTrue(try store.pendingImages().isEmpty)
        }
    }

    func testRawBitmapAndNSImagePreserveDimensionsAndTransparency() async throws {
        try await isolated { store, board, _ in
            let tiff = try Self.sample(.tiff)
            XCTAssertTrue(board.setData(tiff, forType: .tiff))
            XCTAssertTrue(ImageImport.canRead(board))
            let id = try XCTUnwrap(ImageImport.importImages(from: board, into: store).first)
            let bytes = try Data(contentsOf: store.imageURL(id))
            XCTAssertEqual(try ImageImport.fileExtension(for: bytes), "png")
            let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
            let pixels = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(pixels.width, 320)
            XCTAssertEqual(pixels.height, 102)
            XCTAssertTrue([.first,.last,.premultipliedFirst,.premultipliedLast].contains(pixels.alphaInfo))
            board.clearContents()
            let image = try XCTUnwrap(NSImage(data: tiff))
            XCTAssertTrue(board.writeObjects([image]))
            XCTAssertTrue(ImageImport.canRead(board))
            XCTAssertEqual(try ImageImport.importImages(from: board, into: store).count, 1)
        }
    }

    func testRawPNGPreferredAndOrientationNormalized() async throws {
        try await isolated { store, board, _ in
            let first = NSPasteboardItem()
            let second = NSPasteboardItem()
            let png = try Self.sample(.png)
            first.setData(png, forType:.png)
            first.setData(try Self.sample(.tiff), forType:.tiff)
            first.setString("caption",forType:.string)
            second.setData(try Self.sample(.jpeg, rotated:true),forType:.init(UTType.jpeg.identifier))
            XCTAssertTrue(board.writeObjects([first,second]))
            let ids = try ImageImport.importImages(from:board,into:store)
            XCTAssertEqual(ids.count,2)
            XCTAssertEqual(try Data(contentsOf:store.imageURL(ids[0])),png)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(store.imageURL(ids[1]) as CFURL,nil))
            let pixels = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
            XCTAssertEqual(pixels.width,102)
            XCTAssertEqual(pixels.height,320)
        }
    }
}

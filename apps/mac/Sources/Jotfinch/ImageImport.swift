import AppKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum ImageImport {
    static let fileTypes: [UTType] = [.png, .jpeg, .webP, .tiff, .heic, .heif, .bmp]
    static let readableTypes: [NSPasteboard.PasteboardType] =
        [.fileURL] + fileTypes.map { .init($0.identifier) }

    private static let inputLimit = 64 * 1024 * 1024
    private static let outputLimit = 10 * 1024 * 1024
    private static let pixelLimit = 64_000_000
    private static let maxSide = 4096

    enum ImportError: LocalizedError {
        case unavailable, notImage, notLocal, oversized, dimensions, conversion, storage

        var errorDescription: String? {
            switch self {
            case .unavailable: return "无法读取图片。请确认文件已下载到本机，或重新复制图片。"
            case .notImage: return "只支持有效的 PNG、JPEG、WebP、TIFF、HEIC、HEIF 或 BMP 图片。"
            case .notLocal: return "请先把图片保存到本机，再拖入备忘录。"
            case .oversized: return "单张原图不能超过 64 MiB，请缩小后再试。"
            case .dimensions: return "图片尺寸过大。请选择不超过 6400 万像素的图片。"
            case .conversion: return "无法将图片转换为 10 MiB 以内的通用格式，请缩小后再试。"
            case .storage: return "未能保存这批图片，请检查本机存储空间后再试。"
            }
        }
    }

    // Inspect only advertised representations during validation/drag tracking.
    // In particular, neither a plain-text path nor an HTTP URL is an image.
    static func canRead(_ board: NSPasteboard) -> Bool {
        board.availableType(from: readableTypes) != nil
    }

    nonisolated static func fileExtension(for data: Data) throws -> String {
        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(image), let type = UTType(identifier as String),
              CGImageSourceGetCount(image) > 0 else { throw ImportError.notImage }
        switch type {
        case .jpeg: return "jpg"
        case .png: return "png"
        case .webP: return "webp"
        default: throw ImportError.notImage
        }
    }

    static func importImages(from board: NSPasteboard, into store: Store) throws -> [String] {
        guard canRead(board) else { return [] }
        guard let items = board.pasteboardItems, !items.isEmpty else { throw ImportError.unavailable }
        return try save(count: items.count, into: store) { index in
            let item = items[index]
            if item.types.contains(.fileURL) {
                guard let raw = item.string(forType: .fileURL), let file = URL(string: raw) else {
                    throw ImportError.notLocal
                }
                return try read(file)
            }
            for type in readableTypes.dropFirst() where item.types.contains(type) {
                if let data = item.data(forType: type), !data.isEmpty { return data }
            }
            throw ImportError.notImage
        }
    }

    static func importFiles(_ urls: [URL], into store: Store) throws -> [String] {
        try save(count: urls.count, into: store) { try read(urls[$0]) }
    }

    private static func save(count: Int, into store: Store, read: (Int) throws -> Data) throws -> [String] {
        do {
            return try store.importImages(count: count) { try normalize(read($0)) }
        } catch let reason as ImportError { throw reason }
        catch { throw ImportError.storage }
    }

    private static func read(_ file: URL) throws -> Data {
        guard file.isFileURL, file.path.hasPrefix("/"), file.user == nil, file.password == nil,
              file.port == nil, file.query == nil, file.fragment == nil,
              ["", "localhost"].contains(file.host?.lowercased() ?? "") else { throw ImportError.notLocal }
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        do {
            let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .volumeIsLocalKey,
                                                           .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
            guard values.volumeIsLocal == true else { throw ImportError.notLocal }
            guard values.isRegularFile == true else { throw ImportError.notImage }
            if values.isUbiquitousItem == true, values.ubiquitousItemDownloadingStatus == .notDownloaded {
                throw ImportError.unavailable
            }
            guard let length = values.fileSize, length > 0 else { throw ImportError.notImage }
            guard length <= inputLimit else { throw ImportError.oversized }
            let source = try FileHandle(forReadingFrom: file)
            defer { try? source.close() }
            guard let bytes = try source.read(upToCount: length + 1), bytes.count == length
            else { throw ImportError.unavailable }
            return bytes
        } catch let reason as ImportError { throw reason }
        catch { throw ImportError.unavailable }
    }

    private static func normalize(_ data: Data) throws -> (Data, String) {
        guard data.count <= inputLimit else { throw ImportError.oversized }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, options),
              let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
              fileTypes.contains(type), CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { throw ImportError.notImage }
        guard width <= pixelLimit / height else { throw ImportError.dimensions }

        let originalSide = max(width, height)
        let upright = (props[kCGImagePropertyOrientation] as? Int ?? 1) == 1
        let keep = [UTType.png, .jpeg, .webP].contains(type) && upright && data.count <= outputLimit
        var side = min(originalSide, maxSide)
        repeat {
            let settings = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: keep ? min(side, 128) : side
            ] as CFDictionary
            guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, settings),
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
            else { throw ImportError.notImage }

            // The signature and a real decode, never the filename or pasteboard
            // label, determine which bytes can be sent to other clients.
            if keep {
                switch type {
                case .png: return (data, "image/png")
                case .jpeg: return (data, "image/jpeg")
                case .webP: return (data, "image/webp")
                default: break
                }
            }
            let alpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(bitmap.alphaInfo)
            let usePNG = alpha || type == .tiff || type == .bmp || type == .png
            if usePNG, let png = encoded(bitmap, as: .png), png.count <= outputLimit { return (png, "image/png") }
            if !alpha, let jpeg = encoded(bitmap, as: .jpeg), jpeg.count <= outputLimit { return (jpeg, "image/jpeg") }
            side = side * 3 / 4
        } while side >= 512
        throw ImportError.conversion
    }

    private static func encoded(_ image: CGImage, as type: UTType) -> Data? {
        let bytes = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil) else { return nil }
        let options = type == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary : nil
        CGImageDestinationAddImage(target, image, options)
        guard CGImageDestinationFinalize(target) else { return nil }
        return bytes as Data
    }
}

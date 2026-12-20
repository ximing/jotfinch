import AppKit
import UniformTypeIdentifiers

/// Read the stored bytes at the time of the user action. The on-screen
/// thumbnail and the original attachment can have very different sizes.
struct ImageFile {
    let data: Data
    let type: UTType
    let filename: String

    @MainActor
    init(id: String, url: URL) throws {
        let bytes = try Data(contentsOf:url)
        let suffix = try ImageImport.fileExtension(for:bytes)
        guard let type = UTType(filenameExtension:suffix) else { throw ImageImport.ImportError.notImage }
        self.data = bytes
        self.type = type
        filename = "Jotfinch-\(id.prefix(8)).\(suffix)"
    }

    @MainActor
    func copy(to board: NSPasteboard) throws {
        let item = NSPasteboardItem()
        item.setData(data,forType:.init(type.identifier))
        // Some image consumers only accept the TIFF pasteboard representation.
        if let raster = NSImage(data:data)?.tiffRepresentation { item.setData(raster,forType:.tiff) }
        board.clearContents()
        guard board.writeObjects([item]) else { throw ImageImport.ImportError.unavailable }
    }

    @MainActor
    func saveAs() throws {
        let dialog = NSSavePanel()
        dialog.nameFieldStringValue = filename
        dialog.allowedContentTypes = [type]
        dialog.canCreateDirectories = true
        if dialog.runModal() == .OK, let location = dialog.url {
            try data.write(to:location,options:.atomic)
        }
    }
}

/// Finder receives a promised file, never a reference to our private cache.
final class ImagePromise: NSObject, NSFilePromiseProviderDelegate, NSDraggingSource {
    private let file: ImageFile
    init(file: ImageFile) { self.file = file }

    @MainActor
    func provider() -> NSFilePromiseProvider {
        let provider = NSFilePromiseProvider(fileType:file.type.identifier,delegate:self)
        provider.userInfo = self
        return provider
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        file.filename
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        do { try file.data.write(to:url,options:.withoutOverwriting); completionHandler(nil) }
        catch { completionHandler(error) }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }
}

final class ImagePreview: NSPanel {
    init(file: ImageFile) throws {
        guard let image = NSImage(data:file.data) else { throw ImageImport.ImportError.notImage }
        let screen = NSScreen.main?.visibleFrame.size ?? NSSize(width:1040,height:800)
        let size = NSSize(width:min(980,screen.width*0.84),height:min(720,screen.height*0.82))
        super.init(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable,.resizable],
                   backing:.buffered,defer:false)
        title = file.filename
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        minSize = NSSize(width:240,height:180)
        let scroll = NSScrollView(frame:NSRect(origin:.zero,size:size))
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.allowsMagnification = true
        scroll.minMagnification = 1
        scroll.maxMagnification = 8
        let picture = NSImageView(frame:scroll.contentView.bounds)
        picture.autoresizingMask = [.width,.height]
        picture.image = image
        picture.imageScaling = .scaleProportionallyUpOrDown
        scroll.documentView = picture
        contentView = scroll
        center()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 || event.keyCode == 49 { close() }
        else { super.keyDown(with:event) }
    }
}

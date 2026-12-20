import Foundation
import ImageIO
import Vision

/// The actor serializes even an uncancellable Vision request from the previous
/// account. SQLite and all account decisions remain on the main actor.
actor ImageTextRecognizer {
    static let shared = ImageTextRecognizer()

    func recognize(_ url: URL) -> String {
        guard !Task.isCancelled else { return "" }
        return autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1600
                  ] as CFDictionary) else { return "" }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.preferBackgroundProcessing = true
            let supported = (try? request.supportedRecognitionLanguages()) ?? []
            let languages = ["zh-Hans", "en-US", "zh-Hant"].filter { supported.contains($0) }
            if !languages.isEmpty { request.recognitionLanguages = languages }
            guard !Task.isCancelled else { return "" }
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
                return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            } catch { return "" }
        }
    }
}

@MainActor
final class ImageTextIndex {
    private weak var store: Store?
    private var job: Task<Void, Never>?
    private var changed: (() -> Void)?
    private var generation = UUID()

    func start(store: Store, changed: @escaping () -> Void) {
        stop()
        self.store = store
        self.changed = changed
        store.imagesChanged = { [weak self] in self?.resume() }
        resume()
    }

    func stop() {
        generation = UUID()
        job?.cancel()
        job = nil
        store?.imagesChanged = nil
        store = nil
        changed = nil
    }

    private func resume() {
        guard job == nil, let store else { return }
        let session = generation
        job = Task(priority: .background) { [weak self, weak store] in
            defer { if self?.generation == session { self?.job = nil } }
            while !Task.isCancelled, let store, self?.generation == session {
                do {
                    guard let id = try store.nextUnindexedImage() else { return }
                    try await Task.sleep(nanoseconds: 450_000_000)
                    let text = await ImageTextRecognizer.shared.recognize(try store.imageURL(id))
                    guard !Task.isCancelled, self?.generation == session else { return }
                    // A failed recognition is not retried on every launch.
                    // Receiving the file again invalidates its index.
                    try store.indexImage(id, text: text)
                    if !text.isEmpty { self?.changed?() }
                } catch { return } // Recognition never blocks editing or syncing.
            }
        }
    }
}

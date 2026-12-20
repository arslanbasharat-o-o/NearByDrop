import Cocoa
import Combine
import PDFKit
import ImageIO
import UniformTypeIdentifiers

enum TransferRecipe: String, CaseIterable, Identifiable {
    case photoPDF = "Photos to PDF"
    case smallJPEG = "Smaller image copies"
    case privateJPEG = "Photo copies without location metadata"
    var id: String { rawValue }
    var detail: String {
        switch self {
        case .photoPDF: return "One photo per page, in your selected order. Review the PDF before sharing."
        case .smallJPEG: return "JPEG copies up to 2,048 pixels on the longest side. Originals stay untouched."
        case .privateJPEG: return "Re-encoded JPEG copies up to 4,096 pixels, without source EXIF or GPS fields. This does not remove information visible in the photo."
        }
    }
}

final class RecipeCancellation {
    private let lock = NSLock()
    private var value = false
    func cancel() { lock.lock(); value = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

enum RecipeProcessor {
    static func prepare(_ inputs: [URL], recipe: TransferRecipe, directory: URL,
                        cancelled: () -> Bool = { false }) throws -> [URL] {
        guard !inputs.isEmpty, inputs.count <= 128 else {
            throw NSError(domain: "Recipe", code: 1, userInfo: [NSLocalizedDescriptionKey: "Choose between 1 and 128 photos."])
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: directory) } }
        let pdf = PDFDocument()
        var decodedPixels = 0
        var outputs: [URL] = []
        for (index, url) in inputs.enumerated() {
            if cancelled() { throw CancellationError() }
            guard url.isFileURL, ["jpg", "jpeg", "png", "heic", "heif"].contains(url.pathExtension.lowercased()),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceGetCount(source) == 1 else {
                throw NSError(domain: "Recipe", code: 2, userInfo: [NSLocalizedDescriptionKey: "Use still JPEG, PNG or HEIC photos. Animated and unsupported images are not converted."])
            }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                          kCGImageSourceCreateThumbnailWithTransform: true,
                                          kCGImageSourceThumbnailMaxPixelSize: recipe == .smallJPEG ? 2048 : 4096]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if recipe == .photoPDF {
                decodedPixels += image.width * image.height
                guard decodedPixels <= 64_000_000 else {
                    throw NSError(domain: "Recipe", code: 3, userInfo: [NSLocalizedDescriptionKey: "This PDF would use too much memory. Choose fewer photos or use smaller image copies."])
                }
                guard let page = PDFPage(image: NSImage(cgImage: image, size: .zero)) else { throw CocoaError(.fileWriteUnknown) }
                pdf.insert(page, at: pdf.pageCount)
            } else {
                let output = directory.appendingPathComponent(String(format: "%03d", index + 1) + "-" + url.deletingPathExtension().lastPathComponent + ".jpg")
                guard let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                // Pixels are re-encoded rather than carrying source metadata dictionaries forward.
                CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
                outputs.append(output)
            }
        }
        if cancelled() { throw CancellationError() }
        if recipe == .photoPDF {
            let output = directory.appendingPathComponent("Photos.pdf")
            pdf.documentAttributes = [:]
            guard pdf.write(to: output) else { throw CocoaError(.fileWriteUnknown) }
            outputs = [output]
        }
        completed = true
        return outputs
    }
}

final class TransferRecipeModel: ObservableObject {
    @Published var recipe = TransferRecipe.photoPDF { didSet { if recipe != oldValue { clearOutput(); message = "Recipe changed. Prepare fresh copies before sharing." } } }
    @Published private(set) var inputs: [URL] = []
    @Published private(set) var outputs: [URL] = []
    @Published private(set) var busy = false
    @Published var message = ""
    @Published var choosingFiles = false
    private var cancellation: RecipeCancellation?
    private var outputDirectory: URL?
    private var staged = false

    var hasPendingWork: Bool { busy || choosingFiles || (!outputs.isEmpty && !staged) }

    func choosePhotos() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .heic]
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = false
        choosingFiles = true
        panel.presentForInteraction { [weak self] response in
            guard let self else { return }
            self.choosingFiles = false
            if response == .OK { self.clearOutput(); self.inputs = panel.urls }
        }
    }

    func prepare() {
        guard !busy, !inputs.isEmpty else { return }
        clearOutput()
        busy = true; message = "Preparing reviewed copies…"
        let token = RecipeCancellation(); cancellation = token
        let inputs = inputs, recipe = recipe
        let scopes = inputs.filter { $0.startAccessingSecurityScopedResource() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NearbyDrop-Recipe-" + UUID().uuidString)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try RecipeProcessor.prepare(inputs, recipe: recipe, directory: directory, cancelled: { token.cancelled }) }
            scopes.forEach { $0.stopAccessingSecurityScopedResource() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { try? FileManager.default.removeItem(at: directory); return }
                self.busy = false; self.cancellation = nil
                switch result {
                case .success(let files):
                    self.outputDirectory = directory; self.outputs = files
                    self.message = "\(files.count) prepared files. Preview them before choosing a receiver."
                case .failure(let error):
                    self.message = error is CancellationError ? "Preparation cancelled. Your originals are unchanged." : error.localizedDescription
                }
            }
        }
    }

    func cancel() { cancellation?.cancel() }
    func markStaged() { staged = true }
    func clearOutput() {
        if !staged, let directory = outputDirectory { try? FileManager.default.removeItem(at: directory) }
        outputDirectory = nil; outputs = []; staged = false
    }
    deinit { cancellation?.cancel(); if !staged, let directory = outputDirectory { try? FileManager.default.removeItem(at: directory) } }
}

import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

@main
@MainActor
enum PhotoResizerMain {
    private static let delegate = AppDelegate()

    static func main() {
        if CommandLineRenderer.runIfRequested() {
            return
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        app.run()
    }
}

enum CommandLineRenderer {
    static func runIfRequested() -> Bool {
        let arguments = CommandLine.arguments
        guard arguments.contains("--render") else {
            return false
        }

        guard
            let inputPath = value(after: "--input", in: arguments),
            let name = value(after: "--name", in: arguments),
            let outputPath = value(after: "--output", in: arguments)
        else {
            FileHandle.standardError.write(Data("Usage: PhotoResizer --render --input image --name name --output folder [--bw]\n".utf8))
            return true
        }

        let inputURL = URL(fileURLWithPath: inputPath)
        let outputURL = URL(fileURLWithPath: outputPath, isDirectory: true)
        let options = RenderOptions(blackAndWhite: arguments.contains("--bw"))
        let renderer = ContactArtworkRenderer()

        do {
            guard let image = NSImage(contentsOf: inputURL) else {
                throw ArtworkError.couldNotReadFile
            }

            if arguments.contains("--debug-detect"), let cgImage = image.cgImageForRendering {
                let subject = SubjectDetector.detect(in: cgImage)
                FileHandle.standardError.write(Data("image=\(cgImage.width)x\(cgImage.height) face=\(String(describing: subject?.faceRect)) person=\(String(describing: subject?.personRect)) salient=\(String(describing: subject?.salientRect))\n".utf8))
            }

            try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)
            let safeName = FileName.safeName(from: name)
            let poster = try renderer.renderPoster(from: image, options: options)
            let avatar = try renderer.renderAvatar(from: image, options: options)
            try ImageWriter.writePNG(poster, to: outputURL.appendingPathComponent("\(safeName)-poster-1320x2868.png"))
            try ImageWriter.writePNG(avatar, to: outputURL.appendingPathComponent("\(safeName)-avatar-1320x1320.png"))
        } catch {
            FileHandle.standardError.write(Data("Could not render images: \(error.localizedDescription)\n".utf8))
        }

        return true
    }

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else {
            return nil
        }

        return arguments[index + 1]
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = MainViewController()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Contact Drop-ins"
        window.center()
        window.contentViewController = controller
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

final class MainViewController: NSViewController {
    private let renderer = ContactArtworkRenderer()
    private var selectedImage: NSImage? {
        didSet { refreshPreviews() }
    }
    private var selectedImageURL: URL?
    private var outputDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first

    private let dropView = DropImageView()
    private let nameField = NSTextField()
    private let outputLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "Drop an image to begin.")
    private let blackAndWhiteButton = NSButton(checkboxWithTitle: "Black and white", target: nil, action: nil)
    private let posterXSlider = NSSlider(value: 0, minValue: -1, maxValue: 1, target: nil, action: nil)
    private let posterYSlider = NSSlider(value: 0, minValue: -1, maxValue: 1, target: nil, action: nil)
    private let avatarXSlider = NSSlider(value: 0, minValue: -2, maxValue: 2, target: nil, action: nil)
    private let avatarYSlider = NSSlider(value: 0, minValue: -2, maxValue: 2, target: nil, action: nil)
    private let posterPreview = AdjustablePreviewView()
    private let avatarPreview = AdjustablePreviewView()
    private var posterZoom = 1.0
    private var avatarZoom = 1.0

    override func loadView() {
        view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        dropView.onImageSelected = { [weak self] image, url in
            self?.selectedImage = image
            self?.selectedImageURL = url
            self?.dropView.image = image
            self?.dropView.fileName = url?.lastPathComponent
            self?.statusLabel.stringValue = "Image loaded."
        }
    }

    private func buildInterface() {
        let title = label("Contact Drop-ins", size: 28, weight: .semibold)
        let subtitle = label("Create iPhone-ready avatar and poster images.", color: .secondaryLabelColor)

        dropView.translatesAutoresizingMaskIntoConstraints = false

        let nameTitle = label("Name", weight: .semibold)
        nameField.placeholderString = "Contact name"
        nameField.target = self
        nameField.action = #selector(nameChanged)
        nameField.translatesAutoresizingMaskIntoConstraints = false

        let outputTitle = label("Output", weight: .semibold)
        outputLabel.lineBreakMode = .byTruncatingMiddle
        outputLabel.textColor = .secondaryLabelColor
        updateOutputLabel()

        let chooseOutput = NSButton(title: "Choose", target: self, action: #selector(chooseOutputFolder))
        chooseOutput.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        chooseOutput.imagePosition = .imageLeading

        blackAndWhiteButton.target = self
        blackAndWhiteButton.action = #selector(nameChanged)

        [posterXSlider, posterYSlider, avatarXSlider, avatarYSlider].forEach { slider in
            slider.target = self
            slider.action = #selector(adjustmentChanged)
            slider.isContinuous = true
            slider.translatesAutoresizingMaskIntoConstraints = false
        }

        let fineTuneTitle = label("Fine tune", weight: .semibold)
        let fineTuneHint = label("Drag previews to move. Scroll over previews to zoom.", size: 12, color: .secondaryLabelColor)
        let posterAdjustments = adjustmentGroup(title: "Poster", xSlider: posterXSlider, ySlider: posterYSlider)
        let avatarAdjustments = adjustmentGroup(title: "Avatar", xSlider: avatarXSlider, ySlider: avatarYSlider)
        let resetAdjustments = NSButton(title: "Reset Position", target: self, action: #selector(resetAdjustments))
        resetAdjustments.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
        resetAdjustments.imagePosition = .imageLeading

        let createButton = NSButton(title: "Create Images", target: self, action: #selector(makeArtwork))
        createButton.bezelStyle = .rounded
        createButton.controlSize = .large
        createButton.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        createButton.imagePosition = .imageLeading

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 3

        let outputRow = hStack([outputLabel, chooseOutput], spacing: 10)
        let left = vStack([
            title,
            subtitle,
            dropView,
            nameTitle,
            nameField,
            outputTitle,
            outputRow,
            blackAndWhiteButton,
            fineTuneTitle,
            fineTuneHint,
            posterAdjustments,
            avatarAdjustments,
            resetAdjustments,
            createButton,
            statusLabel
        ], spacing: 12)
        left.setCustomSpacing(22, after: subtitle)
        left.setCustomSpacing(22, after: dropView)
        left.setCustomSpacing(22, after: outputRow)

        let previewTitle = label("Preview", size: 24, weight: .semibold)
        let posterHeader = previewHeader(title: "Poster", detail: "1320 x 2868", symbol: "rectangle")
        let avatarHeader = previewHeader(title: "Avatar", detail: "1320 x 1320", symbol: "square")

        posterPreview.onDrag = { [weak self] delta in
            self?.adjustPoster(by: delta)
        }
        posterPreview.onScroll = { [weak self] delta in
            self?.adjustPosterZoom(by: delta)
        }
        posterPreview.imageScaling = .scaleProportionallyUpOrDown
        posterPreview.wantsLayer = true
        posterPreview.layer?.cornerRadius = 8
        posterPreview.layer?.borderColor = NSColor.separatorColor.cgColor
        posterPreview.layer?.borderWidth = 1

        avatarPreview.onDrag = { [weak self] delta in
            self?.adjustAvatar(by: delta)
        }
        avatarPreview.onScroll = { [weak self] delta in
            self?.adjustAvatarZoom(by: delta)
        }
        avatarPreview.imageScaling = .scaleProportionallyUpOrDown
        avatarPreview.wantsLayer = true
        avatarPreview.layer?.cornerRadius = 130
        avatarPreview.layer?.masksToBounds = true
        avatarPreview.layer?.borderColor = NSColor.separatorColor.cgColor
        avatarPreview.layer?.borderWidth = 1

        let posterColumn = vStack([posterHeader, posterPreview], spacing: 12)
        let avatarColumn = vStack([avatarHeader, avatarPreview], spacing: 12)
        let previewRow = hStack([posterColumn, avatarColumn], spacing: 24)
        previewRow.alignment = .top
        let right = vStack([previewTitle, previewRow], spacing: 18)

        let root = hStack([left, right], spacing: 28)
        root.alignment = .top
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            root.topAnchor.constraint(equalTo: view.topAnchor, constant: 28),
            root.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -28),

            left.widthAnchor.constraint(equalToConstant: 360),
            dropView.heightAnchor.constraint(equalToConstant: 220),
            nameField.heightAnchor.constraint(equalToConstant: 30),
            outputLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),

            posterPreview.widthAnchor.constraint(equalToConstant: 220),
            posterPreview.heightAnchor.constraint(equalTo: posterPreview.widthAnchor, multiplier: 2868 / 1320),
            avatarPreview.widthAnchor.constraint(equalToConstant: 260),
            avatarPreview.heightAnchor.constraint(equalTo: avatarPreview.widthAnchor)
        ])
    }

    @objc private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        if panel.runModal() == .OK, let url = panel.url {
            loadImage(from: url)
        }
    }

    @objc private func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"

        if panel.runModal() == .OK {
            outputDirectory = panel.url
            updateOutputLabel()
            statusLabel.stringValue = "Output folder set."
        }
    }

    @objc private func nameChanged() {
        refreshPreviews()
    }

    @objc private func adjustmentChanged() {
        refreshPreviews()
    }

    @objc private func resetAdjustments() {
        [posterXSlider, posterYSlider, avatarXSlider, avatarYSlider].forEach { $0.doubleValue = 0 }
        posterZoom = 1.0
        avatarZoom = 1.0
        refreshPreviews()
    }

    @objc private func makeArtwork() {
        guard let selectedImage else {
            statusLabel.stringValue = "Choose an image first."
            return
        }

        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            statusLabel.stringValue = "Add a contact name first."
            return
        }

        guard let directory = outputDirectory else {
            chooseOutputFolder()
            return
        }

        do {
            let output = directory.appendingPathComponent("Contact Artwork", isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

            let safeName = FileName.safeName(from: name)
            let options = renderOptions
            let poster = try renderer.renderPoster(from: selectedImage, options: options)
            let avatar = try renderer.renderAvatar(from: selectedImage, options: options)

            try ImageWriter.writePNG(poster, to: output.appendingPathComponent("\(safeName)-poster-1320x2868.png"))
            try ImageWriter.writePNG(avatar, to: output.appendingPathComponent("\(safeName)-avatar-1320x1320.png"))

            posterPreview.image = poster
            avatarPreview.image = avatar
            statusLabel.stringValue = "Created poster and avatar in \(output.path(percentEncoded: false))."
        } catch {
            statusLabel.stringValue = "Could not create images: \(error.localizedDescription)"
        }
    }

    private func loadImage(from url: URL) {
        guard let image = NSImage(contentsOf: url) else {
            statusLabel.stringValue = "That file could not be opened as an image."
            return
        }

        selectedImageURL = url
        selectedImage = image
        dropView.image = image
        dropView.fileName = url.lastPathComponent
        statusLabel.stringValue = "Image loaded."
    }

    private func refreshPreviews() {
        guard let selectedImage else {
            posterPreview.image = nil
            avatarPreview.image = nil
            return
        }

        let options = renderOptions
        posterPreview.image = try? renderer.renderPoster(from: selectedImage, options: options)
        avatarPreview.image = try? renderer.renderAvatar(from: selectedImage, options: options)
    }

    private func updateOutputLabel() {
        outputLabel.stringValue = outputDirectory?.path(percentEncoded: false) ?? "Choose a folder"
    }

    private var renderOptions: RenderOptions {
        RenderOptions(
            blackAndWhite: blackAndWhiteButton.state == .on,
            posterOffset: CGPoint(x: posterXSlider.doubleValue, y: posterYSlider.doubleValue),
            avatarOffset: CGPoint(x: avatarXSlider.doubleValue, y: avatarYSlider.doubleValue),
            posterZoom: posterZoom,
            avatarZoom: avatarZoom
        )
    }

    private func adjustPoster(by delta: CGPoint) {
        posterXSlider.doubleValue = clampSlider(posterXSlider.doubleValue + delta.x * 2.2)
        posterYSlider.doubleValue = clampSlider(posterYSlider.doubleValue + delta.y * 2.2)
        refreshPreviews()
    }

    private func adjustAvatar(by delta: CGPoint) {
        avatarXSlider.doubleValue = clampAvatarSlider(avatarXSlider.doubleValue + delta.x * 3.4)
        avatarYSlider.doubleValue = clampAvatarSlider(avatarYSlider.doubleValue + delta.y * 3.4)
        refreshPreviews()
    }

    private func adjustPosterZoom(by delta: Double) {
        posterZoom = clampZoom(posterZoom + delta)
        refreshPreviews()
    }

    private func adjustAvatarZoom(by delta: Double) {
        avatarZoom = clampZoom(avatarZoom + delta)
        refreshPreviews()
    }

    private func clampSlider(_ value: Double) -> Double {
        min(max(value, -1), 1)
    }

    private func clampAvatarSlider(_ value: Double) -> Double {
        min(max(value, -2), 2)
    }

    private func clampZoom(_ value: Double) -> Double {
        min(max(value, 1), 2.4)
    }

    private func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.maximumNumberOfLines = 0
        return label
    }

    private func previewHeader(title: String, detail: String, symbol: String) -> NSStackView {
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 14, weight: .medium)
        let titleLabel = label(title, weight: .semibold)
        let detailLabel = label(detail, color: .secondaryLabelColor)
        let spacer = NSView()
        let stack = hStack([icon, titleLabel, spacer, detailLabel], spacing: 8)
        stack.alignment = .centerY
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return stack
    }

    private func adjustmentGroup(title: String, xSlider: NSSlider, ySlider: NSSlider) -> NSStackView {
        let titleLabel = label(title, color: .secondaryLabelColor)
        let horizontal = sliderRow(title: "Horizontal", slider: xSlider)
        let vertical = sliderRow(title: "Vertical", slider: ySlider)
        let stack = vStack([titleLabel, horizontal, vertical], spacing: 6)
        stack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return stack
    }

    private func sliderRow(title: String, slider: NSSlider) -> NSStackView {
        let titleLabel = label(title, color: .secondaryLabelColor)
        titleLabel.widthAnchor.constraint(equalToConstant: 72).isActive = true
        slider.widthAnchor.constraint(equalToConstant: 230).isActive = true
        return hStack([titleLabel, slider], spacing: 8)
    }

    private func vStack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        views.forEach { $0.translatesAutoresizingMaskIntoConstraints = false }
        return stack
    }

    private func hStack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        views.forEach { $0.translatesAutoresizingMaskIntoConstraints = false }
        return stack
    }
}

final class DropImageView: NSView {
    var onImageSelected: ((NSImage, URL?) -> Void)?
    var image: NSImage? {
        didSet { needsDisplay = true }
    }
    var fileName: String? {
        didSet { needsDisplay = true }
    }
    private var isTargeted = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .tiff, .png])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL, .tiff, .png])
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        (isTargeted ? NSColor.controlAccentColor.withAlphaComponent(0.16) : NSColor.controlBackgroundColor).setFill()
        path.fill()

        let dashPath = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        dashPath.lineWidth = 2
        dashPath.setLineDash([8, 8], count: 2, phase: 0)
        (isTargeted ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        dashPath.stroke()

        if let image {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 12, dy: 12), xRadius: 8, yRadius: 8).addClip()
            image.drawAspectFill(in: bounds.insetBy(dx: 12, dy: 12))
            NSGraphicsContext.restoreGraphicsState()
            if let fileName {
                drawBadge(fileName)
            }
            return
        }

        let icon = NSImage(systemSymbolName: "photo.badge.plus", accessibilityDescription: nil)
        icon?.withSymbolConfiguration(.init(pointSize: 42, weight: .regular))?
            .draw(in: NSRect(x: bounds.midX - 24, y: bounds.midY + 10, width: 48, height: 48))

        let title = "Drop an image here"
        let subtitle = "or click to browse"
        drawCentered(title, y: bounds.midY - 18, font: .systemFont(ofSize: 16, weight: .semibold), color: .labelColor)
        drawCentered(subtitle, y: bounds.midY - 44, font: .systemFont(ofSize: 13), color: .secondaryLabelColor)
    }

    override func mouseUp(with event: NSEvent) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        if panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url) {
            onImageSelected?(image, url)
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isTargeted = true
        needsDisplay = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isTargeted = false
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isTargeted = false
        needsDisplay = true

        let pasteboard = sender.draggingPasteboard
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
           let url = urls.first,
           let image = NSImage(contentsOf: url) {
            onImageSelected?(image, url)
            return true
        }

        if let image = NSImage(pasteboard: pasteboard) {
            onImageSelected?(image, nil)
            return true
        }

        return false
    }

    private func drawBadge(_ text: String) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.labelColor
        ]
        let size = text.size(withAttributes: attributes)
        let badgeRect = NSRect(x: 22, y: 22, width: min(size.width + 22, bounds.width - 44), height: 28)
        NSColor.windowBackgroundColor.withAlphaComponent(0.84).setFill()
        NSBezierPath(roundedRect: badgeRect, xRadius: 6, yRadius: 6).fill()
        (text as NSString).draw(in: badgeRect.insetBy(dx: 11, dy: 6), withAttributes: attributes)
    }

    private func drawCentered(_ text: String, y: CGFloat, font: NSFont, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = text.size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: bounds.midX - size.width / 2, y: y), withAttributes: attributes)
    }
}

final class AdjustablePreviewView: NSImageView {
    var onDrag: ((CGPoint) -> Void)?
    var onScroll: ((Double) -> Void)?

    private var lastDragPoint: NSPoint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        toolTip = "Drag to move. Scroll to zoom."
    }

    override func mouseDown(with event: NSEvent) {
        lastDragPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let lastDragPoint else {
            self.lastDragPoint = point
            return
        }

        let width = max(bounds.width, 1)
        let height = max(bounds.height, 1)
        let delta = CGPoint(
            x: (point.x - lastDragPoint.x) / width,
            y: (point.y - lastDragPoint.y) / height
        )
        self.lastDragPoint = point
        onDrag?(delta)
    }

    override func mouseUp(with event: NSEvent) {
        lastDragPoint = nil
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = Double(event.scrollingDeltaY) / 420.0
        onScroll?(delta)
    }
}

final class ContactArtworkRenderer {
    private let posterSize = CGSize(width: 1320, height: 2868)
    private let avatarSize = CGSize(width: 1320, height: 1320)
    private let context = CIContext(options: [.useSoftwareRenderer: false])

    func renderPoster(from image: NSImage, options: RenderOptions = .default) throws -> NSImage {
        let source = image.cgImageForRendering
        let subject = source.flatMap { SubjectDetector.detect(in: $0) }

        return try render(size: posterSize) { cgContext, rect in
            cgContext.setFillColor(NSColor.black.cgColor)
            cgContext.fill(rect)

            if let blurred = blurredFillImage(from: image, targetSize: posterSize) {
                cgContext.draw(processed(blurred, options: options) ?? blurred, in: rect)
            } else if let source {
                drawPosterBackgroundFill(source, in: rect, context: cgContext, options: options)
            }

            if let source {
                drawAspectFill(source, in: rect, context: cgContext, subject: subject, style: .poster, options: options)
            }
        }
    }

    func renderAvatar(from image: NSImage, options: RenderOptions = .default) throws -> NSImage {
        let source = image.cgImageForRendering
        let subject = source.flatMap { SubjectDetector.detect(in: $0) }

        return try render(size: avatarSize) { cgContext, rect in
            cgContext.setFillColor(NSColor.black.cgColor)
            cgContext.fill(rect)

            if let source {
                drawAspectFill(source, in: rect, context: cgContext, subject: subject, style: .avatar, options: options)
            }
        }
    }

    private func render(size: CGSize, drawing: (CGContext, CGRect) throws -> Void) throws -> NSImage {
        guard let bitmap = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ArtworkError.couldNotCreateCanvas
        }

        let rect = CGRect(origin: .zero, size: size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        try drawing(bitmap, rect)
        NSGraphicsContext.restoreGraphicsState()

        guard let cgImage = bitmap.makeImage() else {
            throw ArtworkError.couldNotCreateImage
        }

        return NSImage(cgImage: cgImage, size: size)
    }

    private func blurredFillImage(from image: NSImage, targetSize: CGSize) -> CGImage? {
        guard let source = image.cgImageForRendering else { return nil }

        let input = CIImage(cgImage: source)
        let sourceSize = input.extent.size
        let scale = max(targetSize.width / sourceSize.width, targetSize.height / sourceSize.height)
        let scaled = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let blurred = scaled
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 42])
            .cropped(to: CGRect(origin: .zero, size: targetSize))

        return context.createCGImage(blurred, from: blurred.extent)
    }

    private func drawAspectFill(_ image: CGImage, in rect: CGRect, context: CGContext, subject: DetectedSubject?, style: CropStyle, options: RenderOptions) {
        let cropRect = cropRect(for: image, targetAspect: rect.width / rect.height, subject: subject, style: style, options: options)
        let cropped = image.cropping(to: cropRect) ?? image
        let drawRect = posterSafeDrawRect(
            for: rect,
            cropRect: cropRect,
            imageSize: CGSize(width: image.width, height: image.height),
            subject: subject,
            style: style
        )
        context.draw(processed(cropped, options: options) ?? cropped, in: drawRect)
    }

    private func drawPosterBackgroundFill(_ image: CGImage, in rect: CGRect, context: CGContext, options: RenderOptions) {
        let imageSize = CGSize(width: image.width, height: image.height)
        let cropSize = maximumAspectCropSize(in: imageSize, targetAspect: rect.width / rect.height)
        let cropOrigin = CGPoint(
            x: clamp((imageSize.width - cropSize.width) / 2, lower: 0, upper: imageSize.width - cropSize.width),
            y: clamp((imageSize.height - cropSize.height) / 2, lower: 0, upper: imageSize.height - cropSize.height)
        )
        let cropRect = CGRect(origin: cropOrigin, size: cropSize).integral
        let cropped = image.cropping(to: cropRect) ?? image
        let background = blurredImage(cropped, radius: 64) ?? cropped
        context.draw(processed(background, options: options) ?? background, in: rect)
    }

    private func blurredImage(_ image: CGImage, radius: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let output = input
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: input.extent)

        return context.createCGImage(output, from: output.extent)
    }

    private func posterSafeDrawRect(for rect: CGRect, cropRect: CGRect, imageSize: CGSize, subject: DetectedSubject?, style: CropStyle) -> CGRect {
        guard style == .poster else {
            return rect
        }

        let desiredTopSpace: CGFloat = 800
        guard let subjectTop = subject?.topY else {
            let portraitSource = imageSize.width / imageSize.height < 1.05
            return portraitSource ? rect.offsetBy(dx: 0, dy: -360) : rect
        }

        guard cropRect.height > 0 else {
            return rect
        }

        let currentTopSpace = (cropRect.maxY - subjectTop) / cropRect.height * rect.height
        guard currentTopSpace < desiredTopSpace else {
            return rect
        }

        let shift = min(desiredTopSpace - currentTopSpace, 420)
        return rect.offsetBy(dx: 0, dy: -shift)
    }

    private func processed(_ image: CGImage, options: RenderOptions) -> CGImage? {
        guard options.blackAndWhite else { return image }

        let input = CIImage(cgImage: image)
        let output = input
            .applyingFilter("CIPhotoEffectMono")
            .applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1.08,
                kCIInputBrightnessKey: 0.02
            ])

        return context.createCGImage(output, from: output.extent)
    }

    private func cropRect(for image: CGImage, targetAspect: CGFloat, subject: DetectedSubject?, style: CropStyle, options: RenderOptions) -> CGRect {
        let imageSize = CGSize(width: image.width, height: image.height)
        let maximumCropSize = maximumAspectCropSize(in: imageSize, targetAspect: targetAspect)
        let subjectRect = subject?.bestRect
        let faceRect = subject?.faceRect

        let cropSize: CGSize
        let focus: CGPoint
        let verticalFocusRatio: CGFloat

        switch style {
        case .avatar:
            cropSize = zoomedCropSize(avatarCropSize(maximum: maximumCropSize, subjectRect: subjectRect, faceRect: faceRect), maximum: maximumCropSize, zoom: options.avatarZoom)
            focus = subject?.avatarFocusPoint ?? avatarFallbackFocusPoint(in: imageSize)
            verticalFocusRatio = faceRect == nil ? 0.42 : 0.54
        case .poster:
            cropSize = zoomedCropSize(posterCropSize(maximum: maximumCropSize, subjectRect: subjectRect, faceRect: faceRect), maximum: maximumCropSize, zoom: options.posterZoom)
            focus = subject?.posterFocusPoint ?? posterFallbackFocusPoint(in: imageSize)
            verticalFocusRatio = faceRect == nil ? 0.60 : 0.54
        }

        let adjustment = style == .poster ? options.posterOffset : options.avatarOffset
        let automaticOrigin = CGPoint(
            x: focus.x - cropSize.width / 2,
            y: focus.y - cropSize.height * verticalFocusRatio
        )
        let adjustmentStrength: CGFloat = style == .avatar ? 0.55 : 0.28
        let cropOrigin = CGPoint(
            x: clamp(automaticOrigin.x - adjustment.x * cropSize.width * adjustmentStrength, lower: 0, upper: imageSize.width - cropSize.width),
            y: clamp(automaticOrigin.y - adjustment.y * cropSize.height * adjustmentStrength, lower: 0, upper: imageSize.height - cropSize.height)
        )

        return CGRect(origin: cropOrigin, size: cropSize).integral
    }

    private func maximumAspectCropSize(in imageSize: CGSize, targetAspect: CGFloat) -> CGSize {
        let imageAspect = imageSize.width / imageSize.height
        if imageAspect > targetAspect {
            return CGSize(width: imageSize.height * targetAspect, height: imageSize.height)
        } else {
            return CGSize(width: imageSize.width, height: imageSize.width / targetAspect)
        }
    }

    private func avatarCropSize(maximum: CGSize, subjectRect: CGRect?, faceRect: CGRect?) -> CGSize {
        let desiredWidthFromFace = faceRect.map { $0.width / 0.34 } ?? 0
        let desiredHeightFromFace = faceRect.map { $0.height / 0.42 } ?? 0
        let desiredWidthFromBody = subjectRect.map { $0.width / 0.58 } ?? 0
        let fallback = min(maximum.width, maximum.height) * 0.68
        let desired = max(desiredWidthFromFace, desiredHeightFromFace, desiredWidthFromBody, fallback)
        let side = clamp(desired, lower: min(maximum.width, maximum.height) * 0.34, upper: min(maximum.width, maximum.height))
        return CGSize(width: side, height: side)
    }

    private func posterCropSize(maximum: CGSize, subjectRect: CGRect?, faceRect: CGRect?) -> CGSize {
        maximum
    }

    private func zoomedCropSize(_ cropSize: CGSize, maximum: CGSize, zoom: Double) -> CGSize {
        let safeZoom = CGFloat(max(zoom, 1))
        return CGSize(
            width: clamp(cropSize.width / safeZoom, lower: maximum.width * 0.35, upper: maximum.width),
            height: clamp(cropSize.height / safeZoom, lower: maximum.height * 0.35, upper: maximum.height)
        )
    }

    private func posterFallbackFocusPoint(in imageSize: CGSize) -> CGPoint {
        let imageAspect = imageSize.width / imageSize.height
        let xRatio: CGFloat = imageAspect > 1.05 ? 0.36 : 0.50
        return CGPoint(x: imageSize.width * xRatio, y: imageSize.height * 0.40)
    }

    private func avatarFallbackFocusPoint(in imageSize: CGSize) -> CGPoint {
        CGPoint(x: imageSize.width * 0.50, y: imageSize.height * 0.32)
    }

    private func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        min(max(value, lower), upper)
    }
}

enum CropStyle {
    case avatar
    case poster
}

struct RenderOptions {
    static let `default` = RenderOptions()

    let blackAndWhite: Bool
    let posterOffset: CGPoint
    let avatarOffset: CGPoint
    let posterZoom: Double
    let avatarZoom: Double

    init(blackAndWhite: Bool = false, posterOffset: CGPoint = .zero, avatarOffset: CGPoint = .zero, posterZoom: Double = 1, avatarZoom: Double = 1) {
        self.blackAndWhite = blackAndWhite
        self.posterOffset = posterOffset
        self.avatarOffset = avatarOffset
        self.posterZoom = posterZoom
        self.avatarZoom = avatarZoom
    }
}

struct DetectedSubject {
    let faceRect: CGRect?
    let personRect: CGRect?
    let salientRect: CGRect?

    var bestRect: CGRect? {
        faceRect ?? personRect ?? salientRect
    }

    var topY: CGFloat? {
        if let faceRect {
            return faceRect.minY
        }

        if let personRect {
            return personRect.minY
        }

        return salientRect?.minY
    }

    var avatarFocusPoint: CGPoint {
        if let faceRect {
            return CGPoint(x: faceRect.midX, y: faceRect.midY)
        }

        if let personRect {
            return CGPoint(x: personRect.midX, y: personRect.minY + personRect.height * 0.35)
        }

        if let salientRect {
            return CGPoint(x: salientRect.midX, y: salientRect.midY)
        }

        return .zero
    }

    var posterFocusPoint: CGPoint {
        let x: CGFloat
        if let faceRect {
            x = faceRect.midX
        } else if let personRect {
            x = personRect.midX
        } else if let salientRect {
            x = salientRect.midX
        } else {
            x = 0
        }

        let y: CGFloat
        if let faceRect {
            y = faceRect.midY
        } else if let personRect {
            y = personRect.minY + personRect.height * 0.35
        } else if let salientRect {
            y = salientRect.midY
        } else {
            y = 0
        }

        return CGPoint(x: x, y: y)
    }
}

enum SubjectDetector {
    static func detect(in image: CGImage) -> DetectedSubject? {
        let faceRequest = VNDetectFaceRectanglesRequest()
        let personRequest = VNDetectHumanRectanglesRequest()
        let saliencyRequest = VNGenerateObjectnessBasedSaliencyImageRequest()
        personRequest.upperBodyOnly = false
        let handler = VNImageRequestHandler(cgImage: image)

        do {
            try handler.perform([faceRequest, personRequest, saliencyRequest])
        } catch {
            return nil
        }

        let imageSize = CGSize(width: image.width, height: image.height)
        let largestFace = faceRequest.results?.max(by: { $0.boundingBox.area < $1.boundingBox.area })
        let largestPerson = personRequest.results?.max(by: { $0.boundingBox.area < $1.boundingBox.area })
        let largestSalientObject = saliencyRequest.results?.first?.salientObjects?.max(by: { $0.boundingBox.area < $1.boundingBox.area })
        let faceRect = largestFace.map { pixelRect(from: $0.boundingBox, imageSize: imageSize) } ?? ciFaceRect(in: image)
        let personRect = largestPerson.map { pixelRect(from: $0.boundingBox, imageSize: imageSize) }
        let salientRect = largestSalientObject.map { pixelRect(from: $0.boundingBox, imageSize: imageSize) }

        if faceRect == nil, personRect == nil, salientRect == nil {
            return nil
        }

        return DetectedSubject(faceRect: faceRect, personRect: personRect, salientRect: salientRect)
    }

    private static func ciFaceRect(in image: CGImage) -> CGRect? {
        let ciImage = CIImage(cgImage: image)
        let detector = CIDetector(
            ofType: CIDetectorTypeFace,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        )
        let faces = detector?.features(in: ciImage).compactMap { $0 as? CIFaceFeature } ?? []
        guard let largestFace = faces.max(by: { $0.bounds.area < $1.bounds.area }) else {
            return nil
        }

        return CGRect(
            x: largestFace.bounds.minX,
            y: CGFloat(image.height) - largestFace.bounds.maxY,
            width: largestFace.bounds.width,
            height: largestFace.bounds.height
        )
    }

    private static func pixelRect(from normalizedRect: CGRect, imageSize: CGSize) -> CGRect {
        CGRect(
            x: normalizedRect.minX * imageSize.width,
            y: (1 - normalizedRect.maxY) * imageSize.height,
            width: normalizedRect.width * imageSize.width,
            height: normalizedRect.height * imageSize.height
        )
    }
}

extension CGRect {
    var area: CGFloat {
        width * height
    }
}

enum ImageWriter {
    static func writePNG(_ image: NSImage, to url: URL) throws {
        guard
            let cgImage = image.cgImageForRendering,
            let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            throw ArtworkError.couldNotCreateImage
        }

        CGImageDestinationAddImage(destination, cgImage, nil)

        if !CGImageDestinationFinalize(destination) {
            throw ArtworkError.couldNotWriteFile
        }
    }
}

enum FileName {
    static func safeName(from name: String) -> String {
        let disallowed = CharacterSet(charactersIn: "/\\?%*|\"<>:")
            .union(.newlines)
            .union(.controlCharacters)

        let cleaned = name
            .components(separatedBy: disallowed)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return cleaned.isEmpty ? "contact" : cleaned
    }
}

enum ArtworkError: LocalizedError {
    case couldNotReadFile
    case couldNotCreateCanvas
    case couldNotCreateImage
    case couldNotWriteFile

    var errorDescription: String? {
        switch self {
        case .couldNotReadFile:
            "The source image could not be opened."
        case .couldNotCreateCanvas:
            "The image canvas could not be created."
        case .couldNotCreateImage:
            "The final image could not be created."
        case .couldNotWriteFile:
            "The image file could not be saved."
        }
    }
}

extension NSImage {
    var cgImageForRendering: CGImage? {
        var proposedRect = CGRect(origin: .zero, size: size)
        return cgImage(forProposedRect: &proposedRect, context: nil, hints: nil)
    }

    func drawAspectFill(in rect: CGRect) {
        let imageSize = size
        let scale = max(rect.width / imageSize.width, rect.height / imageSize.height)
        let drawSize = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let drawRect = CGRect(
            x: rect.midX - drawSize.width / 2,
            y: rect.midY - drawSize.height / 2,
            width: drawSize.width,
            height: drawSize.height
        )
        draw(in: drawRect)
    }
}

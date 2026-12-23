import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

final class SourcePicker: NSObject, SCContentSharingPickerObserver {
    var result: ((Result<SCContentFilter?, Error>) -> Void)?

    func show(result: @escaping (Result<SCContentFilter?, Error>) -> Void) {
        self.result = result
        let picker = SCContentSharingPicker.shared
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = [.singleWindow, .singleDisplay]
        if let bundleID = Bundle.main.bundleIdentifier {
            configuration.excludedBundleIDs = [bundleID]
        }
        configuration.allowsChangingSelectedContent = false
        picker.defaultConfiguration = configuration
        picker.maximumStreamCount = 1
        picker.add(self)
        picker.isActive = true
        picker.present()
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        finish(.success(nil))
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        finish(.success(filter))
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        finish(.failure(error))
    }

    private func finish(_ value: Result<SCContentFilter?, Error>) {
        DispatchQueue.main.async {
            guard let callback = self.result else { return }
            self.result = nil
            SCContentSharingPicker.shared.remove(self)
            callback(value)
        }
    }
}

@MainActor
final class RecorderModel: ObservableObject {
    enum Phase { case ready, starting, preview, recording, paused, saving }

    @Published var inspector = StudioInspector.capture
    @Published var appearance = UserDefaults.standard.string(forKey: "studioAppearance")
        .flatMap(StudioAppearance.init(rawValue:)) ?? .system {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "studioAppearance") }
    }
    @Published var showLibrary = false
    @Published var showTeleprompter = false
    let teleprompter = Teleprompter()
    @Published private(set) var customColor = Color(red: 0.21, green: 0.22, blue: 0.39)
    @Published private(set) var backdropPreview: CGImage?
    @Published private(set) var customImageName: String?
    @Published var phase: Phase = .ready
    @Published var pickingSource = false
    @Published var source: SCContentFilter?
    @Published var image: CGImage?
    @Published var error: String?
    @Published var latest: URL?
    @Published var files: [URL] = []
    @Published var cameraID = ""
    @Published var microphoneID = ""
    @Published var microphone = true
    @Published var systemAudio = false
    @Published var cursor = true
    @Published var resolution = Resolution.fullHD
    @Published var fps = 30
    @Published var layout = Layout() {
        didSet { capture?.setLayout(layout) }
    }
    @Published var folder: URL

    let cameras = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
        mediaType: .video, position: .unspecified
    ).devices
    let microphones = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.microphone], mediaType: .audio, position: .unspecified
    ).devices

    private let picker = SourcePicker()
    private lazy var backdropCompositor = Compositor()

    lazy var backdropThumbnails: [Backdrop: CGImage] = Dictionary(uniqueKeysWithValues:
        (Backdrop.availableScenery + Backdrop.colors).compactMap { backdrop in
            let image = backdrop.assetURL.flatMap { loadBackdrop(from: $0, maxPixelSize: 320) }
            return makeBackdropPreview(Layout(backdrop: backdrop, image: image), width: 240).map { (backdrop, $0) }
        }
    )
    private var capture: CaptureSession?
    private var captureID: UUID?
    private var started: Date?
    private var elapsedBeforePause = 0.0
    private var statusItem: NSStatusItem?
    private var rehearseAfterEditing = false

    var active: Bool { phase == .recording || phase == .paused }
    var isDisplaySelected: Bool { source?.style == .display }
    var busy: Bool { phase == .starting || phase == .saving }
    var sourceLabel: String {
        guard let source else { return "Choose screen or window" }
        return source.style == .window ? "Window selected" : "Display selected"
    }

    init() {
        if let saved = UserDefaults.standard.url(forKey: "recordingFolder") {
            folder = saved
        } else {
            folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/FrameTake", isDirectory: true)
        }
        cameraID = cameras.first?.uniqueID ?? ""
        microphone = AVCaptureDevice.default(for: .audio) != nil
        reloadFiles()
        restoreBackdrop()
    }

    func closeTeleprompterEditor(rehearse: Bool) {
        rehearseAfterEditing = rehearse
        showTeleprompter = false
    }

    func teleprompterEditorDidClose() {
        guard rehearseAfterEditing else { return }
        rehearseAfterEditing = false
        if phase == .ready { teleprompter.rehearse() }
    }

    func chooseSource() {
        guard phase == .ready, !pickingSource else { return }
        teleprompter.dismiss()
        pickingSource = true
        picker.show { [weak self] response in
            guard let self else { return }
            self.pickingSource = false
            switch response {
            case .success(let filter):
                if let filter { self.source = filter; self.image = nil }
            case .failure(let error): self.error = error.localizedDescription
            }
        }
    }

    func begin(record: Bool) async {
        guard let source, !pickingSource, !showTeleprompter, !showLibrary,
              phase == .ready || phase == .preview else { return }
        let wantsReader = record && teleprompter.enabledForRecording
        phase = .starting
        teleprompter.dismiss()
        error = nil
        image = nil
        if let capture {
            captureID = nil
            _ = try? await capture.stop()
            self.capture = nil
        }
        let protectedSelection: TeleprompterCapture.Selection?
        do {
            protectedSelection = wantsReader ? try await TeleprompterCapture.excludingReader(from: source) : nil
        } catch {
            phase = .ready
            self.error = error.localizedDescription
            return
        }
        let camera = cameras.first { $0.uniqueID == cameraID }
        if camera != nil, !(await permission(for: .video)) {
            phase = .ready
            error = "Allow camera access in System Settings → Privacy & Security → Camera, or set Camera to Off."
            return
        }
        if record, microphone, !(await permission(for: .audio)) {
            phase = .ready
            error = "Allow microphone access in System Settings → Privacy & Security → Microphone, or switch off Microphone."
            return
        }

        let options = RecordingOptions(
            resolution: resolution, fps: fps, camera: camera, microphone: microphone,
            microphoneID: microphoneID.isEmpty ? nil : microphoneID,
            systemAudio: systemAudio, cursor: cursor, layout: layout
        )
        let id = UUID()
        captureID = id
        let session = CaptureSession(options: options) { [weak self] frame in
            DispatchQueue.main.async {
                guard let self, self.captureID == id else { return }
                self.image = frame
            }
        } interrupted: { [weak self] failure in
            Task { @MainActor in
                guard let self, self.captureID == id else { return }
                await self.end(interruption: failure.localizedDescription)
            }
        }
        capture = session
        do {
            let destination = record ? newRecordingURL() : nil
            if record {
                if protectedSelection != nil {
                    studioWindow?.orderOut(nil)
                } else {
                    NSApp.hide(nil)
                }
            }
            try await session.start(filter: protectedSelection?.filter ?? source, destination: destination)
            guard captureID == id else { return }
            if record {
                started = Date()
                elapsedBeforePause = 0
                phase = .recording
                if let protectedSelection {
                    teleprompter.beginRecording(on: protectedSelection.displayID) { [weak self] in
                        Task { await self?.end() }
                    }
                }
                updateStatusItem()
            } else {
                phase = .preview
            }
        } catch {
            captureID = nil
            capture = nil
            phase = .ready
            self.error = error.localizedDescription
            revealWindow()
        }
    }

    func end(interruption: String? = nil) async {
        guard let session = capture, phase != .saving else { return }
        let wasRecording = active
        teleprompter.dismiss()
        captureID = nil
        capture = nil
        phase = .saving
        if wasRecording { updateStatusItem() }
        do {
            if let output = try await session.stop() {
                latest = output
                reloadFiles()
            }
            error = interruption
        } catch {
            reloadFiles()
            self.error = error.localizedDescription
        }
        if interruption != nil { source = nil }
        started = nil
        elapsedBeforePause = 0
        image = nil
        phase = .ready
        if wasRecording || interruption != nil { revealWindow() }
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
    }

    func togglePause() {
        if phase == .recording {
            elapsedBeforePause = elapsed(at: Date())
            started = nil
            phase = .paused
            capture?.setPaused(true)
            teleprompter.setRecordingPaused(true)
        } else if phase == .paused {
            started = Date()
            phase = .recording
            capture?.setPaused(false)
            teleprompter.setRecordingPaused(false)
        }
        updateStatusItem()
    }

    func elapsed(at date: Date) -> TimeInterval {
        elapsedBeforePause + (started.map { date.timeIntervalSince($0) } ?? 0)
    }

    func pickBackground() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose an image for the recording canvas."
        if panel.runModal() == .OK, let url = panel.url {
            if let background = loadBackdrop(from: url) {
                UserDefaults.standard.set(url, forKey: "backgroundImageURL")
                UserDefaults.standard.removeObject(forKey: "backgroundColor")
                applyBackdrop(.custom, image: background, imageName: url.lastPathComponent)
            } else {
                error = "FrameTake could not open this image."
            }
        }
    }

    func selectBackdrop(_ backdrop: Backdrop) {
        guard layout.backdrop != backdrop else { return }
        let image = backdrop.assetURL.flatMap { loadBackdrop(from: $0) }
        applyBackdrop(backdrop, image: image)
    }

    func selectBackgroundColor(_ color: Color) {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB), let value = CIColor(color: rgb) else { return }
        customColor = Color(nsColor: rgb)
        UserDefaults.standard.set([rgb.redComponent, rgb.greenComponent, rgb.blueComponent], forKey: "backgroundColor")
        UserDefaults.standard.removeObject(forKey: "backgroundImageURL")
        applyBackdrop(.custom, color: value)
    }

    private func restoreBackdrop() {
        let defaults = UserDefaults.standard
        let selected = defaults.string(forKey: "backgroundPreset").flatMap(Backdrop.init(rawValue:)) ?? Backdrop.defaultPreset
        if selected == .custom {
            if let url = defaults.url(forKey: "backgroundImageURL"), let image = loadBackdrop(from: url) {
                applyBackdrop(.custom, image: image, imageName: url.lastPathComponent)
                return
            }
            if let rgb = defaults.array(forKey: "backgroundColor") as? [Double], rgb.count == 3 {
                let color = CIColor(red: rgb[0], green: rgb[1], blue: rgb[2])
                customColor = Color(nsColor: NSColor(ciColor: color))
                applyBackdrop(.custom, color: color)
                return
            }
        }
        let artMissing = selected.assetName != nil && selected.assetURL == nil
        let preset = selected == .custom || artMissing ? Backdrop.defaultPreset : selected
        applyBackdrop(preset, image: preset.assetURL.flatMap { loadBackdrop(from: $0) })
    }

    private func applyBackdrop(_ backdrop: Backdrop, image: CIImage? = nil, color: CIColor? = nil, imageName: String? = nil) {
        var updated = layout
        updated.backdrop = backdrop
        updated.image = image
        updated.customColor = color
        layout = updated
        backdropPreview = makeBackdropPreview(updated, width: 1440)
        customImageName = imageName
        UserDefaults.standard.set(backdrop.rawValue, forKey: "backgroundPreset")
    }

    private func makeBackdropPreview(_ layout: Layout, width: CGFloat) -> CGImage? {
        let rect = CGRect(x: 0, y: 0, width: width, height: width * 9 / 16)
        let image = backdropCompositor.background(in: rect, layout: layout)
        return backdropCompositor.context.createCGImage(image, from: rect.integral)
    }

    func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        if panel.runModal() == .OK, let url = panel.url {
            folder = url
            UserDefaults.standard.set(url, forKey: "recordingFolder")
            reloadFiles()
        }
    }

    func showFolder() {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func reloadFiles() {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.creationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        files = urls.filter { url in
            url.lastPathComponent.hasPrefix("FrameTake ") &&
                ["mp4", "mov"].contains(url.pathExtension.lowercased()) &&
                (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private func permission(for media: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: media) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: media)
        default: return false
        }
    }

    private func newRecordingURL() -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let date = formatter.string(from: Date())
        let suffix = UUID().uuidString.prefix(6)
        return folder.appendingPathComponent("FrameTake \(date) \(suffix).mp4")
    }

    private var studioWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue == "studio" }
    }

    private func revealWindow() {
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        studioWindow?.makeKeyAndOrderFront(nil)
    }

    private func updateStatusItem() {
        if statusItem == nil {
            statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        }
        let icon = phase == .paused ? "pause.circle.fill" : "record.circle"
        statusItem?.button?.image = NSImage(systemSymbolName: icon, accessibilityDescription: "FrameTake recording")
        statusItem?.button?.toolTip = "FrameTake recording"
        let menu = NSMenu()
        menu.addItem(withTitle: phase == .saving ? "Saving Recording…" : "Stop and Save",
                     action: phase == .saving ? nil : #selector(stopFromMenu), keyEquivalent: "").target = self
        if active {
            menu.addItem(withTitle: phase == .paused ? "Resume" : "Pause",
                         action: #selector(pauseFromMenu), keyEquivalent: "").target = self
            if teleprompter.recording {
                menu.addItem(withTitle: "Show Teleprompter",
                             action: #selector(showTeleprompterFromMenu), keyEquivalent: "").target = self
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Show FrameTake", action: #selector(showFromMenu), keyEquivalent: "").target = self
        statusItem?.menu = menu
    }

    @objc private func stopFromMenu() { Task { await end() } }
    @objc private func pauseFromMenu() { togglePause() }
    @objc private func showTeleprompterFromMenu() { teleprompter.showDuringRecording() }
    @objc private func showFromMenu() { revealWindow() }
}

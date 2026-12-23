import AppKit
import SwiftUI

@MainActor
final class Teleprompter: NSObject, ObservableObject, NSWindowDelegate {
    private static let scriptKey = "teleprompter.script"
    private static let speedKey = "teleprompter.speed"
    private static let sizeKey = "teleprompter.fontSize"
    private static let enabledKey = "teleprompter.showWhenRecording"

    @Published var script = UserDefaults.standard.string(forKey: scriptKey) ?? "" {
        didSet { UserDefaults.standard.set(script, forKey: Self.scriptKey) }
    }
    @Published var speed = UserDefaults.standard.object(forKey: speedKey) as? Double ?? 32 {
        didSet { UserDefaults.standard.set(speed, forKey: Self.speedKey) }
    }
    @Published var fontSize = UserDefaults.standard.object(forKey: sizeKey) as? Double ?? 30 {
        didSet { UserDefaults.standard.set(fontSize, forKey: Self.sizeKey) }
    }
    @Published var showWhenRecording = UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(showWhenRecording, forKey: Self.enabledKey) }
    }

    @Published private(set) var playing = false
    @Published private(set) var recording = false
    private var panel: NSPanel?
    private weak var reader: NSScrollView?
    private var timer: Timer?
    private var lastTick = 0.0
    private var targetOffset: CGFloat?
    private var lastActualOffset: CGFloat?
    private var resumeAfterRecordingPause = false
    private var stopRecording: (() -> Void)?

    var hasScript: Bool { !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var enabledForRecording: Bool { showWhenRecording && hasScript }

    func rehearse() {
        guard hasScript, !recording else { return }
        present(focus: true)
        rewind()
    }

    func beginRecording(on displayID: CGDirectDisplayID?, stop: @escaping () -> Void) {
        recording = true
        stopRecording = stop
        present(on: displayID)
        rewind()
        play()
    }

    func showDuringRecording() {
        guard recording else { return }
        present()
    }

    func setRecordingPaused(_ paused: Bool) {
        if paused {
            resumeAfterRecordingPause = playing
            pause()
        } else if resumeAfterRecordingPause {
            resumeAfterRecordingPause = false
            if panel?.isVisible == true { play() }
        }
    }

    func dismiss() {
        pause()
        panel?.orderOut(nil)
        recording = false
        resumeAfterRecordingPause = false
        stopRecording = nil
    }

    func windowWillClose(_ notification: Notification) { pause() }

    func attachReader(_ scrollView: NSScrollView) { reader = scrollView }

    func togglePlayback() {
        if playing { pause() } else { play() }
    }

    func rewind() {
        pause()
        scroll(to: 0)
    }

    func finishRecording() { stopRecording?() }

    private func present(on displayID: CGDirectDisplayID? = nil, focus: Bool = false) {
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 530, height: 270),
                styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
                backing: .buffered, defer: false
            )
            panel.title = "FrameTake Teleprompter"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.isMovableByWindowBackground = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.level = .floating
            panel.contentMinSize = NSSize(width: 355, height: 180)
            panel.delegate = self
            panel.contentView = NSHostingView(rootView: TeleprompterReader(controller: self))
            self.panel = panel
            let screen = NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
            } ?? NSScreen.screens.first
            if let visible = screen?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: visible.midX - panel.frame.width / 2,
                                             y: visible.maxY - panel.frame.height - 8))
            }
        }
        if focus {
            panel?.makeKeyAndOrderFront(nil)
        } else {
            panel?.orderFrontRegardless()
        }
    }

    private func play() {
        guard !playing, hasScript else { return }
        if let reader, reader.contentView.bounds.minY >= maxScroll(reader) - 0.5 {
            scroll(to: 0)
        }
        playing = true
        targetOffset = nil
        lastActualOffset = nil
        lastTick = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func pause() {
        timer?.invalidate()
        timer = nil
        playing = false
    }

    private func advance() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = min(now - lastTick, 0.1)
        lastTick = now
        guard let reader else { return }
        let limit = maxScroll(reader)
        let current = reader.contentView.bounds.minY
        let base = lastActualOffset == current ? targetOffset ?? current : current
        let position = min(base + speed * elapsed, limit)
        scroll(to: position)
        targetOffset = position
        lastActualOffset = reader.contentView.bounds.minY
        if position >= limit { pause() }
    }

    private func maxScroll(_ reader: NSScrollView) -> CGFloat {
        max(0, (reader.documentView?.frame.height ?? 0) - reader.contentView.bounds.height)
    }

    private func scroll(to y: CGFloat) {
        guard let reader else { return }
        reader.contentView.scroll(to: NSPoint(x: 0, y: y))
        reader.reflectScrolledClipView(reader.contentView)
    }
}

struct TeleprompterEditor: View {
    @ObservedObject var controller: Teleprompter
    let displaySelected: Bool
    let canRehearse: Bool
    let done: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("Teleprompter")
                    .font(.system(size: 24, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { done(false) }.keyboardShortcut(.cancelAction)
            }

            VStack(alignment: .leading, spacing: 7) {
                Text("Script").font(.headline).accessibilityHidden(true)
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $controller.script)
                        .font(.system(size: 15))
                        .scrollContentBackground(.hidden)
                        .accessibilityLabel("Script")
                        .padding(8)
                    if controller.script.isEmpty {
                        Text("Type or paste your script here…")
                            .foregroundStyle(StudioPalette.muted)
                            .padding(.leading, 14)
                            .padding(.top, 11)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .frame(minHeight: 182)
                .background(StudioPalette.field, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(StudioPalette.line).allowsHitTesting(false) }
            }

            HStack(spacing: 22) {
                Slider(value: $controller.speed, in: 10...110, step: 1) { Text("Scroll speed") }
                Text("\(Int(controller.speed)) pt/s").monospacedDigit().foregroundStyle(StudioPalette.muted)
                    .frame(width: 52, alignment: .trailing)
                Slider(value: $controller.fontSize, in: 18...52, step: 1) { Text("Text size") }
                Text("\(Int(controller.fontSize)) pt").monospacedDigit().foregroundStyle(StudioPalette.muted)
                    .frame(width: 36, alignment: .trailing)
            }
            .font(.subheadline)
            Toggle("Show and scroll when recording starts", isOn: $controller.showWhenRecording)
            if displaySelected && controller.enabledForRecording && !CGPreflightScreenCaptureAccess() {
                HStack(alignment: .top, spacing: 12) {
                    Text("Allow Screen & System Audio Recording so FrameTake can exclude the teleprompter from full-display recordings.")
                        .font(.subheadline).foregroundStyle(StudioPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Allow Screen Recording…", action: Self.requestScreenAccess)
                }
            }
            HStack {
                Text("Script saved on this Mac")
                    .font(.caption).foregroundStyle(StudioPalette.muted)
                Spacer()
                Button {
                    done(true)
                } label: {
                    Label("Rehearse", systemImage: "play.fill")
                }
                .controlSize(.large)
                .disabled(!controller.hasScript || !canRehearse)
                .help(canRehearse ? "Open the floating reader" : "End the live preview to rehearse")
            }
        }
        .padding(22)
        .frame(width: 640)
        .foregroundStyle(StudioPalette.text)
        .background(StudioPalette.stage)
        .tint(StudioPalette.accent)
    }

    static func requestScreenAccess() {
        guard !CGPreflightScreenCaptureAccess() else { return }
        _ = CGRequestScreenCaptureAccess()
        if !CGPreflightScreenCaptureAccess(),
           let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(settings)
        }
    }
}

private struct TeleprompterReader: View {
    @ObservedObject var controller: Teleprompter

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Teleprompter").font(.system(size: 13, weight: .semibold))
                Spacer()
                if controller.recording {
                    Button("Stop & Save", action: controller.finishRecording)
                        .buttonStyle(.borderedProminent).tint(StudioPalette.record)
                }
            }
            .padding(.leading, 75).padding(.trailing, 11)
            .frame(height: 37)
            .background(StudioPalette.bar)
            StudioPalette.line.frame(height: 1)
            ReaderText(controller: controller)
            StudioPalette.line.frame(height: 1)
            HStack(spacing: 9) {
                Button(action: controller.togglePlayback) {
                    Label(controller.playing ? "Pause Script" : "Play Script",
                          systemImage: controller.playing ? "pause.fill" : "play.fill")
                }
                Button(action: controller.rewind) {
                    Image(systemName: "backward.end.fill")
                }.accessibilityLabel("Restart script").help("Restart script")
                Spacer(minLength: 8)
                Slider(value: $controller.speed, in: 10...110, step: 1) { Text("Scroll speed") }
                    .labelsHidden().frame(minWidth: 56, idealWidth: 96, maxWidth: 110)
                Text("\(Int(controller.speed)) pt/s")
                    .monospacedDigit().foregroundStyle(StudioPalette.muted)
                    .frame(width: 49, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .medium))
            .buttonStyle(.bordered)
            .padding(.horizontal, 10)
            .frame(height: 37)
            .background(StudioPalette.bar)
        }
        .background(StudioPalette.stage)
        .foregroundStyle(StudioPalette.text)
        .tint(StudioPalette.accent)
    }
}

private struct ReaderText: NSViewRepresentable {
    @ObservedObject var controller: Teleprompter

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        let textView = NSTextView(frame: CGRect(x: 0, y: 0, width: 520, height: 180))
        textView.drawsBackground = false
        textView.isEditable = false
        textView.isSelectable = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = NSSize(width: 0, height: 180)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 23, height: 24)
        textView.setAccessibilityLabel("Teleprompter script")
        scrollView.documentView = textView
        controller.attachReader(scrollView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        let content = controller.script.trimmingCharacters(in: .whitespacesAndNewlines)
        let size = controller.fontSize
        guard context.coordinator.script != content || context.coordinator.fontSize != size else { return }
        context.coordinator.script = content
        context.coordinator.fontSize = size
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 6
        paragraph.paragraphSpacing = 11
        textView.textStorage?.setAttributedString(NSAttributedString(string: content + "\n\n\n\n", attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .medium),
            .foregroundColor: NSColor(StudioPalette.text),
            .paragraphStyle: paragraph
        ]))
        textView.sizeToFit()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var script: String?
        var fontSize: Double?
    }
}

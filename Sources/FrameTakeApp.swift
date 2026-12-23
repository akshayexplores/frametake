import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let recorder = RecorderModel()

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if recorder.active || recorder.busy { return .terminateCancel }
        return .terminateNow
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { sender.windows.first { $0.canBecomeKey }?.makeKeyAndOrderFront(nil) }
        return true
    }
}

@main
struct FrameTakeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("FrameTake", id: "studio") {
            StudioView(model: delegate.recorder)
                .frame(minWidth: 950, minHeight: 570)
        }
        .defaultSize(width: 1220, height: 720)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Start Recording") { Task { await delegate.recorder.begin(record: true) } }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(delegate.recorder.source == nil || delegate.recorder.busy || delegate.recorder.active)
                Button("Stop and Save") { Task { await delegate.recorder.end() } }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!delegate.recorder.active)
            }
        }
    }
}

enum StudioInspector: String, CaseIterable, Identifiable {
    case capture = "Capture", style = "Style", output = "Output"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .capture: "viewfinder"
        case .style: "swatchpalette"
        case .output: "arrow.down.to.line"
        }
    }
}

private struct NavigationButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.65 : 1) : 0.45)
    }
}

struct StudioView: View {
    @ObservedObject var model: RecorderModel

    var body: some View {
        VStack(spacing: 0) {
            header
            rule
            HStack(spacing: 0) {
                navigation
                StudioPalette.line.frame(width: 1)
                if model.showLibrary {
                    library.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    workspace.frame(maxWidth: .infinity, maxHeight: .infinity)
                    StudioPalette.line.frame(width: 1)
                    inspector.frame(width: 300)
                }
            }
            if !model.showLibrary {
                rule
                footer
            }
        }
        .foregroundStyle(StudioPalette.text)
        .background(StudioPalette.stage)
        .tint(StudioPalette.accent)
        .preferredColorScheme(model.appearance.colorScheme)
        .sheet(isPresented: $model.showTeleprompter, onDismiss: model.teleprompterEditorDidClose) {
            TeleprompterEditor(controller: model.teleprompter, displaySelected: model.isDisplaySelected,
                               canRehearse: model.phase == .ready, done: model.closeTeleprompterEditor)
        }
        .alert("FrameTake", isPresented: Binding(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } }
        )) {
            Button("OK", role: .cancel) { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    private var rule: some View { StudioPalette.line.frame(height: 1) }

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: "viewfinder.circle")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(StudioPalette.accent)
                .accessibilityHidden(true)
            Text("FrameTake")
                .font(.system(size: 14, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if !model.showLibrary {
                Button {
                    model.inspector = .output
                } label: {
                    Label("\(model.resolution.label)  ·  \(model.fps) fps  ·  16:9", systemImage: "rectangle")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                }
                .buttonStyle(.bordered)
                .help("Change video output settings")
            }
        }
        .padding(.leading, 78)
        .padding(.trailing, 20)
        .frame(height: 51)
        .background(StudioPalette.bar)
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Studio")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(StudioPalette.muted)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, 9)
                .padding(.bottom, 4)
            ForEach(StudioInspector.allCases) { section in
                navigationButton(section.rawValue, icon: section.symbol,
                                 selected: !model.showLibrary && model.inspector == section) {
                    model.showLibrary = false
                    model.inspector = section
                }
            }
            rule.padding(.vertical, 8)
            navigationButton("Teleprompter", icon: "text.alignleft", selected: model.showTeleprompter) {
                model.showTeleprompter = true
            }
            .disabled(model.active || model.busy)
            navigationButton("Recordings", icon: "film.stack", selected: model.showLibrary) {
                model.reloadFiles()
                model.showLibrary = true
            }
            .disabled(model.phase != .ready)
            Spacer(minLength: 0)
        }
        .frame(width: 142)
        .padding(.horizontal, 11)
        .padding(.vertical, 22)
        .frame(maxHeight: .infinity)
        .background(StudioPalette.sidebar)
    }

    private func navigationButton(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(selected ? StudioPalette.accent : StudioPalette.muted)
                    .frame(width: 17)
                Text(title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 33)
            .background(selected ? StudioPalette.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(NavigationButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var workspace: some View {
        VStack(spacing: 17) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Recording canvas")
                    .font(.system(size: 23, weight: .semibold))
                    .tracking(-0.45)
                    .accessibilityAddTraits(.isHeader)
                Text(model.source == nil ? "Choose the display or window you want to capture." : model.sourceLabel)
                    .font(.system(size: 12))
                    .foregroundStyle(StudioPalette.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            GeometryReader { proxy in
                let width = max(0, min(proxy.size.width - 26, (proxy.size.height - 26) * 16 / 9))
                let height = width * 9 / 16
                Group {
                    if let image = model.image {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                    } else {
                        canvasPlaceholder(width: width, height: height)
                    }
                }
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.black.opacity(0.12)).allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.16), radius: 10, x: 0, y: 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(StudioPalette.canvasMat, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(StudioPalette.line).allowsHitTesting(false) }

            HStack(spacing: 12) {
                Button {
                    model.inspector = .style
                } label: {
                    HStack(spacing: 9) {
                        if let image = model.backdropPreview {
                            Image(decorative: image, scale: 1).resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 34, height: 21)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        Text(model.customImageName ?? model.layout.backdrop.rawValue)
                            .font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                    }.padding(.vertical, 4).padding(.horizontal, 3)
                }
                .buttonStyle(.bordered)
                .help("Change recording background")
                Spacer()
                canvasStatus
                if let latest = model.latest {
                    Button {
                        NSWorkspace.shared.open(latest)
                    } label: { Label("Play Last", systemImage: "play.circle") }
                    .help("Play the last recording")
                }
            }
            .font(.system(size: 12, weight: .medium))
            .frame(height: 32)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
    }

    @ViewBuilder private var canvasStatus: some View {
        switch model.phase {
        case .recording, .paused:
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                Label(clock(model.elapsed(at: context.date)),
                      systemImage: model.phase == .paused ? "pause.circle.fill" : "record.circle")
                    .monospacedDigit()
                    .foregroundStyle(model.phase == .paused ? StudioPalette.accent : Color(red: 1, green: 0.53, blue: 0.48))
            }
        case .preview: Label("Live preview", systemImage: "viewfinder").foregroundStyle(StudioPalette.accent)
        default: Text("Layout preview").foregroundStyle(StudioPalette.muted)
        }
    }

    private func canvasPlaceholder(width: CGFloat, height: CGFloat) -> some View {
        let corner = model.layout.cameraCorner
        let alignment = Alignment(horizontal: corner.left ? .leading : .trailing,
                                  vertical: corner.top ? .top : .bottom)
        let edge = height * model.layout.cameraSize
        let radius = model.layout.cameraShape == .circle ? edge / 2 : edge * 0.15
        let area = 1 - model.layout.padding * 1.7
        return ZStack {
            if let image = model.backdropPreview {
                Image(decorative: image, scale: 1).resizable()
            } else {
                StudioPalette.field
            }
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    ForEach(0..<3) { _ in Circle().fill(StudioPalette.muted.opacity(0.48)).frame(width: 5, height: 5) }
                    Spacer()
                }
                .padding(.horizontal, 13).frame(height: 22)
                .background(StudioPalette.field)
                VStack(spacing: 12) {
                    Image(systemName: "macwindow.on.rectangle")
                        .font(.system(size: 23, weight: .regular))
                        .foregroundStyle(StudioPalette.accent)
                        .accessibilityHidden(true)
                    if model.source == nil {
                        Button("Choose Screen or Window") { model.chooseSource() }
                            .buttonStyle(.bordered)
                            .disabled(model.pickingSource)
                    } else if model.phase == .ready {
                        Button("Start Live Preview") { Task { await model.begin(record: false) } }
                            .buttonStyle(.bordered)
                    } else {
                        Text("Waiting for video").font(.subheadline).foregroundStyle(StudioPalette.muted)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(StudioPalette.stage.opacity(0.96))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .frame(width: width * 0.76 * area, height: height * 0.77 * area)
            .shadow(color: .black.opacity(0.34), radius: 14, x: 0, y: 8)

            if !model.cameraID.isEmpty {
                Image(systemName: "person.fill")
                    .font(.system(size: edge * 0.35))
                    .foregroundStyle(StudioPalette.accent)
                    .frame(width: edge, height: edge)
                    .background(StudioPalette.bar, in: RoundedRectangle(cornerRadius: radius))
                    .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(StudioPalette.line, lineWidth: 1.5) }
                    .padding(height * 0.035)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                    .accessibilityHidden(true)
            }
        }
    }

    private var inspector: some View {
        VStack(spacing: 0) {
            Text(model.inspector.rawValue)
                .font(.system(size: 14, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 17)
                .frame(height: 50)
            rule
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    switch model.inspector {
                    case .capture: captureControls
                    case .style: styleControls
                    case .output: outputControls
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(17)
            }
            .id(model.inspector)
        }
        .background(StudioPalette.inspector)
    }

    private var captureControls: some View {
        Group {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("Source")
                Button { model.chooseSource() } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "macwindow.on.rectangle")
                        Text(model.sourceLabel).lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(.caption)
                    }.frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(model.pickingSource)
                Toggle("Show pointer", isOn: $model.cursor)
            }
            rule
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("Camera & audio")
                Picker("Camera", selection: $model.cameraID) {
                    Text("Off").tag("")
                    ForEach(model.cameras, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                }
                Toggle("Microphone", isOn: $model.microphone)
                if model.microphone, !model.microphones.isEmpty {
                    Picker("Microphone input", selection: $model.microphoneID) {
                        Text("System default").tag("")
                        ForEach(model.microphones, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    }
                }
                Toggle("App or system audio", isOn: $model.systemAudio)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.regular)
        .disabled(model.phase != .ready)
    }

    private var styleControls: some View {
        Group {
            VStack(alignment: .leading, spacing: 11) {
                sectionTitle("Recording background")
                if !Backdrop.availableScenery.isEmpty {
                    backdropGrid("Scenery", choices: Backdrop.availableScenery)
                }
                backdropGrid("Colors", choices: Backdrop.colors)
                HStack {
                    Button { model.pickBackground() } label: { Label("Import Image…", systemImage: "photo") }
                    Spacer()
                    ColorPicker("Custom color", selection: Binding(
                        get: { model.customColor }, set: { model.selectBackgroundColor($0) }
                    ), supportsOpacity: false)
                }
                .controlSize(.small)
            }
            rule
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("Framing")
                Slider(value: $model.layout.padding, in: 0...0.22) { Text("Padding") }
                if !model.cameraID.isEmpty {
                    Picker("Camera shape", selection: $model.layout.cameraShape) {
                        ForEach(CameraShape.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Camera corner", selection: $model.layout.cameraCorner) {
                        ForEach(CameraCorner.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Slider(value: $model.layout.cameraSize, in: 0.13...0.38) { Text("Camera size") }
                    Toggle("Mirror camera", isOn: $model.layout.mirror).toggleStyle(.switch)
                }
            }
        }
        .disabled(model.busy)
    }

    private func backdropGrid(_ title: String, choices: [Backdrop]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(StudioPalette.muted)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(choices) { backdrop in
                    BackdropTile(backdrop: backdrop, image: model.backdropThumbnails[backdrop],
                                 selected: model.layout.backdrop == backdrop) { model.selectBackdrop(backdrop) }
                }
            }
        }
    }

    private var outputControls: some View {
        Group {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("Video")
                Picker("Resolution", selection: $model.resolution) {
                    ForEach(Resolution.allCases) { Text($0.label).tag($0) }
                }
                Picker("Frame rate", selection: $model.fps) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                LabeledContent("Format", value: "MP4 (H.264)")
            }.disabled(model.phase != .ready)
            rule
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("Save location")
                Text(localFolderPath).font(.subheadline).foregroundStyle(StudioPalette.muted)
                    .lineLimit(2).truncationMode(.middle)
                HStack {
                    Button("Change Folder…") { model.pickFolder() }.disabled(model.active || model.busy)
                    Button("Show in Finder") { model.showFolder() }
                }
            }
            rule
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("Appearance")
                Picker("Theme", selection: $model.appearance) {
                    ForEach(StudioAppearance.allCases) { Text($0.rawValue).tag($0) }
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder")
                .font(.system(size: 15)).foregroundStyle(StudioPalette.accent)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Save to").font(.system(size: 10, weight: .semibold)).foregroundStyle(StudioPalette.muted)
                Button(localFolderPath) { model.pickFolder() }
                    .font(.system(size: 12, weight: .medium))
                    .buttonStyle(.plain).lineLimit(1).truncationMode(.middle)
                    .help("Choose the recordings folder").disabled(model.active || model.busy)
            }
            Spacer(minLength: 14)
            if model.busy {
                ProgressView().controlSize(.small)
                Text(model.phase == .saving ? "Finishing…" : "Starting…").foregroundStyle(StudioPalette.muted)
            } else if model.active {
                Button(model.phase == .paused ? "Resume" : "Pause") { model.togglePause() }
                    .buttonStyle(.bordered).controlSize(.large)
                primaryButton("Stop & Save", icon: "stop.fill") { Task { await model.end() } }
            } else {
                Button(model.phase == .preview ? "End Preview" : "Live Preview") {
                    Task {
                        if model.phase == .preview { await model.end() }
                        else { await model.begin(record: false) }
                    }
                }
                .buttonStyle(.bordered).controlSize(.large)
                .disabled(model.source == nil || model.pickingSource)
                primaryButton("Record", icon: "record.circle") { Task { await model.begin(record: true) } }
                    .disabled(model.source == nil || model.pickingSource)
            }
        }
        .padding(.horizontal, 24)
        .frame(height: 65)
        .background(StudioPalette.bar)
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Recordings").font(.system(size: 24, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Text(localFolderPath).font(.subheadline).foregroundStyle(StudioPalette.muted)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("Open Folder") { model.showFolder() }

            }
            .padding(20)
            rule
            if model.files.isEmpty {
                ContentUnavailableView("No recordings yet", systemImage: "film.stack",
                                       description: Text("Record a screen or window to save your first video."))
                    .frame(maxHeight: .infinity)
            } else {
                List(model.files, id: \.self) { file in
                    HStack(spacing: 10) {
                        Image(systemName: "film")
                            .foregroundStyle(StudioPalette.accent)
                            .frame(width: 31, height: 31)
                            .background(StudioPalette.field, in: RoundedRectangle(cornerRadius: 6))
                            .accessibilityHidden(true)
                        Text(file.deletingPathExtension().lastPathComponent)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Play") { NSWorkspace.shared.open(file) }
                        Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: {
                            Image(systemName: "folder")
                        }.accessibilityLabel("Show in Finder").help("Show in Finder")
                    }
                    .padding(.vertical, 4)
                    .buttonStyle(.bordered)
                    .listRowBackground(StudioPalette.stage)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 12)
            }
        }
        .background(StudioPalette.stage)
    }

    private var localFolderPath: String {
        (model.folder.path as NSString).abbreviatingWithTildeInPath
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }

    private func primaryButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(minWidth: 94)
                .padding(.vertical, 4)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(StudioPalette.record)
    }

    private func clock(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        let hours = seconds / 3600
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, seconds / 60 % 60, seconds % 60)
            : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

private struct BackdropTile: View {
    let backdrop: Backdrop
    let image: CGImage?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    StudioPalette.field
                    if let image {
                        Image(decorative: image, scale: 1).resizable()
                    }
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(StudioPalette.bar, StudioPalette.accent)
                            .padding(4)
                    }
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(
                    selected ? StudioPalette.accent : StudioPalette.line, lineWidth: selected ? 1.5 : 1
                ) }
                Text(backdrop.rawValue)
                    .font(.system(size: 10, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? StudioPalette.accent : StudioPalette.text)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(backdrop.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("Use \(backdrop.rawValue) as the recording background")
    }
}

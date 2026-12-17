import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct VoiceIsolatorApp: App {
    // The App doesn't observe the controller (that redrew the menu bar item on
    // every change); the icon has its own model and the panel observes the rest.
    private let controller: AppController
    @StateObject private var menuBar: MenuBarIconModel

    init() {
        // Off-screen renders of the panel, Settings and training window (Solo rebrand): draws
        // them to PNG files and exits, before the driver ping, the controller or any audio,
        // window or menu bar item (UIRender.swift).
        if let code = UIRender.runIfAsked(CommandLine.arguments) { exit(code) }
        // Command-line import of an other voice (1.5.0): runs instead of the app and exits,
        // before the driver ping, any audio, window or menu bar item.
        if let code = OtherVoiceImport.runIfAsked(CommandLine.arguments) { exit(code) }
        // First: ping the driver so the virtual mic exists before the controller looks for it.
        DriverHeartbeat.shared.start()
        let controller = AppController()
        self.controller = controller
        _menuBar = StateObject(wrappedValue: controller.menuBar)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(c: controller)
                // The mic opens while the panel shows, so its meters work (15 Dec 2026).
                .background(WindowVisibilityReader { [controller] visible in
                    controller.previewWindow(.panel, visible: visible)
                })
                // Keeps the panel's window as tall as its content (no strips above and
                // below) and logs the window once at first show (1.3.2).
                .background(PanelWindowProbe())
        } label: {
            MenuBarIcon(state: menuBar.state)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The enrollment window is opened by hand (not as a SwiftUI scene) so it never
/// pops up on its own when the app launches.
@MainActor
enum EnrollmentWindow {
    private static var window: NSWindow?
    private static var closeObserver: NSObjectProtocol?

    /// `otherVoice`: record a colleague's voice to reject (1.5.0) instead of his own. Ignored
    /// while a recording runs (the window keeps what it's recording).
    /// `style`: open on that speaking style (Settings' Record…, 1.7.0) instead of his own voice.
    static func show(controller: AppController, otherVoice: Bool = false, style: VoiceStyleKind? = nil) {
        if otherVoice { controller.prepareOtherVoiceTraining() } else { controller.prepareOwnerTraining() }
        if !otherVoice, let style { controller.chooseWhatToRecord(style) }
        if window == nil {
            let host = NSHostingController(rootView: EnrollmentView(c: controller))
            let w = NSWindow(contentViewController: host)
            w.title = "Train Your Voice"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: w, queue: .main
            ) { _ in
                Task { @MainActor in controller.enrollmentWindowClosed() }
            }
        }
        window?.title = controller.enrollTarget == .otherVoice ? "Train Another Voice" : "Train Your Voice"
        controller.enrollmentWindowOpened()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Small window for the less common settings, so the menu bar panel keeps a
/// fixed height (a menu bar window does not grow reliably when content expands).
@MainActor
enum SettingsWindow {
    private static var window: NSWindow?

    static func show(controller: AppController) {
        if window == nil {
            // The mic opens while Settings shows, so the panel's meters and readout work
            // while he adjusts his mic (15 Dec 2026); closing Settings releases it.
            let host = NSHostingController(rootView: SettingsView(c: controller)
                .background(WindowVisibilityReader { [controller] visible in
                    controller.previewWindow(.settings, visible: visible)
                }))
            let w = NSWindow(contentViewController: host)
            w.title = SoloText.settingsTitle
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Menu bar panel

/// The "Only my voice" pill's choices: switched off, or on with one of the ways it works.
enum OnlyMyVoiceChoice: Hashable {
    case off
    case mode(IsolationMode)
}

/// The menu bar panel (Solo look, Caleb 15 Dec 2026): header with the app icon, name and the
/// on/off switch; the status line; a card of settings rows with icons; a card of meters; a cog
/// for Settings and Quit. Explanations sit behind "i" buttons; warnings and problems stay
/// inline and loud.
struct MenuView<M: SoloModel>: View {
    @ObservedObject var c: M

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header

            VStack(alignment: .leading, spacing: 3) {
                status
                // F18 tail-saver and busy-Mac captions (Caleb, 15 Dec 2026, 1.4.1).
                PanelStatusCaptions(note: showsDot && c.isPreviewing ? SoloText.readyCaption : nil,
                                    f18: c.dictationKeyState.panelCaption(lastHold: c.lastF18Hold),
                                    busy: c.recentlyUnfiltered && c.warningText == nil)
                    .padding(.leading, captionInset)
            }

            SoloCard {
                microphoneRow
                SoloRowDivider()
                onlyMyVoiceRow
                SoloRowDivider()
                noiseRow
            }

            SoloCard {
                MicLevelRow(label: "Mic in", level: c.inputLevel, peakHold: c.inputPeakHold, clipped: c.inputClipped,
                            labelFont: .body, labelWidth: Self.meterLabelWidth)
                    .padding(.vertical, 7)
                SoloRowDivider(inset: 0)
                LevelRow(label: "Clean out", level: c.outputLevel, trailing: MicLevelRow.clippedWidth,
                         labelFont: .body, labelWidth: Self.meterLabelWidth)
                    .padding(.vertical, 7)
                if let readout = c.voiceMatchReadout {
                    SoloRowDivider(inset: 0)
                    readoutRow(readout)
                        .padding(.vertical, 6)
                }
            }

            footer
        }
        .padding(14)
        .frame(width: SoloStyle.panelWidth)
        .tint(SoloStyle.green)
        // Report the content's real height so the menu bar window grows and
        // shrinks with it (upstream's fix); otherwise a taller earlier state
        // leaves empty strips above and below the panel.
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Captions under the status line start where its text does: after the icon of a problem
    /// line, after the dot of a calm one.
    static var statusTextInset: CGFloat { 22 }
    static var dotInset: CGFloat { 15 }
    private var showsDot: Bool {
        c.driverInstalled && c.micAllowed && c.errorText == nil && c.isEnabled && c.warningText == nil
    }
    private var captionInset: CGFloat { showsDot ? Self.dotInset : Self.statusTextInset }
    static var meterLabelWidth: CGFloat { 74 }

    private var header: some View {
        HStack(spacing: 9) {
            SoloAppIcon(size: 26)
            Text(SoloText.appName).font(.system(size: 15, weight: .semibold))
            Spacer()
            Toggle("", isOn: $c.isEnabled)
                .toggleStyle(SoloSwitchStyle(large: true, showsLabel: false))
                .labelsHidden()
                .fixedSize()
                .help("Turn processing on or off. When off, your mic passes through unchanged.")
                .accessibilityLabel("\(SoloText.appName) on")
        }
    }

    // MARK: Rows

    private var microphoneRow: some View {
        let connected = c.inputs.first { $0.uid == c.selectedInputUID }?.name
        let mic = SoloText.chosenMic(selectedUID: c.selectedInputUID, connectedName: connected,
                                     knownName: c.voiceSamples[c.selectedInputUID]?.micName,
                                     activeName: c.activeInputName)
        let picker = SoloMenuPicker(title: "Microphone", selection: $c.selectedInputUID, current: mic.short,
                                    fullCurrent: mic.full, note: mic.notConnected ? SoloText.notConnectedSuffix : nil) {
            Text("System default").tag("")
            ForEach(c.inputs) { d in
                Text(d.name).tag(d.uid)
            }
            // The chosen mic while it's unplugged, so the menu still ticks it.
            if !c.selectedInputUID.isEmpty && connected == nil {
                Text((c.voiceSamples[c.selectedInputUID]?.micName ?? "Chosen mic") + SoloText.notConnectedSuffix)
                    .tag(c.selectedInputUID)
            }
        }
        .help(mic.full)
        let label = HStack(spacing: 0) {
            SoloRowIcon(systemName: "mic")
            Text("Microphone").lineLimit(1).layoutPriority(1)
                .padding(.leading, 8)
        }
        return Group {
            if mic.notConnected {
                // Rare, and the name plus "(not connected)" don't fit beside the title: the
                // pill takes its own line so both read in full.
                VStack(alignment: .trailing, spacing: 4) {
                    label.frame(maxWidth: .infinity, alignment: .leading)
                    picker.padding(.leading, SoloStyle.rowTextInset)
                }
            } else {
                HStack(spacing: 0) {
                    label
                    Spacer(minLength: 8)
                    picker
                }
            }
        }
        .padding(.vertical, 6)
    }

    /// "Only my voice" is one row (Caleb, 15 Dec 2026): icon, title, "i", and on the right a
    /// pill whose menu holds the ways it works and Off; on a mic not trained yet, just a Train my
    /// voice button. Retraining and deleting live in Settings > Voice training (Caleb, 17 Dec
    /// 2026). The untrained-mic warning stays in the status line.
    private var onlyMyVoiceRow: some View {
        HStack(spacing: 0) {
            SoloRowIcon(systemName: "scope")
            Text("Only my voice").lineLimit(1).layoutPriority(1)
                .padding(.leading, 8)
            InfoButton(text: c.onlyMyVoiceInfo, topic: "Only my voice")
                .padding(.leading, 6)
            Spacer(minLength: 8)
            if let pill = SoloText.onlyMyVoicePill(micTrained: c.hasVoiceSample, on: c.onlyMyVoice,
                                                   modeTitle: c.isolationMode.title) {
                SoloMenuPicker(title: "Only my voice", selection: onlyMyVoiceChoice, current: pill,
                               choicesDisabled: !c.isEnabled) {
                    Section {
                        ForEach(IsolationMode.allCases) { mode in
                            Text(mode.title).tag(OnlyMyVoiceChoice.mode(mode))
                        }
                    }
                    Section {
                        Text(SoloText.onlyMyVoiceOff).tag(OnlyMyVoiceChoice.off)
                    }
                }
                .help("How \"Only my voice\" keeps other people out, or Off.")
            } else {
                Button(SoloText.trainMyVoice) { c.showTraining(otherVoice: false) }
                    .buttonStyle(SoloPillButtonStyle())
                    .fixedSize()
                    .help("Train your voice on \(c.activeInputName)")
                    .accessibilityHint("Only my voice needs your voice trained on this mic first.")
            }
        }
        .padding(.vertical, 6)
    }

    /// The pill's choice: Off is "Only my voice" switched off; a way switches it on with that way.
    private var onlyMyVoiceChoice: Binding<OnlyMyVoiceChoice> {
        Binding(
            get: { [c] in c.onlyMyVoice ? .mode(c.isolationMode) : .off },
            set: { [c] choice in
                switch choice {
                case .off:
                    if c.onlyMyVoice { c.onlyMyVoice = false }
                case .mode(let mode):
                    if c.isolationMode != mode { c.isolationMode = mode }
                    if !c.onlyMyVoice { c.onlyMyVoice = true }
                }
            })
    }

    private var noiseRow: some View {
        HStack(spacing: 8) {
            SoloRowIcon(systemName: "water.waves")
            Text("Remove background noise")
            Spacer(minLength: 6)
            Toggle("Remove background noise", isOn: $c.removeNoise)
                .toggleStyle(SoloSwitchStyle(showsLabel: false))
                .fixedSize()
                .labelsHidden()
                .disabled(!c.isEnabled)
        }
        .padding(.vertical, 6)
    }

    private func readoutRow(_ readout: String) -> some View {
        let parts = SoloText.readoutParts(readout)
        // The match may name a colleague (up to 40 characters): two lines on the left, so the
        // name isn't cut; the gate's state keeps its one line on the right.
        return HStack(alignment: .firstTextBaseline) {
            Text(parts.left)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if let right = parts.right {
                Text(right).lineLimit(1).fixedSize()
            }
        }
        .font(.caption).monospacedDigit()
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(readout.replacingOccurrences(of: "·", with: ","))
    }

    private var footer: some View {
        HStack {
            Button { c.showSettings() } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 17))
            }
            .buttonStyle(.borderless)
            .help("Settings")
            .accessibilityLabel("Settings")
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.borderless)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 2)
    }

    // MARK: Status

    @ViewBuilder
    private var status: some View {
        if !c.driverInstalled {
            Label("Driver not installed. Run scripts/install.sh.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).font(.callout)
        } else if !c.micAllowed {
            VStack(alignment: .leading, spacing: 4) {
                Label("Microphone access is off.", systemImage: "mic.slash.fill")
                    .foregroundStyle(.orange).font(.callout)
                Button("Open Privacy Settings") { c.openMicPrivacySettings() }
                    .buttonStyle(.link)
                    .padding(.leading, Self.statusTextInset)
            }
        } else if let error = c.errorText {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        } else if !c.isEnabled {
            // Off is a bypass (Caleb, 15 Dec 2026): say so, in blue, only in this state.
            Label("Off: \(c.activeInputName) passes through unchanged", systemImage: "arrow.right.circle.fill")
                .foregroundStyle(.blue).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        } else if let warning = c.warningText {
            Label(warning, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        } else if c.isPreviewing {
            // Owner's wording, 16 Dec 2026 (1.6.1); the caption sits under it (PanelStatusCaptions).
            statusLine(dot: .secondary, SoloText.readyStatus(mic: c.activeInputName), info: SoloText.readyInfo,
                       truncation: .tail)
        } else if c.isIdle {
            statusLine(dot: Color.secondary.opacity(0.45), "Ready on \(c.activeInputName) · mic off",
                       info: "The mic turns on when an app uses \u{201C}\(SoloText.micName)\u{201D}.\n\n" + SoloText.micHint)
        } else {
            statusLine(dot: SoloStyle.green, SoloText.listeningStatus(apps: c.listeningText, mic: c.activeInputName),
                       info: SoloText.listeningInfo, truncation: .tail)
        }
    }

    /// The calm states: a dot, one line, and an "i" for the rest.
    /// `truncation`: .tail for lines that end with the mic's name, so a long name is what gets
    /// cut ("Raycast and Zoom listening · Wireless mi…"), never who is listening.
    private func statusLine(dot: Color, _ text: String, info: String?,
                            truncation: Text.TruncationMode = .middle) -> some View {
        HStack(spacing: 0) {
            SoloDot(color: dot)
                .frame(width: Self.dotInset, alignment: .leading)
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .truncationMode(truncation)
            if let info {
                InfoButton(text: info, topic: "this status").padding(.leading, 4)
            }
        }
    }
}

// MARK: - Settings window

/// A Settings row's label: symbol in the shared icon column, then the title.
struct SettingsLabel: View {
    let title: String
    let systemImage: String
    init(_ title: String, _ systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }
    var body: some View {
        HStack(spacing: 8) {
            SoloRowIcon(systemName: systemImage)
            Text(title)
        }
    }
}

struct SettingsView<M: SoloModel>: View {
    @ObservedObject var c: M
    /// Renders only: a mic whose delete confirmation shows from the start.
    var confirmingDeleteUID: String? = nil

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    SoloAppIcon(size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(SoloText.fullTitle).font(.headline)
                        Text(SoloText.versionLine(c.versionText))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("About \(SoloText.appName)") { c.showAbout() }
                }
                .padding(.vertical, 2)
            }
            Section {
                Picker(selection: $c.chunkMs) {
                    Text("Lowest (20 ms, more CPU)").tag(20)
                    Text("Balanced (40 ms)").tag(40)
                    Text("Lowest CPU (80 ms)").tag(80)
                } label: {
                    SettingsLabel("Latency", "timer")
                }
                HStack {
                    Slider(value: $c.outputGainDB, in: -12...12, step: 1) {
                        SettingsLabel("Output gain", "speaker.wave.2")
                    }
                    Text("\(Int(c.outputGainDB)) dB")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
                LabeledContent {
                    Text(c.isIdle ? "Idle" : String(format: "%.0f%% of real time", c.cpuLoad * 100))
                        .foregroundStyle(c.cpuLoad > 0.8 ? .orange : .secondary)
                } label: {
                    SettingsLabel("AI load", "cpu")
                }
                Toggle(isOn: $c.launchAtLogin) {
                    SettingsLabel("Launch at login", "power")
                }
            } header: {
                Text("Audio")
            } footer: {
                // Also behind the panel's status "i", which some states don't show.
                Text(SoloText.micHint)
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // In line with the section titles.
                    .padding(.horizontal, 10)
            }
            DictationKeySection(isOn: $c.holdF18, state: c.dictationKeyState,
                                openAccessibilitySettings: c.openAccessibilitySettings)
            VoiceTrainingSection(c: c, confirmingDeleteUID: confirmingDeleteUID)
            ReplaySection(c: c)
            Section {
                HStack {
                    Button("Copy diagnostics") { c.copyDiagnostics() }
                        .help("Copies the setup and the last 400 log lines.")
                    Button("Save diagnostics...") { c.saveDiagnostics() }
                        .help("Saves the setup and the full log as a Markdown file.")
                }
            } header: {
                SectionHeader("Diagnostics",
                              info: "A local record of each dictation: start delay, CPU load, dropouts and problems. "
                                  + "The log holds no audio. Copy the recent part or save the full log to review how things went.")
            }
        }
        .formStyle(.grouped)
        .toggleStyle(SoloSwitchStyle())
        .tint(SoloStyle.green)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A Settings section title with its "i".
struct SectionHeader: View {
    let title: String
    let info: String?
    init(_ title: String, info: String? = nil) {
        self.title = title
        self.info = info
    }
    var body: some View {
        HStack(spacing: 4) {
            Text(title)
            if let info { InfoButton(text: info, topic: title) }
        }
    }
}

/// Settings section for the replay report (Promostrat fork, Caleb 10 Dec 2026):
/// how much dictation audio is collected, and the button that replays it.
struct ReplaySection<M: SoloModel>: View {
    @ObservedObject var c: M

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Dictation audio collected: \(ReplayReportSection.minutesSeconds(c.replayCollectedSeconds)) of 2:00"
                     + (c.replayMicName.isEmpty ? "" : " (\(c.replayMicName))"))
                    .monospacedDigit()
                // Turns Solo green when the 2 minutes are in (ready to replay); grey until then.
                SoloProgressBar(value: Double(c.replayCollectedSeconds), total: Double(RawCaptureStore.seconds))
                    .padding(.vertical, 3)
            }
            if c.replayRunning {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: c.replayProgress)
                    HStack {
                        Text(c.replayLabel).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Cancel") { c.cancelReplayReport() }
                    }
                    Text(SoloText.replayPrivacy)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Button("Create replay report...") { c.chooseFolderAndStartReplayReport() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!c.replayReady)
                    // Privacy stays in sight under the button, not only behind the "i".
                    Text(SoloText.replayPrivacy)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let message = c.replayMessage {
                Text(message).font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Missing models change what the report holds: stays in sight.
            if !c.replayMissingModels.isEmpty {
                Text("Missing, so skipped in the report: " + c.replayMissingModels.joined(separator: ", ") + ".")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            SectionHeader("Replay report", info: info)
        }
        .onAppear { c.refreshReplayModelStatus() }
    }

    private var info: String {
        "Keeps the last 2 minutes of raw dictation audio on this Mac and replays it through "
            + "the app's processing with a few settings, then saves a report, your diagnostics and the "
            + "raw audio to a folder you choose. The audio includes colleagues' voices near you. "
            + "Extra models are optional (get them with scripts/fetch-replay-models.sh)."
            + (c.replayMissingModels.isEmpty ? " All optional models are installed." : "")
    }
}

/// Shared by the replay section and the controller's report messages.
enum ReplayReportSection {
    static func minutesSeconds(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// Asks where to save a replay report; the chosen name becomes a new folder.
@MainActor
enum ReplayReportPanel {
    static func chooseFolder() -> URL? {
        let panel = NSSavePanel()
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HHmm"
        panel.title = "Save Replay Report"
        panel.message = "A folder with this name will hold report.md and raw-audio.wav."
        panel.nameFieldStringValue = "\(SoloText.appName) replay report \(df.string(from: Date()))"
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}

/// Saves a diagnostics report as a Markdown file the user picks.
@MainActor
enum DiagnosticsExport {
    static func save(_ markdown: String, name: String) {
        let panel = NSSavePanel()
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HHmm"
        panel.nameFieldStringValue = "\(SoloText.appName) \(name) \(df.string(from: Date())).md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try markdown.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            Diag.error("couldn't save diagnostics: \(error.localizedDescription)")
        }
    }
}

/// Settings: under each mic, his main training first (how well it recognises him, Retrain… and
/// Delete, or "not trained" with Train…; Caleb, 17 Dec 2026, 1.7.1), then his speaking styles.
/// Lists every trained mic, the mic in use, and a connected mic that still has styles.
struct VoiceTrainingSection<M: SoloModel>: View {
    @ObservedObject var c: M
    /// The mic whose delete confirmation shows (one at a time, in the window: no modal alert).
    @State private var confirmingDeleteUID: String?

    init(c: M, confirmingDeleteUID: String? = nil) {
        self.c = c
        _confirmingDeleteUID = State(initialValue: confirmingDeleteUID)
    }

    private var mics: [VoiceTrainingMics.Mic] {
        VoiceTrainingMics.list(trained: c.voiceSamples.mapValues(\.micName),
                               active: (uid: c.activeInputUID, name: c.activeInputName),
                               connected: c.inputs.map { (uid: $0.uid, name: $0.name) },
                               hasStyles: { uid in c.voiceStyleRows(micUID: uid).contains(where: \.recorded) })
    }

    var body: some View {
        Section("Voice training") {
            if mics.isEmpty {
                Text("No mic is trained yet.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(mics, id: \.uid) { mic in
                let uid = mic.uid
                let rows = c.voiceStyleRows(micUID: uid)
                VStack(alignment: .leading, spacing: 4) {
                    SettingsLabel(mic.name, "mic").bold()
                    MainTrainingPart(micName: mic.name, trained: mic.trained, check: c.voiceChecks[uid],
                                     canRecord: uid == c.activeInputUID, busy: c.isRecording,
                                     last: VoiceTrainingDelete.isLast(uid, trained: Set(c.voiceSamples.keys)),
                                     confirmingDelete: Binding(
                                         get: { confirmingDeleteUID == uid },
                                         set: { confirmingDeleteUID = $0 ? uid : nil }),
                                     train: { c.showTraining(otherVoice: false) },
                                     delete: { c.deleteVoiceSample(micUID: uid) })
                        .padding(.leading, SoloStyle.rowTextInset)
                    // His speaking styles on this mic (1.7.0); kept, unused, while it's untrained.
                    if mic.trained || rows.contains(where: \.recorded) {
                        VoiceStylesPart(rows: rows,
                                        canRecord: uid == c.activeInputUID,
                                        modeUsesThem: c.isolationMode.gateKind == .speaker,
                                        modeTitle: c.isolationMode.title,
                                        problem: c.voiceStylesProblem,
                                        ownerTrained: mic.trained,
                                        delete: { c.deleteVoiceStyle($0, micUID: uid) },
                                        record: { c.showStyleTraining($0) })
                            .padding(.leading, SoloStyle.rowTextInset)
                            .padding(.top, 4)
                    }
                }
            }
            // Other voices to reject on the mic in use (1.5.0).
            OtherVoicesPart(
                micName: c.activeInputName,
                rows: c.activeOtherVoices.map {
                    OtherVoiceRow(id: $0.id, label: $0.label, check: c.otherVoiceChecks[$0.id],
                                  likeness: c.otherVoiceLikeness($0.id), use: c.otherVoiceUse($0.id),
                                  ownerTrained: c.hasVoiceSample)
                },
                modeUsesThem: c.isolationMode.gateKind == .speaker,
                modeTitle: c.isolationMode.title,
                problem: c.otherVoicesProblem,
                rename: { c.renameOtherVoice($0, to: $1) },
                delete: { c.deleteOtherVoice($0) },
                train: { c.showTraining(otherVoice: true) })
        }
    }
}

// MARK: - Voice enrollment window

struct EnrollmentView<M: SoloModel>: View {
    @ObservedObject var c: M
    /// The delete question for this mic's training shows (in the window, 1.7.1).
    @State private var confirmingDelete: Bool

    init(c: M, confirmingDelete: Bool = false) {
        self.c = c
        _confirmingDelete = State(initialValue: confirmingDelete)
    }

    private let script = """
    Read this out loud in your normal voice, as if you were dictating or on a call. \
    If you finish early, keep talking about anything until the bar fills.

    "Okay, so here's where I've got to today. I spent most of the morning going \
    through emails and tidying up the project notes, and I think we're in pretty good \
    shape. There are still a couple of things I want to check before we send anything \
    out, mostly the numbers on the second page and the dates in the plan. If you've got \
    a few minutes later this afternoon, maybe we can go through it together. Otherwise \
    I'll keep going, and I'll send you a quick update before I head home. Oh, and \
    remind me to book the room for Thursday, because last time we ended up in the kitchen."
    """

    var body: some View {
        Group {
            if c.enrollTarget == .otherVoice {
                OtherVoiceEnrollmentContent(
                    micName: c.activeInputName, seconds: Int(AppController.enrollSeconds), label: $c.otherVoiceLabelDraft,
                    inputLevel: c.inputLevel, peakHold: c.inputPeakHold, clipped: c.inputClipped,
                    isRecording: c.isRecording, progress: c.recordProgress, message: c.enrollMessage,
                    atCap: c.activeOtherVoices.count >= OtherVoices.maxPerMic,
                    checking: c.isCheckingOtherVoice,
                    start: { c.startEnrollment() }, cancel: { c.cancelEnrollment() })
            } else {
                // His own voice or one of his speaking styles (1.7.0), chosen at the top.
                VStack(alignment: .leading, spacing: 0) {
                    whatToRecord
                        .padding(.horizontal, 24)
                        .padding(.top, 20)
                    if case let .style(kind) = c.enrollTarget {
                        let row = c.voiceStyleRows(micUID: c.activeInputUID).first { $0.kind == kind }
                        StyleEnrollmentContent(
                            kind: kind, micName: c.activeInputName, seconds: Int(AppController.enrollSeconds),
                            inputLevel: c.inputLevel, peakHold: c.inputPeakHold, clipped: c.inputClipped,
                            isRecording: c.isRecording, progress: c.recordProgress, message: c.enrollMessage,
                            row: row, ownerTrained: c.hasVoiceSample, checking: c.isCheckingStyle,
                            problem: c.voiceStylesProblem,
                            start: { c.startEnrollment() }, cancel: { c.cancelEnrollment() },
                            delete: { c.deleteVoiceStyle(kind, micUID: c.activeInputUID) })
                    } else {
                        ownerBody
                    }
                }
            }
        }
        .tint(SoloStyle.green)
    }

    /// "What to record": My voice (his training, as before), then the six speaking styles, each
    /// with a tick once recorded on this mic (Caleb, 17 Dec 2026). Styles need his own training on
    /// the mic first.
    private var whatToRecord: some View {
        let rows = c.voiceStyleRows(micUID: c.activeInputUID)
        let current: String
        if case let .style(kind) = c.enrollTarget { current = kind.title } else { current = SoloText.myVoice }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(SoloText.whatToRecord).font(.headline)
                Menu {
                    Button { c.chooseWhatToRecord(nil) } label: { tickLabel(SoloText.myVoice, recorded: c.hasVoiceSample) }
                        .accessibilityLabel(SoloText.whatToRecordItem(title: SoloText.myVoice, recorded: c.hasVoiceSample))
                    Divider()
                    ForEach(rows) { row in
                        Button { c.chooseWhatToRecord(row.kind) } label: { tickLabel(row.kind.title, recorded: row.recorded) }
                            .accessibilityLabel(SoloText.whatToRecordItem(title: row.kind.title, recorded: row.recorded))
                            .disabled(!c.hasVoiceSample)
                    }
                } label: {
                    Text(current)
                }
                .fixedSize()
                .disabled(c.isRecording || c.isCheckingStyle || c.isCheckingOtherVoice)
                .help("Record your voice, or a way you sometimes sound so Solo still recognises you.")
                Spacer()
            }
            Text(c.hasVoiceSample
                 ? "Speaking styles on \(c.activeInputName): \(SoloText.stylesRecorded(rows.filter(\.recorded).count))."
                 : "Record your own voice (\(SoloText.myVoice)) first; speaking styles are added on top of it.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func tickLabel(_ title: String, recorded: Bool) -> some View {
        if recorded {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    private var ownerBody: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Teach \(SoloText.appName) your voice").font(.title2).bold()
            Text("It records \(Int(AppController.enrollSeconds)) seconds of you speaking. "
                 + "The sample stays on this Mac and is only used to tell your voice apart from others.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(script)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
                .fixedSize(horizontal: false, vertical: true)

            // Text doesn't read a built-up String as Markdown (the asterisks showed),
            // so the mic name is bolded directly; its own characters stay literal.
            (Text("Recording from ") + Text(c.activeInputName).bold()
                + Text(verbatim: ". Each microphone gets its own training, "
                    + "because the same voice sounds different through each. Do this in a quiet moment, "
                    + "with the mic where it normally sits and nobody else talking."))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if c.hasAnyVoiceSample {
                Text("Trained on: " + c.voiceSamples.values.map(\.micName).sorted().joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                MicLevelRow(label: "Mic", level: c.inputLevel, peakHold: c.inputPeakHold, clipped: c.inputClipped)
                Text("Speak so the peaks land in the green zone. If they stay well left of it, turn the mic gain up; if \"Clipped\" shows, turn it down.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if c.isRecording {
                ProgressView(value: c.recordProgress) {
                    Text("Recording... keep talking")
                }
            }

            if let message = c.enrollMessage {
                Text(message).font(.callout)
            }
            if c.hasVoiceSample && !c.isRecording {
                VoiceCheckView(check: c.voiceChecks[c.activeInputUID])
            }

            if c.hasVoiceSample && !c.isRecording && confirmingDelete {
                DeleteTrainingConfirmation(micName: c.activeInputName,
                                           last: VoiceTrainingDelete.isLast(c.activeInputUID, trained: Set(c.voiceSamples.keys)),
                                           busy: c.isRecording,
                                           cancel: { confirmingDelete = false },
                                           confirm: { confirmingDelete = false; c.deleteVoiceSample(micUID: c.activeInputUID) })
            }

            HStack {
                if c.hasVoiceSample && !c.isRecording {
                    Button("Delete training for this mic", role: .destructive) { confirmingDelete = true }
                        .disabled(confirmingDelete)
                }
                Spacer()
                if c.isRecording {
                    Button("Cancel") { c.cancelEnrollment() }
                } else {
                    Button(c.hasVoiceSample ? "Record again" : "Start recording") { c.startEnrollment() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}

// MARK: - Speaking styles (1.7.0)

/// One speaking style on one mic, as Settings and the training window show it.
struct VoiceStyleRow: Identifiable, Equatable {
    var kind: VoiceStyleKind
    var state: VoiceStyleState
    /// The state in plain words (`VoiceStyleText.settingsLine`; may name a colleague, Settings only).
    var line: String
    var id: String { kind.rawValue }
    var recorded: Bool { state != .notRecorded }

    var color: Color {
        switch state {
        case .inUse: return SoloStyle.green
        case .refused: return .orange
        case .failed: return .red
        case .notRecorded, .checking, .waitingForTraining: return .secondary
        }
    }
}

/// Settings > Voice training, under each mic: "Speaking styles · 4 of 6 recorded", then each
/// style with its state (in use, checking, or off with a plain reason) and a delete (Caleb, 17 Dec
/// 2026). Plain values and actions, so it renders off-screen without the app.
struct VoiceStylesPart: View {
    let rows: [VoiceStyleRow]
    /// This mic is the one in use (styles are recorded through it).
    let canRecord: Bool
    let modeUsesThem: Bool
    let modeTitle: String
    var problem: String? = nil
    /// His main training on this mic exists (1.7.1: after a delete the styles are kept, unused,
    /// and none can be recorded until it's trained again).
    var ownerTrained = true
    let delete: (VoiceStyleKind) -> Void
    let record: (VoiceStyleKind) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text("Speaking styles · \(SoloText.stylesRecorded(rows.filter(\.recorded).count))")
                    .font(.callout).bold()
                InfoButton(text: SoloText.stylesInfo, topic: "speaking styles")
            }
            if let problem {
                Text(problem)
                    .font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !ownerTrained {
                Text("Kept, but not used until My voice is trained on this mic.")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !modeUsesThem && rows.contains(where: \.recorded) {
                Text(SoloText.stylesNotUsedByMode(modeTitle))
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.kind.title)
                        .frame(width: 112, alignment: .leading)
                    Text(row.line)
                        .font(.caption).foregroundStyle(row.color)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if row.recorded {
                        Button("Delete", role: .destructive) { delete(row.kind) }
                            .controlSize(.small)
                            .disabled(problem != nil)
                            .accessibilityLabel("Delete \(row.kind.title)")
                    } else if canRecord && ownerTrained {
                        Button("Record…") { record(row.kind) }
                            .controlSize(.small)
                            .disabled(problem != nil)
                            .accessibilityLabel("Record \(row.kind.title)")
                    }
                }
            }
            if ownerTrained && !canRecord && rows.contains(where: { !$0.recorded }) {
                Text("To record a style, use this mic.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Settings > Voice training, the first item under each mic (Caleb, 17 Dec 2026, 1.7.1): his main
/// training with how well it recognises him, Retrain… (the training window on My voice) and
/// Delete, which asks in the window first and says what happens; or "My voice: not trained" with
/// Train…. Plain values and actions, so it renders off-screen without the app.
struct MainTrainingPart: View {
    let micName: String
    let trained: Bool
    let check: VoiceCheck?
    /// This mic is the one in use (training records through it).
    let canRecord: Bool
    /// A recording is under way: nothing changes meanwhile.
    let busy: Bool
    /// No other mic is trained (deleting turns Only my voice off).
    let last: Bool
    @Binding var confirmingDelete: Bool
    let train: () -> Void
    let delete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(trained ? SoloText.mainTraining : SoloText.mainTrainingMissing)
                    .font(.callout).bold()
                Spacer(minLength: 4)
                if canRecord {
                    Button(trained ? SoloText.retrainButton : SoloText.trainButton, action: train)
                        .controlSize(.small)
                        .disabled(busy)
                        .accessibilityLabel(trained ? "Retrain your voice on \(micName)" : "Train your voice on \(micName)")
                }
                if trained {
                    Button("Delete", role: .destructive) { confirmingDelete = true }
                        .controlSize(.small)
                        .disabled(busy || confirmingDelete)
                        .accessibilityLabel("Delete your voice training on \(micName)")
                }
            }
            if trained {
                VoiceCheckView(check: check)
            }
            if !canRecord {
                Text(SoloText.trainingNeedsThisMic)
                    .font(.caption).foregroundStyle(.secondary)
            }
            if trained && confirmingDelete {
                DeleteTrainingConfirmation(micName: micName, last: last, busy: busy,
                                           cancel: { confirmingDelete = false },
                                           confirm: { confirmingDelete = false; delete() })
            }
        }
    }
}

/// The question before deleting a mic's main training, in the window, not a modal alert: nothing
/// blocks while it shows (Settings and the training window, 1.7.1).
struct DeleteTrainingConfirmation: View {
    let micName: String
    let last: Bool
    let busy: Bool
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(SoloText.deleteMainTrainingQuestion(micName: micName))
                .font(.callout).bold()
                .fixedSize(horizontal: false, vertical: true)
            Text(SoloText.deleteMainTrainingEffect(last: last))
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
                Button(SoloText.deleteMainTrainingConfirm, role: .destructive, action: confirm)
                    .controlSize(.small)
                    .disabled(busy)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.red.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.red.opacity(0.35)))
        .padding(.top, 4)
        .accessibilityElement(children: .contain)
    }
}

/// The training window when it records one of his speaking styles (1.7.0): same 30 s and level
/// meter as his own training, the style's one-line instruction, its state, and re-recording
/// replaces it. Plain values and actions, so it renders off-screen without the app.
struct StyleEnrollmentContent: View {
    let kind: VoiceStyleKind
    let micName: String
    let seconds: Int
    let inputLevel: Float
    let peakHold: Float
    let clipped: Bool
    let isRecording: Bool
    let progress: Double
    let message: String?
    /// This style on the mic in use (nil before the controller knows).
    let row: VoiceStyleRow?
    /// His own voice is trained on this mic (styles are checked against it).
    let ownerTrained: Bool
    /// The recording just made is being checked (a few seconds); nothing is saved yet.
    var checking = false
    var problem: String? = nil
    let start: () -> Void
    let cancel: () -> Void
    let delete: () -> Void

    private let script = """
    "Okay, so here's where I've got to today. I spent most of the morning going through emails \
    and tidying up the project notes, and there are still a couple of things I want to check \
    before we send anything out."
    """

    private var recorded: Bool { row?.recorded ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Record a speaking style: \(kind.title)").font(.title2).bold()
            Text("It records \(seconds) seconds of you talking this way, so Solo still recognises you when you sound like this. "
                 + "The recording stays on this Mac; delete it any time here or in Settings.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "person.wave.2").frame(width: 22).accessibilityHidden(true)
                    Text(kind.instruction).bold()
                }
                Text("Talk about anything for the whole \(seconds) seconds, or read this:")
                    .font(.caption).foregroundStyle(.secondary)
                Text(script).font(.callout).italic()
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))

            VStack(alignment: .leading, spacing: 4) {
                MicLevelRow(label: "Mic", level: inputLevel, peakHold: peakHold, clipped: clipped)
                (Text("Recording from ") + Text(micName).bold()
                    + Text(verbatim: ". Each mic has its own styles. Nobody else talking, please."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if isRecording {
                ProgressView(value: progress) {
                    Text("Recording... keep talking this way")
                }
            }
            if let message {
                Text(message).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // The style's state, unless the message just said it.
            if let row, row.recorded, !isRecording, message == nil {
                (Text("This style: ").font(.callout) + Text(row.line).font(.callout).foregroundColor(row.color))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !ownerTrained {
                Text(SoloText.recordMyVoiceFirst)
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if recorded && !isRecording {
                    Button("Delete this style", role: .destructive, action: delete)
                        .disabled(checking || problem != nil)
                }
                Spacer()
                if isRecording {
                    Button("Cancel", action: cancel)
                } else {
                    Button(recorded ? "Record again" : "Start recording", action: start)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!ownerTrained || checking || problem != nil)
                }
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}

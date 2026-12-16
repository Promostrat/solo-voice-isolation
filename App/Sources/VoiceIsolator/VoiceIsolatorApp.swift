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
    static func show(controller: AppController, otherVoice: Bool = false) {
        if otherVoice { controller.prepareOtherVoiceTraining() } else { controller.prepareOwnerTraining() }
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
    /// pill whose menu holds the ways it works, Off, and Retrain my voice…; on a mic not trained
    /// yet, just a Train my voice button. The untrained-mic warning stays in the status line.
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
                } extra: {
                    Button(SoloText.retrainMyVoice) { c.showTraining(otherVoice: false) }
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
            VoiceTrainingSection(c: c)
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

/// Settings: each trained mic and how well its training recognises him.
struct VoiceTrainingSection<M: SoloModel>: View {
    @ObservedObject var c: M

    var body: some View {
        Section("Voice training") {
            if c.voiceSamples.isEmpty {
                Text("No mic is trained yet. Use Train my voice in the menu.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(c.voiceSamples.sorted { $0.value.micName < $1.value.micName }, id: \.key) { uid, info in
                VStack(alignment: .leading, spacing: 4) {
                    SettingsLabel(info.micName, "mic").bold()
                    VoiceCheckView(check: c.voiceChecks[uid])
                        .padding(.leading, SoloStyle.rowTextInset)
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
                ownerBody
            }
        }
        .tint(SoloStyle.green)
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

            HStack {
                if c.hasVoiceSample && !c.isRecording {
                    Button("Delete training for this mic", role: .destructive) { c.deleteVoiceSample() }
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

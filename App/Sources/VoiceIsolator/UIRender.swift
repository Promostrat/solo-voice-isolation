import AppKit
import SwiftUI

/// Off-screen renders of the real panel, Settings and training views (Solo rebrand), so the look
/// is reviewed as images without running the app:
///
///   VoiceIsolator --render-ui <out-folder> [--icon <app-icon.png>] [--version <x.y.z>]
///
/// Runs instead of the app (checked first thing in the app's init, before the driver ping and
/// before any controller exists) and exits. It can't touch audio, the driver or his data by
/// construction: the views read `RenderModel`, a plain stand-in with fixed values whose actions
/// do nothing; there is no `AppController`, no audio device lookup, no diagnostics log. Nothing
/// is put on screen: each view is drawn into a bitmap from a hosting view inside a window that is
/// never ordered in, and the process's activation policy is set to prohibited first (no Dock
/// icon, no menu bar).
@MainActor
enum UIRender {
    /// nil when the app was launched normally; otherwise the exit code.
    static func runIfAsked(_ args: [String]) -> Int32? {
        guard let flag = args.firstIndex(of: "--render-ui") else { return nil }
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard flag + 1 < args.count else { return fail("--render-ui needs an output folder", 64) }
        let out = URL(fileURLWithPath: args[flag + 1], isDirectory: true)
        var icon: NSImage?
        if let path = value(after: "--icon", in: args) {
            guard let image = NSImage(contentsOfFile: path) else { return fail("couldn't read the --icon file", 66) }
            icon = image
        }
        let version = value(after: "--version", in: args) ?? "?"
        guard (try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)) != nil else {
            return fail("couldn't create the output folder", 73)
        }

        var written = 0
        for dark in [false, true] {
            let suffix = dark ? "dark" : "light"
            for (name, model) in Fixtures.panels(version: version) {
                let view = MenuView(c: model).environment(\.soloAppIcon, icon)
                guard write(view, dark: dark, background: .panel, to: out.appendingPathComponent("panel-\(name)-\(suffix).png")) else {
                    return fail("couldn't render panel-\(name)", 70)
                }
                written += 1
            }
            for (name, model) in Fixtures.settings(version: version) {
                let view = SettingsView(c: model, confirmingDeleteUID: model.confirmingDeleteUID).environment(\.soloAppIcon, icon)
                guard write(view, dark: dark, background: .window, to: out.appendingPathComponent("\(name)-\(suffix).png")) else {
                    return fail("couldn't render \(name)", 70)
                }
                written += 1
            }
            let enrollment = EnrollmentView(c: Fixtures.listening(version: version))
            guard write(enrollment, dark: dark, background: .window, to: out.appendingPathComponent("enrollment-\(suffix).png")) else {
                return fail("couldn't render enrollment", 70)
            }
            // The training window's delete question for his training (1.7.1; his only trained mic).
            let confirm = EnrollmentView(c: Fixtures.listening(version: version), confirmingDelete: true)
            guard write(confirm, dark: dark, background: .window,
                        to: out.appendingPathComponent("enrollment-delete-confirm-\(suffix).png")) else {
                return fail("couldn't render enrollment-delete-confirm", 70)
            }
            written += 1
            // The training window on each of its speaking-style states (1.7.0).
            for (name, model) in Fixtures.styleEnrollments(version: version) {
                guard write(EnrollmentView(c: model), dark: dark, background: .window,
                            to: out.appendingPathComponent("enrollment-\(name)-\(suffix).png")) else {
                    return fail("couldn't render enrollment-\(name)", 70)
                }
                written += 1
            }
            // The panel's own "Only my voice" text, from the listening state (not a copy).
            let info = InfoPopoverText(text: Fixtures.listening(version: version).onlyMyVoiceInfo)
            guard write(info, dark: dark, background: .popover, to: out.appendingPathComponent("info-popover-\(suffix).png")) else {
                return fail("couldn't render the info popover", 70)
            }
            written += 2
        }
        print("rendered \(written) images")
        return 0
    }

    private static func value(after option: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: option), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    private static func fail(_ message: String, _ code: Int32) -> Int32 {
        FileHandle.standardError.write(Data(("render-ui: " + message + "\n").utf8))
        return code
    }

    enum Background { case panel, window, popover }

    /// Draws `view` at 2x into a PNG. The hosting view sits in a borderless window that is
    /// never ordered in (SwiftUI lays out and draws AppKit controls only inside a window).
    private static func write<V: View>(_ view: V, dark: Bool, background: Background, to url: URL) -> Bool {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view)
        host.appearance = appearance
        let size = host.fittingSize
        guard size.width > 0, size.height > 0 else { return false }

        let container: NSView
        switch background {
        case .panel, .popover:
            // The menu bar window's own material (drawn without blur off-screen).
            let fx = NSVisualEffectView()
            fx.material = background == .panel ? .menu : .popover
            fx.state = .active
            fx.blendingMode = .withinWindow
            container = fx
        case .window:
            let plain = NSView()
            plain.wantsLayer = true
            container = plain
        }
        container.appearance = appearance
        container.frame = CGRect(origin: .zero, size: size)
        host.frame = container.bounds
        container.addSubview(host)

        let window = RenderWindow(contentRect: container.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.backgroundColor = background == .window ? .windowBackgroundColor : .clear
        window.contentView = container
        container.layoutSubtreeIfNeeded()
        host.layoutSubtreeIfNeeded()
        // Let SwiftUI finish its first update pass before drawing.
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        container.layoutSubtreeIfNeeded()

        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return false }
        rep.size = size
        if background == .window {
            // A plain view draws no background of its own: paint the window's.
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            appearance?.performAsCurrentDrawingAppearance {
                NSColor.windowBackgroundColor.setFill()
                NSRect(origin: .zero, size: size).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        container.cacheDisplay(in: container.bounds, to: rep)
        window.contentView = nil
        window.close()
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }
}

/// The render's window: never ordered in, but it reports itself key so controls draw as they do
/// in the open panel (an inactive window greys switches and accents).
final class RenderWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var canBecomeKey: Bool { false }
}

/// A plain stand-in for the app's controller, for renders only: fixed values, actions do nothing.
@MainActor
final class RenderModel: SoloModel {
    @Published var isEnabled = true
    @Published var removeNoise = false
    @Published var onlyMyVoice = true
    @Published var isolationMode = IsolationMode.speakerGate
    @Published var selectedInputUID = "render-wireless"
    @Published var chunkMs = 40
    @Published var outputGainDB = 0.0
    @Published var holdF18 = true
    @Published var launchAtLogin = true
    @Published var enrollMessage: String?
    @Published var otherVoiceLabelDraft = "Colleague 1"

    var inputs: [AudioDevice] = []
    var activeInputName = "Wireless microphone"
    var activeInputUID = "render-wireless"
    var driverInstalled = true
    var micAllowed = true
    var errorText: String?
    var warningText: String?
    var isIdle = false
    var isPreviewing = false
    var listeningText = "Raycast listening"
    var dictationKeyState = DictationKeyState.active
    var lastF18Hold: LastHold?
    var recentlyUnfiltered = false
    var inputLevel: Float = 0
    var inputPeakHold: Float = 0
    var inputClipped = false
    var outputLevel: Float = 0
    var voiceMatchReadout: String?
    var cpuLoad = 0.0
    var voiceSamples: [String: VoiceSampleInfo] = [:]
    var voiceChecks: [String: VoiceCheck] = [:]
    var activeOtherVoices: [OtherVoiceInfo] = []
    var otherVoiceChecks: [String: VoiceCheck] = [:]
    var otherVoiceLikenesses: [String: Float] = [:]
    var otherVoiceUses: [String: GateRules.OtherVoiceUse] = [:]
    var otherVoicesProblem: String?
    var isCheckingOtherVoice = false
    var isCheckingStyle = false
    var voiceStylesProblem: String?
    /// Speaking style rows per mic UID; a mic not listed has none recorded.
    var styleRows: [String: [VoiceStyleRow]] = [:]
    var isRecording = false
    var recordProgress = 0.0
    var enrollTarget = EnrollTarget.owner
    var replayCollectedSeconds = 0
    var replayMicName = ""
    var replayRunning = false
    var replayProgress = 0.0
    var replayLabel = ""
    var replayMessage: String?
    var replayMissingModels: [String] = []
    var replayReady: Bool { replayCollectedSeconds >= RawCaptureStore.seconds && !replayRunning }
    var versionText = "?"
    /// Settings renders only: the mic whose delete confirmation shows (1.7.1).
    var confirmingDeleteUID: String?

    var hasVoiceSample: Bool { voiceSamples[activeInputUID] != nil }
    var hasAnyVoiceSample: Bool { !voiceSamples.isEmpty }

    func otherVoiceLikeness(_ id: String) -> Float? { otherVoiceLikenesses[id] }
    func otherVoiceUse(_ id: String) -> GateRules.OtherVoiceUse? { otherVoiceUses[id] }
    func voiceStyleRows(micUID: String) -> [VoiceStyleRow] {
        styleRows[micUID] ?? VoiceStyleKind.allCases.map { VoiceStyleRow(kind: $0, state: .notRecorded, line: "Not recorded") }
    }
    func showStyleTraining(_ kind: VoiceStyleKind) {}
    func chooseWhatToRecord(_ kind: VoiceStyleKind?) {}
    func deleteVoiceStyle(_ kind: VoiceStyleKind, micUID: String) {}

    func openMicPrivacySettings() {}
    func openAccessibilitySettings() {}
    func showTraining(otherVoice: Bool) {}
    func showSettings() {}
    func showAbout() {}
    func renameOtherVoice(_ id: String, to label: String) {}
    func deleteOtherVoice(_ id: String) {}
    func startEnrollment() {}
    func cancelEnrollment() {}
    func deleteVoiceSample(micUID: String) {}
    func refreshReplayModelStatus() {}
    func chooseFolderAndStartReplayReport() {}
    func cancelReplayReport() {}
    func copyDiagnostics() {}
    func saveDiagnostics() {}
}

/// The states drawn for review. Synthetic names only.
@MainActor
enum Fixtures {
    static func level(dB: Float) -> Float { pow(10, dB / 20) }

    static func profile(median: Float, low: Float) -> VoiceProfile {
        VoiceProfile(version: VoiceProfile.currentVersion, sampleKey: "render", embedding: [], referenceWindows: 20,
                     checkWindows: 28, matchMedian: median, matchLow: low, speechSeconds: 26,
                     speechPeakDB: -14, maxPeakDB: -6)
    }

    /// State 1: listening on the wireless mic, speaker gate, noise off, mid meters, voice match
    /// 0.62 (you), gate open, the F18 caption after a held stop.
    static func listening(version: String) -> RenderModel {
        let m = RenderModel()
        m.versionText = version
        m.inputs = [
            AudioDevice(id: 1, uid: "render-wireless", name: "Wireless microphone", inputChannels: 1, outputChannels: 0),
            AudioDevice(id: 2, uid: "render-builtin", name: "MacBook Pro Microphone", inputChannels: 1, outputChannels: 0),
        ]
        m.inputLevel = level(dB: -19)
        m.inputPeakHold = level(dB: -10)
        m.outputLevel = level(dB: -22)
        m.voiceMatchReadout = "Voice match 0.62 · you · gate open"
        m.lastF18Hold = LastHold(ms: 620, outcome: .delivered)
        m.cpuLoad = 0.21
        let trained = Date(timeIntervalSince1970: 1_765_000_000)
        m.voiceSamples = ["render-wireless": VoiceSampleInfo(micName: "Wireless microphone", trainedAt: trained)]
        m.voiceChecks = ["render-wireless": .ready(profile(median: 0.67, low: 0.53))]
        m.activeOtherVoices = [
            OtherVoiceInfo(id: "v1", micKey: "k", label: "Colleague 1", trainedAt: trained),
            OtherVoiceInfo(id: "v2", micKey: "k", label: "Colleague 2", trainedAt: trained),
        ]
        m.otherVoiceChecks = ["v1": .ready(profile(median: 0.66, low: 0.52)), "v2": .ready(profile(median: 0.46, low: 0.31))]
        m.otherVoiceLikenesses = ["v1": 0.38]
        m.otherVoiceUses = ["v1": .usable, "v2": .poorQuality]
        m.replayCollectedSeconds = 74
        m.replayMicName = "Wireless microphone"
        m.styleRows["render-wireless"] = styleRows([
            .mumbling: .inUse, .chewing: .checking, .tired: .refused(.notYou(0.38)), .drinking: .refused(.givesCredit("v1", 0.04)),
        ], labels: ["v1": "Colleague 1"])
        return m
    }

    /// Rows for all six kinds: the given states, the rest not recorded. Lines from the app's own
    /// wording (VoiceStyleText).
    static func styleRows(_ states: [VoiceStyleKind: VoiceStyleState], labels: [String: String] = [:]) -> [VoiceStyleRow] {
        VoiceStyleKind.allCases.map { k in
            let st = states[k] ?? .notRecorded
            return VoiceStyleRow(kind: k, state: st, line: VoiceStyleText.settingsLine(st, colleagueLabel: { labels[$0] }))
        }
    }

    /// The training window's speaking-style states (1.7.0), on the trained wireless mic unless said.
    static func styleEnrollments(version: String) -> [(String, RenderModel)] {
        func make(_ kind: VoiceStyleKind, _ tweak: (RenderModel) -> Void) -> RenderModel {
            let m = listening(version: version)
            m.enrollTarget = .style(kind)
            m.inputLevel = level(dB: -24)
            m.inputPeakHold = level(dB: -14)
            tweak(m)
            return m
        }
        return [
            // Dictating isn't recorded on this mic: Start recording, no Delete.
            ("style-new", make(.dictating) { _ in }),
            ("style-recording", make(.dictating) { m in m.isRecording = true; m.recordProgress = 0.4 }),
            ("style-checking", make(.chewing) { m in
                m.isCheckingStyle = true; m.enrollMessage = "Checking the recording (a few seconds)..." }),
            ("style-in-use", make(.mumbling) { m in m.enrollMessage = "Done. Mumbling is now used on Wireless microphone." }),
            ("style-refused", make(.drinking) { m in
                m.enrollMessage = "Saved Drinking. Not used: too close to Colleague 1." }),
            ("style-untrained", make(.tired) { m in
                m.selectedInputUID = "render-builtin"; m.activeInputUID = "render-builtin"
                m.activeInputName = "MacBook Pro Microphone" }),
        ]
    }

    /// State 2: the mic in use isn't trained (red warning), and the Mac too busy to filter.
    static func problem(version: String) -> RenderModel {
        let m = listening(version: version)
        m.selectedInputUID = "render-builtin"
        m.activeInputUID = "render-builtin"
        m.activeInputName = "MacBook Pro Microphone"
        m.voiceMatchReadout = "Voice match: listening… · gate closed"
        m.warningText = "\"Only my voice\" is on, but your voice isn't trained on MacBook Pro Microphone. "
            + "Other voices are NOT being removed. Use Train my voice."
        m.dictationKeyState = .needsPermission
        m.lastF18Hold = nil
        m.activeOtherVoices = []
        m.voiceStylesProblem = SoloText.stylesListUnreadable
        return m
    }

    /// The raw mic standing in for late processing (orange caption), else listening.
    static func busy(version: String) -> RenderModel {
        let m = listening(version: version)
        m.recentlyUnfiltered = true
        m.voiceMatchReadout = "Voice match 0.41 · closer to Colleague 1 · gate closed"
        return m
    }

    /// State 3: switched off (blue bypass line).
    static func off(version: String) -> RenderModel {
        let m = listening(version: version)
        m.isEnabled = false
        m.inputLevel = 0
        m.inputPeakHold = 0
        m.outputLevel = 0
        m.voiceMatchReadout = nil
        return m
    }

    /// Idle: no app is listening, the mic is closed.
    static func idle(version: String) -> RenderModel {
        let m = off(version: version)
        m.isEnabled = true
        m.isIdle = true
        return m
    }

    /// Ready (1.6.1): the panel opened the mic for its meters; filtered, but no app reads Solo.
    static func ready(version: String) -> RenderModel {
        let m = listening(version: version)
        m.isPreviewing = true
        m.listeningText = "Listening"
        m.inputLevel = level(dB: -31)
        m.inputPeakHold = level(dB: -24)
        m.outputLevel = level(dB: -40)
        m.voiceMatchReadout = "Voice match: listening… · gate closed"
        return m
    }

    /// Two apps read Solo's mic at once (1.6.1).
    static func twoApps(version: String) -> RenderModel {
        let m = listening(version: version)
        m.listeningText = "Raycast and Zoom listening"
        return m
    }

    /// "Only my voice" set to Off on a trained mic: the pill reads Off, no gate readout.
    static func onlyMyVoiceOff(version: String) -> RenderModel {
        let m = listening(version: version)
        m.onlyMyVoice = false
        m.voiceMatchReadout = nil
        return m
    }

    /// A mic not trained yet with "Only my voice" off: no warning, the row shows Train my voice.
    static func untrainedOff(version: String) -> RenderModel {
        let m = problem(version: version)
        m.onlyMyVoice = false
        m.warningText = nil
        m.voiceMatchReadout = nil
        m.dictationKeyState = .active
        return m
    }

    /// A colleague with a 40-character name (the longest a label can be) in the readout.
    static func longName(version: String) -> RenderModel {
        let m = busy(version: version)
        let label = "Colleague from the third floor team room"
        m.activeOtherVoices[0].label = label
        m.voiceMatchReadout = "Voice match 0.41 · closer to \(label) · gate closed"
        return m
    }

    /// The chosen mic is unplugged: Solo uses the wireless mic meanwhile, and the pill says
    /// the chosen one isn't connected.
    static func unplugged(version: String) -> RenderModel {
        let m = listening(version: version)
        m.selectedInputUID = "render-usb"
        m.voiceSamples["render-usb"] = VoiceSampleInfo(micName: "USB studio microphone",
                                                       trainedAt: Date(timeIntervalSince1970: 1_765_000_000))
        return m
    }

    static func panels(version: String) -> [(String, RenderModel)] {
        [("listening", listening(version: version)), ("problem", problem(version: version)),
         ("busy", busy(version: version)), ("off", off(version: version)), ("idle", idle(version: version)),
         ("only-my-voice-off", onlyMyVoiceOff(version: version)), ("untrained-off", untrainedOff(version: version)),
         ("long-name", longName(version: version)), ("unplugged", unplugged(version: version)),
         ("ready", ready(version: version)), ("two-apps", twoApps(version: version)),
         ("training-deleted", trainingDeleted(version: version))]
    }

    /// Settings as normal, and with its problem states (F18 needs Accessibility, a missing
    /// replay model, other voices not usable on an untrained mic).
    static func settings(version: String) -> [(String, RenderModel)] {
        let p = problem(version: version)
        p.replayMissingModels = ["noise model for the report"]
        // The full 2 minutes (the bar turns green) on the built-in mic.
        p.replayCollectedSeconds = RawCaptureStore.seconds
        p.replayMicName = "MacBook Pro Microphone"
        p.activeOtherVoices = [OtherVoiceInfo(id: "v1", micKey: "k", label: "Colleague 1", trainedAt: Date(timeIntervalSince1970: 1_765_000_000))]
        p.otherVoiceUses = ["v1": .noOwnerVoice]
        p.isolationMode = .levelGate
        // Main training in Settings (Caleb, 17 Dec 2026, 1.7.1): the delete confirmation in the
        // window, and a mic whose training was deleted with its styles kept but unused.
        let confirm = listening(version: version)
        confirm.confirmingDeleteUID = "render-wireless"
        // Not the last trained mic: the question without "Only my voice turns off".
        let confirmOther = unplugged(version: version)
        confirmOther.confirmingDeleteUID = "render-wireless"
        return [("settings", listening(version: version)), ("settings-problem", p),
                ("settings-delete-confirm", confirm), ("settings-delete-confirm-other-mic-trained", confirmOther),
                ("settings-training-deleted", trainingDeleted(version: version))]
    }

    /// His only training (the wireless mic, in use) just deleted in Settings (1.7.1): Only my voice
    /// off, the panel row back to Train my voice, two styles kept but unused.
    static func trainingDeleted(version: String) -> RenderModel {
        let m = listening(version: version)
        m.voiceSamples = [:]
        m.voiceChecks = [:]
        m.onlyMyVoice = false
        m.voiceMatchReadout = nil
        m.otherVoiceUses = ["v1": .noOwnerVoice, "v2": .noOwnerVoice]
        m.styleRows["render-wireless"] = styleRows([.mumbling: .waitingForTraining, .tired: .waitingForTraining])
        return m
    }
}

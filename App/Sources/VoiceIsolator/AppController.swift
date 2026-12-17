import AppKit
import AVFoundation
import Combine
import CoreAudio
import Foundation
import OSLog
import ServiceManagement
import SwiftUI

/// App state, settings and the glue between the UI and the audio pipeline.
@MainActor
final class AppController: ObservableObject {
    // Settings (persisted).
    @Published var isEnabled: Bool { didSet { save(); pushOptions() } }
    @Published var removeNoise: Bool { didSet { save(); pushOptions() } }
    @Published var onlyMyVoice: Bool { didSet { save(); pushOptions() } }
    /// How "Only my voice" works (Promostrat fork, 10 Dec 2026). Default: the voice filter,
    /// until the replay report shows a gate does better on his real audio.
    @Published var isolationMode: IsolationMode { didSet { save(); pushOptions() } }
    @Published var chunkMs: Int { didSet { save(); pushOptions() } }
    @Published var outputGainDB: Double { didSet { save(); pushOptions() } }
    @Published var selectedInputUID: String { didSet { save(); restart() } }
    /// F18 tail-saver (Caleb, 15 Dec 2026, 1.4.0): hold the F18 that stops dictation until the
    /// audio up to the press has reached the dictating app. Default on. Turning it off clears a
    /// "Raycast didn't respond" trip, so off and on retries (1.6.3).
    @Published var holdF18: Bool {
        didSet {
            keyHoldNotResponding = DictationKeyState.notRespondingAfterSetting(on: holdF18, was: keyHoldNotResponding)
            save()
            updateKeyTap(promptIfNeeded: holdF18 && !oldValue, reason: "setting changed")
        }
    }
    /// What the F18 setting is doing now (Settings and the panel show it).
    @Published private(set) var dictationKeyState: DictationKeyState = .off
    /// The last held stop this app session (the panel's F18 caption, 1.4.1).
    @Published private(set) var lastF18Hold: LastHold?
    /// The raw mic stood in for late processing within the last `BusyCaption.seconds` of this
    /// session (the panel's orange "Mac busy" caption, 1.4.1).
    @Published private(set) var recentlyUnfiltered = false
    private var lastUnfilteredAt: TimeInterval?

    // Live state.
    @Published private(set) var inputs: [AudioDevice] = []
    @Published private(set) var activeInputName = ""
    @Published private(set) var driverInstalled = false {
        didSet { if driverInstalled != oldValue { Diag.note("driver found: \(driverInstalled)") } }
    }
    @Published private(set) var micAllowed = true
    @Published private(set) var modelsFound = true
    @Published private(set) var errorText: String? {
        didSet {
            if errorText != oldValue { Diag.note("status error: \(errorText ?? "none")") }
            menuBar.update(menuBarIcon)
        }
    }
    /// Problems that mean "Only my voice" isn't protecting you right now: the voice
    /// filter not filtering, processing falling behind, or no voice training for
    /// the mic in use. Recomputed live, so it clears itself. (Promostrat fork.)
    @Published private(set) var warningText: String? {
        didSet { if warningText != oldValue { Diag.note("status warning: \(warningText ?? "none")") } }
    }
    private var peakHoldUntil = Date.distantPast
    private var clipUntil = Date.distantPast
    /// This session's highest mic peak and how many meter ticks clipped (session summary).
    private var sessionMaxPeak: Float = 0
    private var sessionClipTicks = 0
    private var readoutTicks = 0
    /// Serial queue for reading trainings from disk for their checks (off the main thread).
    private let voiceCheckQueue = DispatchQueue(label: "VoiceIsolator.VoiceCheck", qos: .utility)
    private var lastOverflows: UInt32 = 0
    private var behindTicks = 0
    private var logTicks = 0
    private var lastLoggedUnderruns: UInt32 = 0
    private var lastLoggedOverflows: UInt32 = 0
    private var lastUnfilteredFrames: UInt64 = 0
    /// Rate-limited log lines for audio passed unfiltered because processing was late.
    private var unfilteredNotes = UnfilteredNotes()
    /// Loaded models are dropped after this long unused (Caleb, 10 Dec 2026).
    static let modelIdleTimeout: TimeInterval = 60 * 60
    private var modelIdleWork: DispatchWorkItem?
    @Published private(set) var inputLevel: Float = 0
    /// Highest recent mic peak: holds `peakHoldSeconds`, then falls (meter marker).
    @Published private(set) var inputPeakHold: Float = 0
    /// The mic's true sample peak reached `clipLevel` within the last `clipShowSeconds`.
    @Published private(set) var inputClipped = false
    /// Gate modes, while audio runs: the live "sounds like you" line; nil otherwise.
    @Published private(set) var voiceMatchReadout: String?
    @Published private(set) var outputLevel: Float = 0
    @Published private(set) var cpuLoad: Double = 0
    /// Voice training per microphone (Caleb, 10 Dec 2026): a collar mic and the
    /// built-in mic make the same voice sound different, so each gets its own.
    @Published private(set) var voiceSamples: [String: VoiceSampleInfo] = [:]
    @Published private(set) var activeInputUID = ""
    /// How well each mic's training recognises him (keyed by mic UID, in memory only).
    @Published private(set) var voiceChecks: [String: VoiceCheck] = [:]
    /// Fingerprint of each mic's stored training, so a check that finishes after the
    /// training was deleted or replaced changes nothing.
    private var trainingKeys: [String: String] = [:]
    /// Other voices to reject (1.5.0), every mic's, in training order; the panel and Settings
    /// show the mic in use (`activeOtherVoices`). Labels stay on this Mac and never go in logs.
    @Published private(set) var otherVoices: [OtherVoiceInfo] = []
    /// How well each other voice's training recognises them (keyed by its id, in memory only).
    @Published private(set) var otherVoiceChecks: [String: VoiceCheck] = [:]
    private let otherVoiceStore = OtherVoiceStore(directory: Diag.directory)
    /// The other voices' list exists but can't be read: nothing is changed (Settings says so).
    @Published private(set) var otherVoiceIndexUnreadable = false
    /// An other-voice import held the folder at launch: other voices wait (up to 30 s), and are
    /// off for this session if it's still running then (review round 2, m2).
    @Published private(set) var otherVoicesWaitingForImport = false
    @Published private(set) var otherVoicesBlockedByImport = false
    /// Why other voices can't be used or changed right now (Settings shows it), or nil.
    var otherVoicesProblem: String? {
        if otherVoicesWaitingForImport {
            return "An other-voice import is running, so other voices aren't used yet (waiting up to 30 seconds)."
        }
        if otherVoicesBlockedByImport {
            return "An other-voice import was still running 30 seconds after the app started, so other voices aren't used "
                + "this session. Quit and reopen the app once the import has finished."
        }
        if otherVoiceIndexUnreadable {
            return "The list of other voices on this Mac can't be read, so none are used and nothing can be added or deleted here. "
                + "Quit the app and remove other-voices.json and other-voice-* from the app's folder to start again."
        }
        return nil
    }
    static let importWaitSeconds: TimeInterval = 30
    /// A colleague's recording is being checked before it is saved (training window).
    @Published private(set) var isCheckingOtherVoice = false
    /// His speaking styles (1.7.0), every mic's, in the kinds' order per mic; Settings and the
    /// training window show the mic in use. Loaded with the other voices (same folder, same import lock).
    @Published private(set) var voiceStyles: [VoiceStyleInfo] = []
    /// Each style's own check (its voice profile), keyed by its id (mic hash and kind), in memory only.
    @Published private(set) var voiceStyleChecks: [String: VoiceCheck] = [:]
    private let voiceStyleStore = VoiceStyleStore(directory: Diag.directory)
    /// The styles' list exists but can't be read: none are used or changed (Settings says so).
    @Published private(set) var voiceStyleIndexUnreadable = false
    /// A style just recorded is being checked before it is saved (training window).
    @Published private(set) var isCheckingStyle = false
    /// This session's wins per style (the session-ended line), following the gate's style slots.
    private var styleTally: StyleWinTally?
    /// Held (shared) while the app runs, so the command-line import refuses (review M1).
    private var appLockFD: Int32?
    /// The other voices trained on the mic in use.
    var activeOtherVoices: [OtherVoiceInfo] {
        let key = OtherVoiceStore.micKey(activeInputUID)
        return otherVoices.filter { $0.micKey == key }
    }
    /// Trained on the mic in use right now.
    var hasVoiceSample: Bool { voiceSamples[activeInputUID] != nil }
    var hasAnyVoiceSample: Bool { !voiceSamples.isEmpty }
    private var startupChecked = false
    /// True while no call app is using the virtual mic: the real mic is closed.
    @Published private(set) var isIdle = false
    /// The mic is open only so the panel or Settings can show levels (no app listens).
    @Published private(set) var isPreviewing = false
    /// Who reads Solo's mic, for the green status: "Raycast listening" (ListeningApps, 1.6.1).
    @Published private(set) var listeningText = "Listening"

    // Enrollment.
    @Published private(set) var isRecording = false
    @Published private(set) var recordProgress: Double = 0
    @Published var enrollMessage: String?
    /// Whose voice the training window records: his (as before) or an other voice (1.5.0).
    @Published private(set) var enrollTarget: EnrollTarget = .owner
    /// The label for the other voice about to be recorded (he can change it first).
    @Published var otherVoiceLabelDraft = ""
    /// What the recording in progress is for (fixed when it starts).
    private var recordingTarget: EnrollTarget = .owner

    // Replay report (Promostrat fork, Caleb 10 Dec 2026). Changes only when a
    // session ends or a report runs, so an idle app never redraws for these.
    /// Whole seconds of raw dictation audio collected (0...120).
    @Published private(set) var replayCollectedSeconds = 0
    /// The mic the collected audio came from.
    @Published private(set) var replayMicName = ""
    @Published private(set) var replayRunning = false
    @Published private(set) var replayProgress: Double = 0
    @Published private(set) var replayLabel = ""
    /// Result of the last run (saved, cancelled or what went wrong).
    @Published private(set) var replayMessage: String?
    /// Optional replay models that aren't installed, in plain words.
    @Published private(set) var replayMissingModels: [String] = []
    var replayReady: Bool { replayCollectedSeconds >= RawCaptureStore.seconds && !replayRunning }
    private var replayCancel: ReplayCancelFlag?
    private let rawStore = RawCaptureStore.shared
    private var terminateObserver: NSObjectProtocol?

    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled {
        didSet { if !syncingLoginItem { setLaunchAtLogin(launchAtLogin) } }
    }

    /// 30 s (was 12): more windows for his voice reference and its quality check
    /// (Caleb, 10 Dec 2026).
    static let enrollSeconds = 30.0

    private let pipeline = AudioPipeline()
    private let models = ModelFiles.inBundle()
    private var voiceSample: [Float]?
    private var watcher: AudioDeviceWatcher?
    private var meterTimer: Timer?
    private var restartWork: DispatchWorkItem?
    private var usageWatcher: VirtualMicUsageWatcher?
    private var usageWatcherDevice: AudioDeviceID = 0
    private var enrollmentWindowOpen = false
    /// The panel and Settings showing levels (Caleb, 15 Dec 2026), with the close delay.
    private var previewHold = PreviewHold()
    private var previewCloseWork: DispatchWorkItem?
    /// An app listened at some point in the running session (else it was preview only).
    private var sessionHadListener = false
    /// The session was opened by an F18 start (warm-up) rather than the panel or Settings.
    private var sessionPrewarmed = false
    private let defaults = UserDefaults.standard

    // F18 tail-saver (1.4.0).
    private var keyTap: DictationKeyTap?
    /// The mic is open ahead of dictation after an F18 start, for `MicDemand.prewarmSeconds`.
    private var prewarmOn = false
    private var prewarmWork: DispatchWorkItem?
    /// Raycast's dictation indicator: whether a press is a stop (1.4.2).
    private let hudWatcher = RaycastHUDWatcher()
    /// An app reads the virtual mic (the indicator is watched only then).
    private var virtualMicRead = false
    private var accessibilityObserver: NSObjectProtocol?
    /// A held F18 didn't stop the dictating app this session (review I2; its indicator stayed up
    /// for the whole watch window, 1.6.3): F18 passes straight through until the setting is
    /// turned off and on (a fresh tap, fresh rules) or the app is restarted.
    private var keyHoldNotResponding = false

    /// Separate tiny model for the menu bar icon, so the status item only
    /// redraws when the icon itself changes (not on every meter tick).
    let menuBar = MenuBarIconModel()

    /// The usual icon, drawn red when something needs attention (Caleb: a red
    /// version of the regular icon, so it's clear which app it is).
    /// Always the same icon (Caleb, 10 Dec 2026: icon changes "kill me"), drawn
    /// red when something needs attention.
    var menuBarIcon: MenuBarIconState {
        let alert = isEnabled && startupChecked && (errorText != nil || warningText != nil || !driverInstalled)
        return MenuBarIconState(name: "waveform.circle", alert: alert)
    }

    init() {
        let defaults = UserDefaults.standard
        defaults.register(defaults: [
            "isEnabled": true, "removeNoise": true, "onlyMyVoice": false,
            "chunkMs": 40, "outputGainDB": 0.0, "selectedInputUID": "",
            "isolationMode": IsolationMode.speakerGate.rawValue, // default since 10 Dec 2026: best on the synthetic replay
            "holdF18": true,
        ])
        isEnabled = defaults.bool(forKey: "isEnabled")
        removeNoise = defaults.bool(forKey: "removeNoise")
        onlyMyVoice = defaults.bool(forKey: "onlyMyVoice")
        isolationMode = IsolationMode(rawValue: defaults.string(forKey: "isolationMode") ?? "") ?? .speakerGate
        chunkMs = defaults.integer(forKey: "chunkMs")
        outputGainDB = defaults.double(forKey: "outputGainDB")
        selectedInputUID = defaults.string(forKey: "selectedInputUID") ?? ""
        holdF18 = defaults.bool(forKey: "holdF18")

        modelsFound = models != nil
        VoiceSampleStore.migrateLegacy(toMic: selectedInputUID.isEmpty
            ? AudioDevices.resolveInput(uid: "") : AudioDevices.inputs().first { $0.uid == selectedInputUID })
        voiceSamples = VoiceSampleStore.all()
        Diag.note("app \(Self.appVersion) launched; voice trained on: \(voiceSamples.values.map(\.micName).sorted().joined(separator: ", ").ifEmpty("no mics"))")
        checkVoiceTrainings()
        startOtherVoices()

        applyRawCaptureInfo(rawStore.info())
        // Keep the current session's audio when the app quits mid-dictation.
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveRawAudioBeforeQuit() }
        }

        watcher = AudioDeviceWatcher { [weak self] in
            Task { @MainActor in self?.devicesChanged() }
        }
        // The meter timer runs only while audio runs (startMeters/stopMeters): App Nap is off
        // app-wide for the driver heartbeat, so an always-on 15 Hz timer would wake the
        // idle app forever. Status and the icon update from events (refreshStatus).

        ModelCache.recordBaselineThreads()
        preloadModels()
        scheduleModelIdleDrop()
        Task { await requestMicAccess() }

        // Accessibility granted or removed in System Settings: start or stop the F18 tap.
        // (macOS announces changes to the list; the new state can land a moment later.)
        accessibilityObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            for delay in [0.3, 1.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    MainActor.assumeIsolated { self?.updateKeyTap(promptIfNeeded: false, reason: "macOS announced an Accessibility change") }
                }
            }
        }
        updateKeyTap(promptIfNeeded: holdF18, reason: "launch")
        moveLoginItemIfRelocated()
    }

    /// Loads the models now, so the first dictation doesn't wait ~1 s for them.
    /// Restarts the one-hour countdown to unloading the models.
    private func scheduleModelIdleDrop() {
        modelIdleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, !self.pipeline.isRunning else { return }
                self.pipeline.modelCache.purge()
            }
        }
        modelIdleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.modelIdleTimeout, execute: work)
    }

    /// Preloads only what the chosen setup needs (and, for the gates, his voice on this mic).
    private func preloadModels() {
        let isolating = isEnabled && onlyMyVoice && hasAnyVoiceSample
        pipeline.modelCache.preload(
            models: models,
            noise: isEnabled && removeNoise,
            voice: isolating && isolationMode.usesVoiceFilter,
            gate: isolating && isolationMode.gateKind != nil,
            speaker: isolationMode.gateKind == .speaker,
            voiceSample: voiceSample)
    }

    // MARK: - Mic permission

    private func requestMicAccess() async {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            micAllowed = true
        case .notDetermined:
            micAllowed = await AVCaptureDevice.requestAccess(for: .audio)
        default:
            micAllowed = false
        }
        restart()
    }

    func openMicPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Pipeline

    private var currentOptions: ProcessingOptions {
        ProcessingOptions(
            enabled: isEnabled,
            removeNoise: removeNoise,
            onlyMyVoice: onlyMyVoice && voiceSample != nil,
            isolation: isolationMode,
            chunkMs: chunkMs,
            outputGainDB: Float(outputGainDB))
    }

    private func pushOptions() {
        pipeline.processor?.update(options: currentOptions)
        if !pipeline.isRunning { preloadModels() }
        refreshStatus()
    }

    private func devicesChanged() {
        // Coalesce the bursts of notifications CoreAudio sends.
        restartWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.restartIfNeeded() }
        }
        restartWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func restartIfNeeded() {
        inputs = AudioDevices.inputs()
        let wanted = AudioDevices.resolveInput(uid: selectedInputUID)
        let virtualMic = AudioDevices.virtualMic()
        let virtualPresent = virtualMic != nil
        // 1.6.2 review m3: the virtual mic can come back with a new ID inside the 0.3 s
        // coalescing window; follow it, or its listeners stay on the dead ID (free if unchanged).
        if let virtualMic { watchUsage(of: virtualMic.id) }
        let inputChanged = pipeline.isRunning && wanted?.id != pipeline.inputDevice?.id
        if inputChanged || virtualPresent != driverInstalled || (!pipeline.isRunning && micNeeded()) {
            restart()
        }
    }

    func restart() {
        defer {
            startupChecked = true
            refreshStatus()
        }
        inputs = AudioDevices.inputs()
        guard let virtualMic = AudioDevices.virtualMic() else {
            stopAudio(reason: "virtual mic driver missing")
            // When the virtual mic comes back it may have the same ID: drop the old
            // watcher so watchUsage registers afresh.
            usageWatcher = nil
            usageWatcherDevice = 0
            setVirtualMicRead(false)
            driverInstalled = false
            errorText = PipelineError.noVirtualMic.localizedDescription
            Diag.error("not starting: virtual mic driver not found")
            return
        }
        driverInstalled = true
        watchUsage(of: virtualMic.id)

        guard micAllowed else {
            stopAudio(reason: "microphone permission off")
            errorText = "Microphone access is off for Solo."
            Diag.error("not starting: microphone permission is off")
            return
        }
        guard let input = AudioDevices.resolveInput(uid: selectedInputUID) else {
            stopAudio(reason: "no microphone")
            errorText = PipelineError.noMicrophone.localizedDescription
            Diag.error("not starting: no microphone found")
            return
        }

        // Falling back to another mic is fine (Caleb, 10 Dec 2026); it only
        // matters if your voice isn't trained on that mic (see tickMeters).
        if input.uid != activeInputUID {
            let fallback = !selectedInputUID.isEmpty && input.uid != selectedInputUID
            Diag.note("mic: \(input.name)\(fallback ? " (chosen mic not connected)" : ""); voice trained on it: \(voiceSamples[input.uid] != nil ? "yes" : "no")")
        }
        activeInputName = input.name
        activeInputUID = input.uid
        voiceSample = voiceSamples[input.uid] != nil ? VoiceSampleStore.load(micUID: input.uid) : nil

        // Keep the real microphone closed until a call app listens to the
        // virtual mic (or the voice training window, the panel or Settings needs it).
        let demand = micDemand(virtualMic: virtualMic.id)
        setVirtualMicRead(demand.appListening)
        guard demand.micNeeded else {
            stopAudio(reason: "no app using the virtual mic")
            isIdle = true
            isPreviewing = false
            errorText = models == nil ? "AI models are missing from the app bundle." : nil
            // Now the mic is known, the gates can prepare his voice for it.
            preloadModels()
            return
        }
        isIdle = false

        do {
            stopAudio(reason: "restarting")
            modelIdleWork?.cancel()
            let gateVoices = gateVoiceRefs()
            try pipeline.start(input: input, output: virtualMic, models: models,
                               options: currentOptions, voiceSample: voiceSample,
                               otherVoices: gateVoices.others, ownerStyles: gateVoices.styles,
                               collectsDictation: demand.collectsDictation)
            styleTally = StyleWinTally(slots: gateVoices.styles.compactMap { VoiceStyleKind(rawValue: $0.id) })
            sessionHadListener = demand.appListening
            sessionPrewarmed = demand.prewarm && !demand.appListening && !demand.previewOpen && !demand.enrollmentWindowOpen
            lastLoggedUsers = .none // log the listener count afresh at each session start
            setIfChanged(\.isPreviewing, demand.previewOnly)
            startMeters()
            errorText = models == nil ? "AI models are missing from the app bundle." : nil
            let margin = keyTap != nil ? pipeline.deliverySession.marginSamples.map { ", F18 delivery margin \($0 * 1000 / Processor.rate) ms" } ?? "" : ""
            Diag.note("audio started on \(input.name)\(sessionPrewarmed ? " (F18 start: mic opened ahead of dictation)" : ""): only my voice \(currentOptions.onlyMyVoice ? isolationMode.title : "off"), noise filter \(removeNoise ? "on" : "off"), \(chunkMs) ms, gain \(Int(outputGainDB)) dB\(margin)")
        } catch {
            errorText = error.localizedDescription
            Diag.error("audio failed to start: \(error.localizedDescription)")
        }
    }

    /// Stops audio, logging a one-line summary of the session that just ended.
    private func stopAudio(reason: String) {
        guard pipeline.isRunning else { return }
        if let s = pipeline.processor?.currentStats() {
            let seconds = Double(s.chunks * chunkMs) / 1000
            let avg = s.chunks > 0 ? Int(s.loadSum / Double(s.chunks) * 100) : 0
            let isolating = currentOptions.onlyMyVoice
            let mode = isolating ? isolationMode.title + (s.voiceFilterDown ? " DOWN" : "") : "off"
            let gate = isolating ? s.gateOpenFraction.map { ", gate open \(Int(($0 * 100).rounded()))%" } ?? "" : ""
            let peak = sessionMaxPeak > 0 ? String(format: "%.1f dBFS", 20 * log10(sessionMaxPeak)) : "silent"
            let clip = sessionClipTicks > 0 ? "yes (\(String(format: "%.1f", Double(sessionClipTicks) / MicMeter.ticksPerSecond)) s)" : "no"
            let kind = sessionHadListener ? ""
                : sessionPrewarmed ? ", F18 warm-up only: no app listened, audio not kept for the replay report"
                : ", preview only: no app listened, audio not kept for the replay report"
            Diag.note("session ended (\(reason)\(kind)): \(String(format: "%.1f", seconds)) s on \(activeInputName), first audio after \(s.firstAudioMs.map { "\($0) ms" } ?? "never"), load avg \(avg)% worst \(Int(s.maxChunkLoad * 100))%, slow chunks \(s.slowChunks), dropouts \(pipeline.underruns), \(UnfilteredNotes.summary(frames: pipeline.unfilteredFrames))\(UnfilteredNotes.extras(startupFrames: s.startupUnfilteredFrames, switchFrames: s.switchUnfilteredFrames, skips: s.backlogSkips)), overflows \(pipeline.overflows), only my voice \(mode)\(gate)\(Self.otherVoiceSummary(s))\(VoiceMatchSummary.line(histogram: s.matchHistogram, wins: styleTally?.totals(cumulative: s.styleWins) ?? MatchWins())), mic peak \(peak), clipped \(clip)")
        }
        styleTally = nil
        sessionMaxPeak = 0
        sessionClipTicks = 0
        sessionHadListener = false
        sessionPrewarmed = false
        setIfChanged(\.isPreviewing, false)
        let processor = pipeline.processor
        let mic = pipeline.inputDevice
        pipeline.stop()
        // Holds only the stretches when an app listened (the processor's collect flag),
        // so a preview-only session hands over nothing.
        if let processor, let mic {
            collectRawAudio(processor.takeRawAudio(), mic: mic)
        }
        stopMeters()
        scheduleModelIdleDrop()
        refreshStatus()
    }

    /// The 15 Hz meter timer, only while audio runs.
    private func startMeters() {
        guard meterTimer == nil else { return }
        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / MicMeter.ticksPerSecond, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickMeters() }
        }
    }

    /// Stops the timer and sets the meters to rest, so nothing redraws while idle.
    private func stopMeters() {
        meterTimer?.invalidate()
        meterTimer = nil
        setIfChanged(\.inputLevel, 0)
        setIfChanged(\.outputLevel, 0)
        setIfChanged(\.inputPeakHold, 0)
        setIfChanged(\.inputClipped, false)
        setIfChanged(\.voiceMatchReadout, nil)
        setIfChanged(\.cpuLoad, 0)
        peakHoldUntil = .distantPast
        clipUntil = .distantPast
        readoutTicks = 0
        behindTicks = 0
        logTicks = 0
        lastLoggedUnderruns = 0
        lastLoggedOverflows = 0
        lastUnfilteredFrames = 0
        lastUnfilteredAt = nil
        setIfChanged(\.recentlyUnfiltered, false)
        unfilteredNotes = UnfilteredNotes()
    }

    // MARK: - Replay report: collecting audio

    /// Merges a finished session's raw audio into the on-disk store, off the main thread.
    private func collectRawAudio(_ samples: [Float], mic: AudioDevice) {
        guard !samples.isEmpty else { return }
        let store = rawStore
        store.queue.async { [weak self] in
            let info = store.merge(samples, micUID: mic.uid, micName: mic.name)
            Task { @MainActor in self?.applyRawCaptureInfo(info) }
        }
    }

    /// Publishes the collected amount, only when the shown values change.
    private func applyRawCaptureInfo(_ info: RawCaptureInfo?) {
        let seconds = min(RawCaptureStore.seconds, Int((info?.seconds ?? 0) + 0.001))
        setIfChanged(\.replayCollectedSeconds, seconds)
        setIfChanged(\.replayMicName, seconds > 0 ? (info?.micName ?? "") : "")
    }

    /// On quit, end the session so its audio is merged, and wait for the write.
    private func saveRawAudioBeforeQuit() {
        // A held F18 stop is sent before the audio stops (never swallowed without a send).
        keyTap?.stop()
        keyTap = nil
        stopAudio(reason: "app quitting")
        rawStore.queue.sync {}
    }

    /// Who needs the real mic right now (MicDemand holds the rules). Drivers from before
    /// the listener count can't report listeners, so then the mic stays open as before.
    private func micDemand(virtualMic: AudioDeviceID? = nil) -> MicDemand {
        let id = virtualMic ?? AudioDevices.virtualMic()?.id
        let readers = id.map { AudioDevices.virtualMicReaders($0) }
        updateListeningApps(readers?.pids)
        return MicDemand(
            appListening: MicDemand.appListening(virtualMicPresent: id != nil,
                                                 users: readers.flatMap { $0.count }),
            enrollmentWindowOpen: enrollmentWindowOpen,
            previewOpen: previewHold.isOn,
            prewarm: prewarmOn)
    }

    private func micNeeded() -> Bool { micDemand().micNeeded }

    /// Which list of reading processes the green status was named from (ListeningNames).
    private var listeningNames = ListeningNames()
    private var listeningRetry: DispatchWorkItem?

    /// Names the apps reading the virtual mic for the green status (1.6.1), from macOS's list of
    /// reading processes. Main thread; names are looked up only when that list changes, or again
    /// a second later while a reader has no name yet (an app still launching; review m5).
    private func updateListeningApps(_ pids: [pid_t]?) {
        guard let update = listeningNames.update(pids: pids, name: Self.listeningAppName) else { return }
        setIfChanged(\.listeningText, update.text)
        listeningRetry?.cancel()
        listeningRetry = nil
        guard update.retry else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.listeningRetry = nil
                let readers = AudioDevices.virtualMic().map { AudioDevices.virtualMicReaders($0.id) }
                self.updateListeningApps(readers?.pids)
            }
        }
        listeningRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// A reading process's app name, or nil for Solo itself and for processes that aren't user
    /// apps (system daemons, with no .app in their path). A background helper inside another
    /// app's bundle (Contents/...) is named after that app. 1.6.2: a reader macOS gives no
    /// running app for (Chrome's audio helper for Google Meet) is named from its executable's
    /// path, and some apps get a friendlier name ("Zoom", not "zoom.us"): ReaderAppName.
    static func listeningAppName(_ pid: pid_t) -> String? {
        let own = Bundle.main.bundleURL.standardizedFileURL.path
        let bundleID: (String) -> String? = { Bundle(url: URL(fileURLWithPath: $0))?.bundleIdentifier }
        guard let app = NSRunningApplication(processIdentifier: pid) else {
            guard let path = executablePath(pid) else { return nil }
            return ReaderAppName.name(executablePath: path, ownBundlePath: own, bundleID: bundleID)
        }
        if app.bundleIdentifier != nil, app.bundleIdentifier == Bundle.main.bundleIdentifier { return nil }
        guard app.activationPolicy == .prohibited else {
            return ReaderAppName.friendlyName(bundleID: app.bundleIdentifier) ?? app.localizedName
        }
        guard let path = app.bundleURL?.standardizedFileURL.path else { return nil }
        // The outermost .app the helper sits in, if it isn't the helper itself.
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let i = parts.firstIndex(where: { $0.hasSuffix(".app") }), i < parts.count - 1 else { return nil }
        return ReaderAppName.name(executablePath: path, ownBundlePath: own, bundleID: bundleID)
    }

    /// The executable path of `pid` (proc_pidpath), or nil if macOS won't say.
    private static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buffer)).standardizedFileURL.path
    }

    private func watchUsage(of device: AudioDeviceID) {
        guard usageWatcherDevice != device else { return }
        usageWatcherDevice = device
        usageWatcher = VirtualMicUsageWatcher(device: device) { [weak self] in
            Task { @MainActor in self?.usageChanged() }
        }
    }

    private var lastLoggedUsers: Int?? = .none

    private func usageChanged(logListeners: Bool = true) {
        let demand = micDemand()
        setVirtualMicRead(demand.appListening)
        if logListeners {
            let users = AudioDevices.virtualMic().flatMap { AudioDevices.virtualMicUsers($0.id) }
            // Logged on change only: macOS's per-app input flags now also trigger this check.
            if users != lastLoggedUsers {
                lastLoggedUsers = users
                Diag.note("apps listening to the virtual mic: \(users.map(String.init) ?? "unknown")")
            }
        }
        if demand.micNeeded && !pipeline.isRunning {
            restart()
        } else if !demand.micNeeded && pipeline.isRunning && !isRecording {
            stopAudio(reason: "no app using the virtual mic")
            isIdle = true
        } else if pipeline.isRunning {
            // Still running for another reason (an app started or stopped listening with the
            // panel open): collect only while an app listens, and say why the mic is on.
            pipeline.processor?.update(collectsDictation: demand.collectsDictation)
            if demand.appListening { sessionHadListener = true }
            setIfChanged(\.isPreviewing, demand.previewOnly)
        }
    }

    /// The menu bar panel or the Settings window was shown or hidden (see
    /// WindowVisibilityReader). Showing opens the mic at once so its meters work; hiding
    /// closes it after `PreviewHold.closeDelay` if nothing else needs it.
    func previewWindow(_ source: PreviewSource, visible: Bool) {
        if source == .settings && visible { updateKeyTap(promptIfNeeded: false, reason: "Settings opened") }
        switch previewHold.set(source, visible: visible) {
        case .none:
            break
        case .turnedOn:
            previewCloseWork?.cancel()
            previewCloseWork = nil
            usageChanged(logListeners: false)
        case .scheduleClose:
            previewCloseWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    guard let self, self.previewHold.closeIfStillHidden() else { return }
                    self.usageChanged(logListeners: false)
                }
            }
            previewCloseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + PreviewHold.closeDelay, execute: work)
        }
    }

    func enrollmentWindowOpened() {
        enrollmentWindowOpen = true
        usageChanged()
    }

    func enrollmentWindowClosed() {
        if isRecording { cancelEnrollment() }
        enrollmentWindowOpen = false
        usageChanged()
    }

    private func tickMeters() {
        let levels = pipeline.takeLevels()
        // Smooth falloff for the meters. Only publish real changes: every
        // assignment to a @Published value redraws the UI, and upstream's
        // unconditional writes kept the app at ~30% CPU while idle.
        setIfChanged(\.inputLevel, Self.meterFalloff(levels.input, inputLevel))
        setIfChanged(\.outputLevel, Self.meterFalloff(levels.output, outputLevel))
        updatePeakAndClip(levels.input, now: Date())
        let stats = pipeline.processor?.currentStats()
        readoutTicks += 1
        if readoutTicks >= MicMeter.readoutEveryTicks || stats == nil {
            readoutTicks = 0
            setIfChanged(\.voiceMatchReadout, stats?.voiceMatch.map { MicMeter.readout($0, otherLabel: otherVoiceShortLabel) })
        }
        if let stats {
            setIfChanged(\.cpuLoad, (stats.load * 100).rounded() / 100)
            // Input ring overflowing or load above real time means audio is being dropped;
            // the raw mic standing in means it passes unfiltered.
            let overflows = pipeline.overflows
            let unfiltered = pipeline.unfilteredFrames
            let behind = stats.load > 1.0 || overflows != lastOverflows || unfiltered != lastUnfilteredFrames
            lastOverflows = overflows
            let now = ProcessInfo.processInfo.systemUptime
            if unfiltered != lastUnfilteredFrames { lastUnfilteredAt = now }
            lastUnfilteredFrames = unfiltered
            setIfChanged(\.recentlyUnfiltered, BusyCaption.show(lastUnfiltered: lastUnfilteredAt, now: now))
            if let line = unfilteredNotes.line(frames: unfiltered, events: pipeline.unfilteredStretches,
                                               now: ProcessInfo.processInfo.systemUptime) {
                Diag.note(line)
            }
            behindTicks = behind ? min(behindTicks + 1, 30) : max(behindTicks - 1, 0)
            logTicks += 1
            if logTicks >= 75 { // about every 5 s while audio runs
                logTicks = 0
                let u = pipeline.underruns, o = pipeline.overflows
                // Only log 5-second lines when something went wrong; the session
                // summary covers the rest and keeps the log readable.
                if u != lastLoggedUnderruns || o != lastLoggedOverflows || stats.load > 0.9 {
                    Diag.note("last 5 s: load \(Int(stats.load * 100))%, dropouts +\(u &- lastLoggedUnderruns), overflows +\(o &- lastLoggedOverflows)")
                }
                lastLoggedUnderruns = u
                lastLoggedOverflows = o
            }
        }
        refreshStatus(stats)
    }

    /// Recomputes the warning line and the menu bar icon. Called every meter tick while audio
    /// runs, and on every event that can change them while idle (settings, training, mic and
    /// driver changes, start and stop), since there is no timer then.
    private func refreshStatus(_ known: Processor.Stats?? = nil) {
        let stats = known ?? pipeline.processor?.currentStats()
        var warning: String?
        if isEnabled, onlyMyVoice, !activeInputUID.isEmpty, !hasVoiceSample {
            warning = "\"Only my voice\" is on, but your voice isn't trained on \(activeInputName). "
                + "Other voices are NOT being removed. Use Train my voice."
        } else if isEnabled, onlyMyVoice, let models, isolationMode.gateKind != nil, !models.hasGateModels {
            // Shown even while idle: the install is missing the gate models.
            warning = "The \(isolationMode.title.lowercased()) needs speech models that are missing from the app, "
                + "so other voices are NOT being removed. Reinstall the app, or pick Voice filter."
        }
        if let stats {
            if let modelError = stats.modelError {
                warning = modelError
            } else if stats.voiceFilterDown && hasVoiceSample {
                warning = "\"Only my voice\" is on but not filtering yet. Other voices are NOT being removed."
            } else if behindTicks >= 8 {
                warning = pipeline.failsOpen
                    ? "Your Mac is too busy to filter every moment, so some audio passes unfiltered (other voices may get through). "
                        + "Close heavy apps, or try Latency: Lowest CPU in Settings."
                    : "Processing can't keep up, so audio is dropping out. "
                        + "Try Latency: Lowest CPU in Settings, or close heavy apps."
            }
        }
        if warning != warningText { warningText = warning }
        menuBar.update(menuBarIcon)
    }

    /// Peak-hold marker and the "Clipped" flag, from this tick's true sample peak. Values
    /// only change (and so only publish) while audio runs or while they fall back to 0.
    private func updatePeakAndClip(_ peak: Float, now: Date) {
        if pipeline.isRunning {
            sessionMaxPeak = max(sessionMaxPeak, peak)
            if peak >= MicMeter.clipLevel { sessionClipTicks += 1 }
        }
        if peak >= MicMeter.clipLevel { clipUntil = now.addingTimeInterval(MicMeter.clipShowSeconds) }
        setIfChanged(\.inputClipped, now < clipUntil)
        setIfChanged(\.inputPeakHold, MicMeter.peakHold(peak: peak, held: inputPeakHold, now: now, holdUntil: &peakHoldUntil))
    }

    private static func meterFalloff(_ peak: Float, _ current: Float) -> Float {
        let v = max(peak, current * 0.8)
        return v < 0.0005 ? 0 : v // below -66 dBFS the meter shows nothing anyway
    }

    private func setIfChanged<T: Equatable>(_ key: ReferenceWritableKeyPath<AppController, T>, _ value: T) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    // MARK: - Voice enrollment

    func startEnrollment() {
        guard pipeline.isRunning, let processor = pipeline.processor else {
            enrollMessage = "Audio isn't running yet. Check the status in the menu."
            return
        }
        if case .style = enrollTarget {
            guard !isCheckingStyle else { return }
            guard otherVoicesChangeable, !voiceStyleIndexUnreadable else {
                enrollMessage = voiceStylesProblem
                return
            }
            guard hasVoiceSample else {
                enrollMessage = "Record \(SoloText.myVoice) on this mic first: styles are checked against it."
                return
            }
        }
        if case .otherVoice = enrollTarget {
            guard !isCheckingOtherVoice else { return }
            guard otherVoicesChangeable else {
                enrollMessage = otherVoicesProblem
                return
            }
            guard activeOtherVoices.count < OtherVoices.maxPerMic else {
                enrollMessage = "This mic already has \(OtherVoices.maxPerMic) other voices. Delete one in Settings first."
                return
            }
        }
        recordingTarget = enrollTarget
        isRecording = true
        recordProgress = 0
        enrollMessage = nil
        processor.capture(seconds: Self.enrollSeconds) { [weak self] progress in
            Task { @MainActor in self?.recordProgress = progress }
        } completion: { [weak self] samples in
            Task { @MainActor in self?.finishEnrollment(samples) }
        }
    }

    func cancelEnrollment() {
        pipeline.processor?.cancelCapture()
        isRecording = false
        recordProgress = 0
    }

    private func finishEnrollment(_ samples: [Float]) {
        isRecording = false
        guard let mic = pipeline.inputDevice else {
            enrollMessage = "The microphone went away while recording. Try again."
            return
        }
        recordProgress = 0
        if recordingTarget == .otherVoice {
            finishOtherVoiceTraining(samples, mic: mic)
            return
        }
        if case let .style(kind) = recordingTarget {
            finishStyleTraining(samples, mic: mic, kind: kind)
            return
        }
        let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count)))
        let peak = samples.reduce(0) { max($0, abs($1)) }
        Diag.note(String(format: "voice training on %@: level %.1f dBFS, peak %.1f dBFS", mic.name,
                         20 * log10(max(rms, 1e-9)), 20 * log10(max(peak, 1e-9))))
        guard rms > Self.ownerMinRMS else {
            enrollMessage = "That was too quiet. Move closer to the mic and try again."
            Diag.note("voice training rejected: too quiet")
            return
        }
        do {
            try VoiceSampleStore.save(samples, mic: mic)
        } catch {
            enrollMessage = "Couldn't save the voice sample: \(error.localizedDescription)"
            Diag.error("voice sample save failed: \(error.localizedDescription)")
            return
        }
        voiceSamples = VoiceSampleStore.all()
        let key = VoiceProfile.key(for: samples)
        trainingKeys[mic.uid] = key
        enrollMessage = "Saved your voice for \(mic.name)."
        refreshStatus()
        // Check the new training before the gates use it: building his voice profile takes
        // a few seconds, which must not stall the processing thread. The sample goes to the
        // processor once the check is done (passed or failed, said out loud).
        let onlyMyVoiceBefore = onlyMyVoice
        checkVoiceTraining(micUID: mic.uid, micName: mic.name, sample: samples) { [weak self] check in
            guard let self else { return }
            // Deleted or retrained meanwhile: this training is gone, apply nothing.
            guard self.trainingKeys[mic.uid] == key else { return }
            if self.activeInputUID == mic.uid {
                self.voiceSample = samples
                self.pipeline.processor?.update(voiceSample: samples)
            }
            // Turn "Only my voice" on only for a training that passed its check, and only if
            // he didn't switch it himself while it was being checked.
            let turnOn: Bool
            if case .ready = check { turnOn = self.onlyMyVoice == onlyMyVoiceBefore && !self.onlyMyVoice } else { turnOn = false }
            if turnOn { self.onlyMyVoice = true } else { self.pushOptions() }
            switch check {
            case .ready:
                self.enrollMessage = self.onlyMyVoice
                    ? "Done. \"Only my voice\" is now on for \(mic.name)."
                    : "Done. Your voice training for \(mic.name) is ready."
            case .failed:
                self.enrollMessage = "Saved, but it couldn't be checked, so \"Only my voice\" wasn't turned on (see below)."
            case .checking:
                break
            }
        }
    }

    /// His own recordings (his training and his speaking styles) need more sound than this (RMS,
    /// about -46 dBFS); the import uses the same line.
    nonisolated static let ownerMinRMS: Float = 0.005

    // MARK: - Voice training checks

    /// Checks every trained mic that hasn't been checked in this run: cached profiles load
    /// at once; a training without one (e.g. from before this check existed) is checked
    /// once in the background and cached.
    private func checkVoiceTrainings() {
        for (uid, info) in voiceSamples where voiceChecks[uid] == nil {
            voiceChecks[uid] = .checking
            voiceCheckQueue.async { [weak self] in
                guard let sample = VoiceSampleStore.load(micUID: uid) else {
                    Diag.note("voice training check on \(info.micName) FAILED: the recording couldn't be read")
                    Task { @MainActor in self?.setVoiceCheck(uid, key: nil, .failed("the training recording couldn't be read. Record again.")) }
                    return
                }
                let key = VoiceProfile.key(for: sample)
                Task { @MainActor in
                    guard let self, self.voiceSamples[uid] != nil, self.trainingKeys[uid] == nil else { return }
                    self.trainingKeys[uid] = key
                    self.checkVoiceTraining(micUID: uid, micName: info.micName, sample: sample, then: nil)
                }
            }
        }
    }

    /// Builds (or loads) the voice profile for one training in the background (the store's
    /// build queue, with its own models), then publishes the result and logs it. If the
    /// training was deleted or replaced meanwhile, the result is dropped and any profile
    /// written for it is removed.
    private func checkVoiceTraining(micUID: String, micName: String, sample: [Float], then: ((VoiceCheck) -> Void)?) {
        voiceChecks[micUID] = .checking
        // Other voices were vetted against his previous profile: none are used until the new one
        // is checked (review round 2, m3).
        pushOtherVoices()
        let key = VoiceProfile.key(for: sample)
        let started = Date()
        VoiceProfileStore.ensure(sample: sample, speakerModel: models?.speaker, vadModel: models?.vad) { [weak self] result in
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            Task { @MainActor in
                guard let self else { return }
                guard self.trainingKeys[micUID] == key else {
                    VoiceProfileStore.forget(sample) // finished after a delete: leave nothing behind
                    return
                }
                let check: VoiceCheck
                switch result {
                case let .success(p):
                    check = .ready(p)
                    // 1.7.0's first check of a training trained under 1.6.x: its old profile stays
                    // beside it at the top level, untouched, for a rollback.
                    let legacy = Diag.directory.appendingPathComponent("\(VoiceProfileStore.Kind.owner.rawValue)\(key).json")
                    Diag.note("voice training check on \(micName) (\(ms) ms): \(p.logLine)"
                              + VoiceMatchLog.ownerCheckSuffix(legacyProfileKept: FileManager.default.fileExists(atPath: legacy.path)))
                case let .failure(f):
                    check = .failed(f.message)
                    Diag.note("voice training check on \(micName) FAILED (\(ms) ms): \(f.message)")
                }
                self.setVoiceCheck(micUID, key: key, check)
                then?(check)
            }
        }
    }

    /// Only for the training still stored for that mic.
    private func setVoiceCheck(_ uid: String, key: String?, _ check: VoiceCheck) {
        voiceChecks[uid] = voiceSamples[uid] != nil && (key == nil || trainingKeys[uid] == key) ? check : nil
        // His profile is what other voices are checked against: re-check which the gate may use.
        pushOtherVoices()
        // His styles are checked only after his own training (first launch: his training first,
        // then colleagues, whose checks were queued at launch, then styles).
        checkVoiceStyles()
    }

    /// Deletes the training for the mic in use (other mics keep theirs).
    func deleteVoiceSample() {
        VoiceSampleStore.delete(micUID: activeInputUID)
        Diag.note("voice training deleted for \(activeInputName)")
        voiceSamples = VoiceSampleStore.all()
        voiceChecks[activeInputUID] = nil
        trainingKeys[activeInputUID] = nil
        voiceSample = nil
        if voiceSamples.isEmpty { onlyMyVoice = false }
        pipeline.processor?.update(voiceSample: nil)
        pushOtherVoices()
        pushOptions()
    }

    // MARK: - Other voices to reject (1.5.0)

    /// Points the training window at his own voice (the menu's "Train my voice").
    func prepareOwnerTraining() {
        guard !isRecording else { return }
        if enrollTarget != .owner { enrollMessage = nil }
        enrollTarget = .owner
    }

    /// Points the training window at a new other voice for the mic in use, with a default label.
    func prepareOtherVoiceTraining() {
        guard !isRecording, otherVoicesChangeable else { return }
        enrollTarget = .otherVoice
        enrollMessage = nil
        otherVoiceLabelDraft = OtherVoices.defaultLabel(existing: activeOtherVoices.map(\.label))
    }

    /// An other voice's recording with less sound than this (RMS, about -54 dBFS) is refused.
    /// Lower than his own training's 0.005: a colleague away from the mic reaches it about 10 dB
    /// quieter. The voice profile's own check (at least 4 s of speech) still applies.
    nonisolated static let otherVoiceMinRMS: Float = 0.002

    /// Checks the recording first (its voice profile, in the background) and stores it only if
    /// the check passes: a recording that can't be used for lack of speech is never kept (M3).
    private func finishOtherVoiceTraining(_ samples: [Float], mic: AudioDevice) {
        let number = activeOtherVoices.count + 1
        let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count)))
        let peak = samples.reduce(0) { max($0, abs($1)) }
        // Never the label: it may be a name.
        Diag.note(String(format: "other voice %d recorded on %@: level %.1f dBFS, peak %.1f dBFS", number, mic.name,
                         20 * log10(max(rms, 1e-9)), 20 * log10(max(peak, 1e-9))))
        guard rms > Self.otherVoiceMinRMS else {
            enrollMessage = "Almost nothing reached the mic, so nothing was saved. Ask them to talk a little louder or come a little closer, and record again."
            Diag.note("other voice \(number) rejected: too quiet")
            return
        }
        let label = OtherVoices.cleanLabel(otherVoiceLabelDraft)
            ?? OtherVoices.defaultLabel(existing: activeOtherVoices.map(\.label))
        enrollMessage = "Checking the recording (a few seconds)..."
        isCheckingOtherVoice = true
        let started = Date()
        VoiceProfileStore.allow(samples, kind: .other)
        VoiceProfileStore.ensure(sample: samples, speakerModel: models?.speaker, vadModel: models?.vad, kind: .other) { [weak self] result in
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            Task { @MainActor in
                guard let self else { return }
                self.isCheckingOtherVoice = false
                switch result {
                case let .failure(f):
                    VoiceProfileStore.forget(samples, kind: .other)
                    self.enrollMessage = "Nothing was saved: \(Self.otherVoiceFailureText(f))"
                    Diag.note("other voice \(number) not saved (\(ms) ms): \(Self.otherVoiceFailureText(f))")
                case let .success(p):
                    let info: OtherVoiceInfo
                    do {
                        info = try self.otherVoiceStore.save(samples, micUID: mic.uid, label: label)
                    } catch {
                        VoiceProfileStore.forget(samples, kind: .other)
                        self.enrollMessage = Self.otherVoiceSaveFailureText(error)
                        Diag.error("other voice \(number) save failed")
                        return
                    }
                    self.otherVoices = self.otherVoiceStore.everything()
                    self.otherVoiceChecks[info.id] = .ready(p)
                    // Ready for the next colleague.
                    self.otherVoiceLabelDraft = OtherVoices.defaultLabel(existing: self.activeOtherVoices.map(\.label))
                    self.logOtherVoice(info, number: number, verb: "trained", ms: ms, profile: p)
                    self.enrollMessage = Self.otherVoiceUseMessage(self.otherVoiceUse(info.id), label: label, micName: mic.name)
                    self.pushOtherVoices()
                }
            }
        }
    }

    nonisolated static func otherVoiceSaveFailureText(_ error: Error) -> String {
        switch error as? OtherVoiceStore.Failure {
        case .indexUnreadable?: return "Couldn't save: the list of other voices on this Mac can't be read, so nothing was changed."
        case .full?: return "This mic already has \(OtherVoices.maxPerMic) other voices. Delete one in Settings first."
        default: return "Couldn't save the recording, so nothing was kept. Try again."
        }
    }

    /// What happened to a saved other voice, in plain words (review I2: never "sounds like you"
    /// when it wasn't compared with him at all). The window and the import say this.
    nonisolated static func otherVoiceUseMessage(_ use: GateRules.OtherVoiceUse?, label: String, micName: String) -> String {
        switch use {
        case .usable?:
            return "Done. \(label) is now kept out on \(micName)."
        case .noOwnerVoice?, nil:
            return "Saved \(label). It will be used once your own voice is trained (and checked) on \(micName)."
        case .poorQuality?:
            return "Saved, but the recording is too weak to use. Record again with them talking the whole time, or delete it in Settings."
        case let .tooLikeYou(like)?:
            return String(format: "Saved, but it sounds too much like you (%.2f), so it isn't used. Record again while you stay silent.", like)
        case let .vetoesYou(share)?:
            return String(format: "Saved, but it would mute %.0f%% of your own training, so it isn't used. Record again while you stay silent.", share * 100)
        case .wrongSize?:
            return "Saved, but it can't be compared with your voice training. Retrain your voice, then this one."
        }
    }

    /// Short state for the log (no label).
    nonisolated static func otherVoiceUseLog(_ use: GateRules.OtherVoiceUse?) -> String {
        switch use {
        case .usable?: return "in use"
        case .noOwnerVoice?, nil: return "not compared with you yet"
        case .poorQuality?: return "NOT used: poor"
        case let .tooLikeYou(l)?: return String(format: "NOT used: sounds like you (%.2f)", l)
        case let .vetoesYou(sh)?: return String(format: "NOT used: would veto %.0f%% of your training windows", sh * 100)
        case .wrongSize?: return "NOT used: size mismatch"
        }
    }

    private func logOtherVoice(_ v: OtherVoiceInfo, number: Int, verb: String, ms: Int, profile p: VoiceProfile) {
        let like = otherVoiceLikeness(v.id).map { String(format: ", likeness to you %.2f", $0) } ?? ""
        Diag.note(String(format: "other voice %d %@ (%d ms): quality %@ (median %.2f, low tenth %.2f, %.1f s of speech)%@; %@",
                         number, verb, ms, p.quality.rawValue, p.matchMedian, p.matchLow, p.speechSeconds, like,
                         Self.otherVoiceUseLog(otherVoiceUse(v.id))))
    }

    /// At launch: holds the app lock (so the command-line import refuses while the app runs),
    /// then loads the other voices. If an import holds the folder, waits for it off the main
    /// thread, up to `importWaitSeconds`; meanwhile other voices aren't used or changed.
    private func startOtherVoices() {
        switch otherVoiceStore.tryHoldAppLock() {
        case let .held(fd):
            appLockFD = fd
            loadOtherVoices()
        case let .unavailable(code):
            // No lock file means no import can hold it either: carry on without it.
            Diag.error("other voices: couldn't open the app lock file (error \(code)); loading without it")
            loadOtherVoices()
        case .busy:
            otherVoicesWaitingForImport = true
            Diag.note("an other-voice import is running: other voices wait for it (up to \(Int(Self.importWaitSeconds)) s)")
            let store = otherVoiceStore
            let timeout = Self.importWaitSeconds
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let result = store.waitForAppLock(timeout: timeout)
                Task { @MainActor in self?.importWaitEnded(result) }
            }
        }
    }

    private func importWaitEnded(_ result: OtherVoiceStore.AppLock) {
        otherVoicesWaitingForImport = false
        switch result {
        case let .held(fd):
            appLockFD = fd
            Diag.note("other voices: the import finished; loading them")
            loadOtherVoices()
        case .busy:
            otherVoicesBlockedByImport = true
            Diag.error("other voices: an import was still running after \(Int(Self.importWaitSeconds)) s; other voices are off this session")
        case let .unavailable(code):
            Diag.error("other voices: couldn't open the app lock file (error \(code)); loading without it")
            loadOtherVoices()
        }
        pushOtherVoices()
    }

    /// Other voices may be changed now (not while an import holds the folder or the list is unreadable).
    private var otherVoicesChangeable: Bool { !otherVoicesWaitingForImport && !otherVoicesBlockedByImport }

    /// The list, its health, unlisted leftovers swept, every voice checked.
    private func loadOtherVoices() {
        if !otherVoiceStore.indexReadable {
            otherVoiceIndexUnreadable = true
            Diag.error("other voices: the list can't be read; nothing is changed or used until it can")
        } else {
            let swept = otherVoiceStore.sweepUnlisted()
            if swept > 0 { Diag.note("other voices: removed \(swept) file(s) no longer listed") }
        }
        otherVoices = otherVoiceStore.everything()
        if !otherVoices.isEmpty { Diag.note("other voices to reject: \(otherVoices.count) stored") }
        checkOtherVoices()
        loadVoiceStyles()
    }

    /// Checks every stored other voice not checked in this run (cached profiles load at once).
    private func checkOtherVoices() {
        let store = otherVoiceStore
        for v in otherVoices where otherVoiceChecks[v.id] == nil {
            otherVoiceChecks[v.id] = .checking
            voiceCheckQueue.async { [weak self] in
                let sample = store.load(v)
                Task { @MainActor in
                    guard let self, self.otherVoices.contains(where: { $0.id == v.id }) else { return }
                    let number = self.otherVoiceNumber(v)
                    guard let sample else {
                        Diag.note("other voice \(number) check FAILED: the recording couldn't be read")
                        self.otherVoiceChecks[v.id] = .failed("the recording couldn't be read. Delete it and record again.")
                        return
                    }
                    self.checkOtherVoice(v, number: number, sample: sample)
                }
            }
        }
    }

    /// Builds (or loads) the voice profile of a stored other voice in the background, then
    /// publishes it, logs it (no label) and updates the gate.
    private func checkOtherVoice(_ v: OtherVoiceInfo, number: Int, sample: [Float]) {
        otherVoiceChecks[v.id] = .checking
        let started = Date()
        VoiceProfileStore.ensure(sample: sample, speakerModel: models?.speaker, vadModel: models?.vad, kind: .other) { [weak self] result in
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            Task { @MainActor in
                guard let self else { return }
                guard self.otherVoices.contains(where: { $0.id == v.id }) else {
                    VoiceProfileStore.forget(sample, kind: .other) // deleted while checking: leave nothing behind
                    return
                }
                switch result {
                case let .success(p):
                    self.otherVoiceChecks[v.id] = .ready(p)
                    self.logOtherVoice(v, number: number, verb: "checked", ms: ms, profile: p)
                case let .failure(f):
                    self.otherVoiceChecks[v.id] = .failed(Self.otherVoiceFailureText(f))
                    Diag.note("other voice \(number) checked FAILED (\(ms) ms): \(Self.otherVoiceFailureText(f))")
                }
                self.pushOtherVoices()
            }
        }
    }

    /// Plain words for an other voice's training that can't be used (theirs, not his).
    nonisolated static func otherVoiceFailureText(_ f: VoiceProfile.Failure) -> String {
        switch f {
        case let .tooLittleSpeech(seconds):
            return String(format: "only %.0f s of their speech was heard (at least %.0f s is needed). Record again with them talking the whole 30 seconds.", seconds, VoiceProfile.minSpeechSeconds)
        case .noSpeechLevel:
            return "the recording is silent or far too quiet. Record again with them talking a little louder."
        case .embeddingFailed:
            return "the voice matcher couldn't read the recording. Record again."
        default:
            return f.message
        }
    }

    func renameOtherVoice(_ id: String, to label: String) {
        guard otherVoicesChangeable, otherVoices.first(where: { $0.id == id })?.label != OtherVoices.cleanLabel(label),
              otherVoiceStore.rename(id: id, to: label) else { return }
        otherVoices = otherVoiceStore.everything()
    }

    func deleteOtherVoice(_ id: String) {
        guard otherVoicesChangeable, let v = otherVoices.first(where: { $0.id == id }) else { return }
        let number = otherVoiceNumber(v)
        guard let removed = otherVoiceStore.delete(id: id) else {
            Diag.error("other voice \(number) couldn't be deleted (the list can't be changed)")
            otherVoiceIndexUnreadable = !otherVoiceStore.indexReadable
            return
        }
        if let key = removed.sampleKey { VoiceProfileStore.forget(key: key, kind: .other) }
        otherVoices = otherVoiceStore.everything()
        otherVoiceChecks[id] = nil
        Diag.note("other voice \(number) deleted")
        pushOtherVoices()
    }

    /// 1-based position in its mic's list (logs use this, never the label).
    private func otherVoiceNumber(_ v: OtherVoiceInfo) -> Int {
        (otherVoices.filter { $0.micKey == v.micKey }.firstIndex { $0.id == v.id } ?? 0) + 1
    }

    /// His voice on the mic an other voice was trained on, as the guard sees it; nil until checked.
    private func ownerVoice(micKey: String) -> GateRules.OwnerVoice? {
        guard let uid = voiceSamples.keys.first(where: { OtherVoiceStore.micKey($0) == micKey }),
              case let .ready(owner)? = voiceChecks[uid] else { return nil }
        return Self.ownerVoice(owner)
    }

    nonisolated static func ownerVoice(_ p: VoiceProfile) -> GateRules.OwnerVoice {
        GateRules.OwnerVoice(embedding: p.embedding, windows: p.checkEmbeddings, windowSimilarities: p.checkSimilarities)
    }

    /// Similarity of an other voice's profile to his own on the same mic; nil until both are known.
    func otherVoiceLikeness(_ id: String) -> Float? {
        guard let v = otherVoices.first(where: { $0.id == id }),
              case let .ready(p)? = otherVoiceChecks[id],
              let owner = ownerVoice(micKey: v.micKey) else { return nil }
        return GateRules.likeness(p.embedding, owner.embedding)
    }

    /// Whether the gate may use an other voice, and if not why; nil until its own check is done.
    func otherVoiceUse(_ id: String) -> GateRules.OtherVoiceUse? {
        guard let v = otherVoices.first(where: { $0.id == id }), case let .ready(p)? = otherVoiceChecks[id] else { return nil }
        return GateRules.use(of: GateRules.OtherVoiceCandidate(id: id, embedding: p.embedding, poorQuality: p.quality == .poor),
                             owner: ownerVoice(micKey: v.micKey))
    }

    /// What the gate may use on the mic in use besides his training (`GateRules.gateVoices`): the
    /// colleagues `use(of:owner:)` passes (never depending on his styles) and his styles that pass
    /// their guards against those colleagues, in the kinds' order. None until his own profile on
    /// that mic is known, or while an import holds the folder.
    private func gateVoiceRefs() -> (others: [OtherVoiceRef], styles: [OwnerStyleRef]) {
        guard otherVoicesChangeable, case let .ready(owner)? = voiceChecks[activeInputUID] else { return ([], []) }
        let colleagues = activeOtherVoices.compactMap { v -> GateRules.OtherVoiceCandidate? in
            guard case let .ready(p)? = otherVoiceChecks[v.id] else { return nil }
            return Self.colleagueCandidate(id: v.id, p)
        }
        let styles = activeVoiceStyles.compactMap { s -> GateRules.StyleCandidate? in
            guard case let .ready(p)? = voiceStyleChecks[s.id] else { return nil }
            return Self.styleCandidate(s.kind, p)
        }
        return GateRules.gateVoices(owner: Self.ownerVoice(owner), threshold: owner.threshold, colleagues: colleagues, styles: styles)
    }

    /// Pushes the colleagues and his styles to the gate, on every change to his profile, the
    /// colleagues or the styles (swapped in place in a running gate).
    private func pushOtherVoices() {
        let v = gateVoiceRefs()
        pipeline.processor?.update(otherVoices: v.others)
        pipeline.processor?.update(ownerStyles: v.styles)
        // Wins so far go to the slots they were won in (the session-ended line).
        let kinds = v.styles.compactMap { VoiceStyleKind(rawValue: $0.id) }
        if let processor = pipeline.processor, styleTally != nil, styleTally?.slots != kinds {
            styleTally?.reslot(kinds, cumulative: processor.currentStats().styleWins)
        }
    }

    nonisolated static func colleagueCandidate(id: String, _ p: VoiceProfile) -> GateRules.OtherVoiceCandidate {
        GateRules.OtherVoiceCandidate(id: id, embedding: p.embedding, poorQuality: p.quality == .poor,
                                      windows: p.checkEmbeddings, windowSimilarities: p.checkSimilarities)
    }

    nonisolated static func styleCandidate(_ kind: VoiceStyleKind, _ p: VoiceProfile) -> GateRules.StyleCandidate {
        GateRules.StyleCandidate(id: kind.rawValue, embedding: p.embedding, windows: p.checkEmbeddings,
                                 windowSimilarities: p.checkSimilarities)
    }

    /// Whether the gate may use one style, judged against his training and the colleagues the gate
    /// uses on that mic (`GateRules.styleUse`); the import says the same.
    nonisolated static func styleUse(_ kind: VoiceStyleKind, style p: VoiceProfile, owner: VoiceProfile,
                                     colleagues: [GateRules.OtherVoiceCandidate]) -> GateRules.StyleUse {
        let main = ownerVoice(owner)
        let usable = colleagues.filter { GateRules.use(of: $0, owner: main) == .usable }
        return GateRules.styleUse(style: styleCandidate(kind, p), main: main, usableColleagues: usable, threshold: owner.threshold)
    }

    /// The readout's label for an other voice: short, so the line stays compact.
    private func otherVoiceShortLabel(_ id: String) -> String? {
        guard let label = otherVoices.first(where: { $0.id == id })?.label else { return nil }
        return label.count > 12 ? String(label.prefix(11)) + "…" : label
    }

    /// For the replay report (any thread): the other voices and his styles for one mic as the live
    /// gate would use them, from cached profiles only, and how many of each are stored there.
    nonisolated static func replayVoiceRefs(store: OtherVoiceStore, styleStore: VoiceStyleStore, micUID: String,
                                            ownerSample: [Float]?)
        -> (others: [OtherVoiceRef], trained: Int, styles: [OwnerStyleRef], stylesRecorded: Int) {
        let list = store.all(micUID: micUID)
        let styleList = styleStore.all(micUID: micUID)
        guard let ownerSample, case let .success(owner)? = VoiceProfileStore.known(for: ownerSample) else {
            return ([], list.count, [], styleList.count)
        }
        let colleagues = list.compactMap { v -> GateRules.OtherVoiceCandidate? in
            guard let sample = store.load(v), case let .success(p)? = VoiceProfileStore.known(for: sample, kind: .other) else { return nil }
            return colleagueCandidate(id: v.id, p)
        }
        let styles = styleList.compactMap { s -> GateRules.StyleCandidate? in
            guard let sample = styleStore.load(s), case let .success(p)? = VoiceProfileStore.known(for: sample, kind: .style) else { return nil }
            return styleCandidate(s.kind, p)
        }
        let v = GateRules.gateVoices(owner: ownerVoice(owner), threshold: owner.threshold, colleagues: colleagues, styles: styles)
        return (v.others, list.count, v.styles, styleList.count)
    }

    /// ", other voices 2: vetoed 3 voice match windows (check 4.0 µs per window)", only when
    /// other voices were in use (else the line reads exactly as before).
    static func otherVoiceSummary(_ s: Processor.Stats) -> String {
        guard s.otherVoicesInGate > 0 || s.otherCompareWindows > 0 else { return "" }
        let us = s.otherCompareWindows > 0 ? Double(s.otherCompareNanos) / Double(s.otherCompareWindows) / 1000 : 0
        return String(format: ", other voices %d: vetoed %d voice match windows (check %.1f µs per window)",
                      s.otherVoicesInGate, s.otherVetoes, us)
    }

    /// "Hollyland: 2" per mic name (no labels).
    private func otherVoiceCountsByMic() -> String {
        if otherVoicesWaitingForImport || otherVoicesBlockedByImport { return "not loaded (an import held the folder)" }
        guard !otherVoices.isEmpty else { return otherVoiceIndexUnreadable ? "list unreadable" : "none" }
        var counts: [String: Int] = [:]
        for v in otherVoices {
            let name = voiceSamples.first { OtherVoiceStore.micKey($0.key) == v.micKey }?.value.micName
                ?? (OtherVoiceStore.micKey(activeInputUID) == v.micKey ? activeInputName : "a mic without your training")
            counts[name, default: 0] += 1
        }
        return counts.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
    }

    // MARK: - Speaking styles (1.7.0)

    /// His styles recorded on the mic in use, in the kinds' order.
    var activeVoiceStyles: [VoiceStyleInfo] {
        let key = OtherVoiceStore.micKey(activeInputUID)
        return voiceStyles.filter { $0.micKey == key }
    }

    /// Why styles can't be used or changed right now (Settings and the training window), or nil.
    var voiceStylesProblem: String? {
        if otherVoicesWaitingForImport || otherVoicesBlockedByImport {
            return "An import held the app's folder when it started, so speaking styles aren't used yet. "
                + "Quit and reopen the app once the import has finished."
        }
        if voiceStyleIndexUnreadable {
            return "The list of speaking styles on this Mac can't be read, so none are used and nothing can be recorded or deleted here. "
                + "Quit the app and remove voice-styles.json and voice-style-* from the app's folder to start again."
        }
        return nil
    }

    /// The training window's "What to record" menu: his own voice (nil) or a style.
    func chooseWhatToRecord(_ kind: VoiceStyleKind?) {
        guard !isRecording, !isCheckingStyle else { return }
        let target = kind.map { EnrollTarget.style($0) } ?? .owner
        if target != enrollTarget { enrollMessage = nil }
        enrollTarget = target
    }

    /// The list, its health, every style whose mic has a checked training checked in turn.
    private func loadVoiceStyles() {
        if !voiceStyleStore.indexReadable {
            voiceStyleIndexUnreadable = true
            Diag.error("speaking styles: the list can't be read; none are used or changed until it can")
        }
        voiceStyles = voiceStyleStore.everything()
        if !voiceStyles.isEmpty { Diag.note("speaking styles: \(voiceStyles.count) stored") }
        checkVoiceStyles()
    }

    /// The mic (UID) a style or colleague hash belongs to, among his trained mics.
    private func micUID(forKey key: String) -> String? {
        voiceSamples.keys.first { OtherVoiceStore.micKey($0) == key }
    }

    /// Checks (builds or loads the profile of) every stored style not checked in this run, but only
    /// once his own training on that mic is checked: on first launch his training goes first, then
    /// the colleagues (queued at launch), then the styles.
    private func checkVoiceStyles() {
        for s in voiceStyles where voiceStyleChecks[s.id] == nil {
            guard let uid = micUID(forKey: s.micKey), case .ready? = voiceChecks[uid] else { continue }
            voiceStyleChecks[s.id] = .checking
            let store = voiceStyleStore
            voiceCheckQueue.async { [weak self] in
                let sample = store.load(s)
                Task { @MainActor in
                    guard let self, self.voiceStyles.contains(where: { $0.id == s.id && $0.sampleKey == s.sampleKey }) else { return }
                    guard let sample else {
                        Diag.note("speaking style \(s.kind.rawValue) check FAILED: the recording couldn't be read")
                        self.voiceStyleChecks[s.id] = .failed("the recording couldn't be read. Delete it and record it again.")
                        return
                    }
                    self.checkVoiceStyle(s, sample: sample)
                }
            }
        }
    }

    private func checkVoiceStyle(_ s: VoiceStyleInfo, sample: [Float]) {
        voiceStyleChecks[s.id] = .checking
        let started = Date()
        VoiceProfileStore.ensure(sample: sample, speakerModel: models?.speaker, vadModel: models?.vad, kind: .style) { [weak self] result in
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            Task { @MainActor in
                guard let self else { return }
                guard self.voiceStyles.contains(where: { $0.id == s.id && $0.sampleKey == s.sampleKey }) else {
                    VoiceProfileStore.forget(sample, kind: .style) // deleted or replaced while checking
                    return
                }
                switch result {
                case let .success(p):
                    self.voiceStyleChecks[s.id] = .ready(p)
                    self.logStyle(s, verb: "checked", ms: ms, profile: p)
                case let .failure(f):
                    self.voiceStyleChecks[s.id] = .failed(f.message)
                    Diag.note("speaking style \(s.kind.rawValue) on \(self.micName(forKey: s.micKey)) checked FAILED (\(ms) ms): \(f.message)")
                }
                self.pushOtherVoices()
            }
        }
    }

    /// Checks a style just recorded in the window and stores it only if the check passes; a
    /// failed one leaves the earlier recording of that style (if any) as it was.
    private func finishStyleTraining(_ samples: [Float], mic: AudioDevice, kind: VoiceStyleKind) {
        let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count)))
        let peak = samples.reduce(0) { max($0, abs($1)) }
        Diag.note(String(format: "speaking style %@ recorded on %@: level %.1f dBFS, peak %.1f dBFS", kind.rawValue, mic.name,
                         20 * log10(max(rms, 1e-9)), 20 * log10(max(peak, 1e-9))))
        guard rms > Self.ownerMinRMS else {
            enrollMessage = "That was too quiet, so nothing was saved. Move closer to the mic and try again."
            Diag.note("speaking style \(kind.rawValue) rejected: too quiet")
            return
        }
        enrollMessage = "Checking the recording (a few seconds)..."
        isCheckingStyle = true
        let started = Date()
        VoiceProfileStore.allow(samples, kind: .style)
        VoiceProfileStore.ensure(sample: samples, speakerModel: models?.speaker, vadModel: models?.vad, kind: .style) { [weak self] result in
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            Task { @MainActor in
                guard let self else { return }
                self.isCheckingStyle = false
                switch result {
                case let .failure(f):
                    VoiceProfileStore.forget(samples, kind: .style)
                    let kept = self.voiceStyles.contains { $0.micKey == OtherVoiceStore.micKey(mic.uid) && $0.kind == kind }
                    self.enrollMessage = "Nothing was saved: \(f.message)" + (kept ? " Your earlier recording of this style is kept." : "")
                    Diag.note("speaking style \(kind.rawValue) not saved (\(ms) ms): \(f.message)")
                case let .success(p):
                    let saved: VoiceStyleStore.Saved
                    do {
                        saved = try self.voiceStyleStore.save(samples, micUID: mic.uid, kind: kind)
                    } catch {
                        VoiceProfileStore.forget(samples, kind: .style)
                        self.enrollMessage = Self.styleSaveFailureText(error)
                        Diag.error("speaking style \(kind.rawValue) save failed")
                        self.voiceStyleIndexUnreadable = !self.voiceStyleStore.indexReadable
                        return
                    }
                    if let old = saved.replaced, old.sampleKey != saved.saved.sampleKey {
                        VoiceProfileStore.forget(key: old.sampleKey, kind: .style)
                    }
                    self.voiceStyles = self.voiceStyleStore.everything()
                    self.voiceStyleChecks[saved.saved.id] = .ready(p)
                    self.logStyle(saved.saved, verb: saved.replaced == nil ? "recorded" : "recorded again", ms: ms, profile: p)
                    self.enrollMessage = Self.styleSavedMessage(self.styleState(saved.saved.id, kind: kind, micUID: mic.uid),
                                                                kind: kind, micName: mic.name,
                                                                colleagueLabel: { id in self.otherVoices.first { $0.id == id }?.label })
                    self.pushOtherVoices()
                }
            }
        }
    }

    nonisolated static func styleSaveFailureText(_ error: Error) -> String {
        switch error as? VoiceStyleStore.Failure {
        case .indexUnreadable?: return "Couldn't save: the list of speaking styles on this Mac can't be read, so nothing was changed."
        default: return "Couldn't save the recording, so nothing was changed. Try again."
        }
    }

    /// What happened to a style just saved, in plain words (the window and the import say this).
    nonisolated static func styleSavedMessage(_ state: VoiceStyleState, kind: VoiceStyleKind, micName: String,
                                              colleagueLabel: (String) -> String?) -> String {
        switch state {
        case .inUse:
            return "Done. \(kind.title) is now used on \(micName)."
        case .waitingForTraining, .checking, .notRecorded:
            return "Saved \(kind.title). It will be used once your own voice is trained and checked on \(micName)."
        case .refused, .failed:
            return "Saved \(kind.title). " + VoiceStyleText.settingsLine(state, colleagueLabel: colleagueLabel) + "."
        }
    }

    /// One style's state on a mic (Settings, the window, the log).
    func styleState(_ id: String, kind: VoiceStyleKind, micUID: String) -> VoiceStyleState {
        let recorded = voiceStyles.contains { $0.id == id }
        let check: StyleCheckState?
        var profile: VoiceProfile?
        switch voiceStyleChecks[id] {
        case .checking?: check = .checking
        case let .ready(p)?: check = .ready; profile = p
        case let .failed(r)?: check = .failed(r)
        case nil: check = nil
        }
        var owner: VoiceProfile?
        if case let .ready(o)? = voiceChecks[micUID] { owner = o }
        var use: GateRules.StyleUse?
        if let profile, let owner {
            let key = OtherVoiceStore.micKey(micUID)
            let colleagues = otherVoices.filter { $0.micKey == key }.compactMap { v -> GateRules.OtherVoiceCandidate? in
                guard case let .ready(p)? = otherVoiceChecks[v.id] else { return nil }
                return Self.colleagueCandidate(id: v.id, p)
            }
            use = Self.styleUse(kind, style: profile, owner: owner, colleagues: colleagues)
        }
        return VoiceStyleText.state(recorded: recorded, check: check, ownerReady: owner != nil, use: use)
    }

    /// Settings and the window: every kind on one mic, recorded or not, with its state in words.
    func voiceStyleRows(micUID: String) -> [VoiceStyleRow] {
        let key = OtherVoiceStore.micKey(micUID)
        return VoiceStyleKind.allCases.map { kind in
            let id = VoiceStyleInfo.id(micKey: key, kind: kind)
            let state = styleState(id, kind: kind, micUID: micUID)
            return VoiceStyleRow(kind: kind, state: state,
                                 line: VoiceStyleText.settingsLine(state, colleagueLabel: { id in
                                     self.otherVoices.first { $0.id == id }?.label
                                 }))
        }
    }

    func deleteVoiceStyle(_ kind: VoiceStyleKind, micUID: String) {
        guard otherVoicesChangeable, !isRecording else { return }
        guard let removed = voiceStyleStore.delete(micUID: micUID, kind: kind) else {
            Diag.error("speaking style \(kind.rawValue) couldn't be deleted (the list can't be changed)")
            voiceStyleIndexUnreadable = !voiceStyleStore.indexReadable
            return
        }
        VoiceProfileStore.forget(key: removed.sampleKey, kind: .style)
        voiceStyles = voiceStyleStore.everything()
        voiceStyleChecks[removed.id] = nil
        Diag.note("speaking style \(kind.rawValue) deleted on \(micName(forKey: removed.micKey))")
        pushOtherVoices()
    }

    private func micName(forKey key: String) -> String {
        micUID(forKey: key).flatMap { voiceSamples[$0]?.micName }
            ?? (OtherVoiceStore.micKey(activeInputUID) == key ? activeInputName : "a mic without your training")
    }

    /// The log: kind, quality, likeness to his training and what the guards decided; a colleague
    /// by number on that mic, never the label.
    private func logStyle(_ s: VoiceStyleInfo, verb: String, ms: Int, profile p: VoiceProfile) {
        let uid = micUID(forKey: s.micKey)
        var like = ""
        if let uid, case let .ready(owner)? = voiceChecks[uid] {
            like = String(format: ", likeness to your training %.2f", GateRules.likeness(p.embedding, owner.embedding))
        }
        let state = uid.map { styleState(s.id, kind: s.kind, micUID: $0) } ?? .waitingForTraining
        let number: (String) -> Int? = { id in self.otherVoices.first { $0.id == id }.map { self.otherVoiceNumber($0) } }
        Diag.note(String(format: "speaking style %@ %@ on %@ (%d ms): quality %@ (median %.2f, low tenth %.2f, %.1f s of speech)%@; %@",
                         s.kind.rawValue, verb, micName(forKey: s.micKey), ms, p.quality.rawValue, p.matchMedian, p.matchLow,
                         p.speechSeconds, like, VoiceStyleText.logLine(state, colleagueNumber: number)))
    }

    /// "Wireless microphone: 4 of 6" per mic name (kinds only).
    private func voiceStyleCountsByMic() -> String {
        if otherVoicesWaitingForImport || otherVoicesBlockedByImport { return "not loaded (an import held the folder)" }
        guard !voiceStyles.isEmpty else { return voiceStyleIndexUnreadable ? "list unreadable" : "none" }
        var counts: [String: Int] = [:]
        for s in voiceStyles { counts[micName(forKey: s.micKey), default: 0] += 1 }
        return counts.sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value) of \(VoiceStyleKind.allCases.count)" }.joined(separator: ", ")
    }

    // MARK: - Replay report: running it

    /// Which optional replay models are missing (checked when Settings opens).
    func refreshReplayModelStatus() {
        let status = ReplayEngine.modelStatus()
        var missing: [String] = []
        if !status.transcription { missing.append("word counting (Parakeet)") }
        if !status.speechDetector { missing.append("speech detection (Silero VAD)") }
        if !status.speakerMatch { missing.append("speaker recognition") }
        setIfChanged(\.replayMissingModels, missing)
    }

    /// Replays the collected 2 minutes and saves report.md and raw-audio.wav
    /// into `folder` (created here). Heavy work runs off the main thread; the
    /// collected audio is cleared only after both files are written.
    func startReplayReport(folder: URL) {
        guard replayReady else { return }
        guard let models else {
            replayMessage = "The app's AI models are missing, so a replay report can't run."
            Diag.error("replay report not started: app models missing")
            return
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            replayMessage = "Couldn't create the report folder."
            Diag.error("replay report not started: couldn't create the folder (error \((error as NSError).code))")
            return
        }
        let cancel = ReplayCancelFlag()
        replayCancel = cancel
        replayRunning = true
        replayProgress = 0
        replayLabel = "Reading the collected audio..."
        replayMessage = nil
        let started = Date()
        let settings = ReplaySettings(chunkMs: chunkMs, removeNoise: removeNoise,
                                      onlyMyVoice: onlyMyVoice, isolation: isolationMode,
                                      outputGainDB: Float(outputGainDB))
        Diag.note("replay report started")

        // Progress from the engine, forwarded to the UI only when it visibly changes.
        let relay = ReplayProgressRelay { [weak self] fraction, label in
            Task { @MainActor in
                guard let self, self.replayRunning else { return }
                self.setIfChanged(\.replayProgress, fraction)
                self.setIfChanged(\.replayLabel, label)
            }
        }
        // Back on the main thread once the engine is done (or the audio can't be read).
        let finish: @Sendable (ReplayOutcome, [Int16], RawCaptureInfo?) -> Void = { [weak self] outcome, raw, snapshot in
            Task { @MainActor in self?.finishReplay(outcome, folder: folder, started: started, raw: raw, snapshot: snapshot) }
        }
        let store = rawStore
        let otherStore = otherVoiceStore
        let styleStore = voiceStyleStore
        store.queue.async {
            guard let stored = store.load() else {
                finish(.failed("The collected audio couldn't be read. It has been cleared; dictate for 2 more minutes and try again."), [], nil)
                return
            }
            let voice = VoiceSampleStore.load(micUID: stored.info.micUID)
            // Other voices for that mic, as the live gate would use them: cached profiles only,
            // checked against his (none without his profile).
            let others = Self.replayVoiceRefs(store: otherStore, styleStore: styleStore, micUID: stored.info.micUID, ownerSample: voice)
            DispatchQueue.global(qos: .utility).async {
                let input = ReplayInput(raw48k: stored.samples.map(RawCaptureStore.float),
                                        micName: stored.info.micName, voiceSample48k: voice,
                                        otherVoices: others.others, otherVoicesTrained: others.trained,
                                        ownerStyles: others.styles, ownerStylesRecorded: others.stylesRecorded,
                                        current: settings, models: models)
                let markdown = ReplayEngine.run(input, progress: relay.send, isCancelled: { cancel.isSet })
                finish(markdown.map { .finished($0) } ?? .cancelled, stored.samples, stored.info)
            }
        }
    }

    func cancelReplayReport() {
        guard replayRunning else { return }
        replayCancel?.set()
        replayLabel = "Cancelling..."
    }

    private enum ReplayOutcome: Sendable {
        case finished(String)
        case cancelled
        case failed(String)
    }

    private func finishReplay(_ outcome: ReplayOutcome, folder: URL, started: Date, raw: [Int16], snapshot: RawCaptureInfo?) {
        func end(_ message: String) {
            replayRunning = false
            replayCancel = nil
            replayProgress = 0
            replayLabel = ""
            replayMessage = message
        }
        switch outcome {
        case .cancelled:
            Diag.note("replay report cancelled")
            removeIfEmpty(folder)
            end("Cancelled. The collected audio is kept.")
        case let .failed(message):
            Diag.error("replay report failed: collected audio unreadable")
            removeIfEmpty(folder)
            applyRawCaptureInfo(rawStore.info())
            end(message)
        case let .finished(markdown):
            replayLabel = "Saving the report..."
            let report = markdown + "\n\n---\n\n" + diagnosticsReport(fullLog: true)
            let store = rawStore
            DispatchQueue.global(qos: .utility).async { [weak self] in
                var failure: Int?
                var left: RawCaptureInfo?
                do {
                    try report.write(to: folder.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
                    try RawCaptureStore.wavData(raw).write(to: folder.appendingPathComponent("raw-audio.wav"), options: .atomic)
                } catch {
                    failure = (error as NSError).code
                }
                if failure == nil {
                    // Once the report is safely saved, remove only the audio it used: dictation
                    // merged while it ran stays collected.
                    store.queue.sync { left = snapshot.flatMap { store.removeReported($0) } }
                }
                Task { @MainActor in
                    guard let self else { return }
                    if let failure {
                        Diag.error("replay report failed: couldn't write the files (error \(failure))")
                        end("Couldn't save the report files. The collected audio is kept; try another folder.")
                    } else {
                        let kept = Int(left?.seconds ?? 0)
                        Diag.note("replay report finished in \(Int(Date().timeIntervalSince(started))) s; reported audio cleared\(kept > 0 ? ", \(kept) s recorded since kept" : "")")
                        self.applyRawCaptureInfo(left)
                        end("Saved report.md and raw-audio.wav to the folder you chose."
                            + (kept > 0 ? " Dictation recorded while it ran is kept (\(ReplayReportSection.minutesSeconds(kept)))." : ""))
                    }
                }
            }
        }
    }

    /// Removes a report folder this run created if nothing was written to it.
    private func removeIfEmpty(_ folder: URL) {
        if let items = try? FileManager.default.contentsOfDirectory(atPath: folder.path), items.isEmpty {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: - Diagnostics report

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    /// Markdown report: setup and status, then the log (last 400 lines, or all).
    func diagnosticsReport(fullLog: Bool) -> String {
        func sysctl(_ name: String) -> String {
            var size = 0
            sysctlbyname(name, nil, &size, nil, 0)
            var buf = [CChar](repeating: 0, count: max(size, 1))
            sysctlbyname(name, &buf, &size, nil, 0)
            return String(cString: buf)
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        let trained = voiceSamples.values.sorted { $0.micName < $1.micName }
            .map { "  - \($0.micName): trained \(df.string(from: $0.trainedAt))" }
        let stats = pipeline.processor?.currentStats()
        var lines = [
            "# Solo diagnostics",
            "",
            "Generated \(df.string(from: Date())). Local only: no audio, no device serial numbers.",
            "",
            "## Setup",
            "- App \(Self.appVersion), macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion), \(sysctl("hw.model")), \(sysctl("machdep.cpu.brand_string"))",
            "- Processing: \(isEnabled ? "on" : "off"); Only my voice: \(onlyMyVoice ? "on (\(isolationMode.title))" : "off"); Remove background noise: \(removeNoise ? "on" : "off")",
            "- Latency \(chunkMs) ms, output gain \(Int(outputGainDB)) dB, voice model threads \(ModelCache.voiceThreads), launch at login \(launchAtLogin ? "on" : "off")",
            "- Hold F18 until dictation audio is delivered: \(holdF18 ? "on" : "off") (\(dictationKeyState.logText))",
            "- Chosen mic: \(selectedInputUID.isEmpty ? "System default" : (inputs.first { $0.uid == selectedInputUID }?.name ?? "not connected"))",
            "- Mics available: \(inputs.map(\.name).joined(separator: ", "))",
            "- Voice trained on:",
        ] + (trained.isEmpty ? ["  - none"] : trained) + [
            "- Other voices to reject: \(otherVoiceCountsByMic())",
            "- Speaking styles: \(voiceStyleCountsByMic())",
        ] + [
            "",
            "## Status now",
            "- Mic in use: \(activeInputName.isEmpty ? "none" : activeInputName) (trained: \(hasVoiceSample ? "yes" : "no"))",
            "- Audio: \(pipeline.isRunning ? "running" : (isIdle ? "idle, waiting for an app to use the virtual mic" : "stopped"))",
            "- Driver installed: \(driverInstalled ? "yes" : "no"); mic permission: \(micAllowed ? "yes" : "no"); models in app: \(modelsFound ? "yes" : "no")",
            "- Error: \(errorText ?? "none")",
            "- Warning: \(warningText ?? "none")",
        ]
        if let stats {
            lines.append("- Load \(Int(stats.load * 100))% of real time, dropouts \(pipeline.underruns), \(UnfilteredNotes.summary(frames: pipeline.unfilteredFrames)), overflows \(pipeline.overflows)")
            if let policy = stats.threadPolicy { lines.append("- Processing thread: \(policy)") }
        }
        lines.append("- Threads by priority: \(ModelCache.describeThreads())")
        lines += ["", fullLog ? "## Full log" : "## Log (last 400 lines)", "", "```text",
                  Diag.readLog(lastLines: fullLog ? nil : 400), "```", ""]
        return lines.joined(separator: "\n")
    }

    // MARK: - F18 tail-saver (1.4.0)

    /// Installs the F18 tap when the setting is on and Accessibility is allowed, removes it
    /// otherwise (F18 then reaches Raycast directly, as before 1.4.0). `promptIfNeeded`: the
    /// setting was just turned on (or is on at launch): ask macOS for the permission, once ever.
    func updateKeyTap(promptIfNeeded: Bool, reason: String) {
        let trusted: Bool
        if holdF18 && promptIfNeeded && !defaults.bool(forKey: "holdF18AccessibilityPrompted") {
            defaults.set(true, forKey: "holdF18AccessibilityPrompted")
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            trusted = AXIsProcessTrustedWithOptions(options)
            if !trusted { Diag.note("F18 key hold: asked macOS for Accessibility permission") }
        } else {
            trusted = AXIsProcessTrusted()
        }
        let state: DictationKeyState
        if !holdF18 {
            state = .off
        } else if keyHoldNotResponding {
            state = .notResponding
        } else if !trusted {
            state = .needsPermission
        } else if keyTap != nil || startKeyTap() {
            // Installed. Raycast's indicator never seen after several starts: the tap stays (it
            // passes every F18 and keeps watching), but says so.
            state = hudWatcher.indicatorMissing ? .indicatorNotFound : .active
        } else {
            state = .failed
        }
        if state != .active && state != .indicatorNotFound, let tap = keyTap {
            tap.stop() // sends a held stop first
            keyTap = nil
        }
        if state != dictationKeyState {
            Diag.note("F18 key hold: \(state.logText) (checked: \(reason))")
            dictationKeyState = state
        }
        hudWatcher.setActive(virtualMicRead && keyTap != nil)
    }

    private func startKeyTap() -> Bool {
        let tap = DictationKeyTap(hooks: keyTapHooks())
        guard tap.start() else { return false }
        keyTap = tap
        return true
    }

    /// Main thread, whenever it works out who needs the mic: Raycast's indicator is watched
    /// only while an app reads the virtual mic (and the tap is on).
    private func setVirtualMicRead(_ read: Bool) {
        virtualMicRead = read
        hudWatcher.setActive(read && keyTap != nil)
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// What the tap's thread may ask: everything here is thread-safe.
    private func keyTapHooks() -> DictationKeyHooks {
        let hud = hudWatcher
        let session = pipeline.deliverySession
        hud.onFirstSighting = { [weak self] in
            MainActor.assumeIsolated {
                self?.updateKeyTap(promptIfNeeded: false, reason: "Raycast's dictation indicator seen")
            }
        }
        return DictationKeyHooks(
            dictation: { hud.dictation() },
            indicatorVisible: { hud.indicatorVisible() },
            pressTarget: { session.pressTarget() },
            played: { session.played(session: $0) },
            startPassed: { [weak self] in
                hud.startPassed() // the next press is a stop until the indicator shows (1 s at most)
                Task { @MainActor in self?.prewarmMic() }
            },
            stopSent: { [weak self] outcome, ms in
                Task { @MainActor in self?.lastF18Hold = LastHold.from(outcome, heldMs: ms) }
            },
            notResponding: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.keyHoldNotResponding = true
                    self.updateKeyTap(promptIfNeeded: false, reason: "held F18 ignored") // removes the tap: F18 goes straight through
                }
            },
            indicatorMissing: { [weak self] in
                Task { @MainActor in
                    self?.updateKeyTap(promptIfNeeded: false, reason: "Raycast's dictation indicator not found")
                }
            },
            log: { Diag.note($0) })
    }

    /// F18 started dictation: open the real mic now rather than when the app starts reading,
    /// so the first words aren't clipped. If no app listens within `MicDemand.prewarmSeconds`,
    /// the normal rules close it again.
    private func prewarmMic() {
        prewarmOn = true
        prewarmWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.prewarmOn = false
                self.usageChanged(logListeners: false)
            }
        }
        prewarmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + MicDemand.prewarmSeconds, execute: work)
        usageChanged(logListeners: false)
    }

    // MARK: - Settings

    private func save() {
        defaults.set(isEnabled, forKey: "isEnabled")
        defaults.set(removeNoise, forKey: "removeNoise")
        defaults.set(onlyMyVoice, forKey: "onlyMyVoice")
        defaults.set(isolationMode.rawValue, forKey: "isolationMode")
        defaults.set(chunkMs, forKey: "chunkMs")
        defaults.set(outputGainDB, forKey: "outputGainDB")
        defaults.set(selectedInputUID, forKey: "selectedInputUID")
        defaults.set(holdF18, forKey: "holdF18")
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
                defaults.set(Bundle.main.bundlePath, forKey: Self.loginItemPathKey)
            } else {
                try SMAppService.mainApp.unregister()
                defaults.removeObject(forKey: Self.loginItemPathKey)
            }
        } catch {
            errorText = "Couldn't change Launch at Login: \(error.localizedDescription)"
        }
    }

    /// Where the app was when Launch at Login was last registered.
    static let loginItemPathKey = "launchAtLoginRegisteredPath"
    /// True while the launch check below updates the toggle (so its didSet doesn't register again).
    private var syncingLoginItem = false

    /// Re-register when the app moved and the old copy is gone (rule in LoginItemMove: on, the
    /// recorded copy unknown or deleted, this copy in /Applications). Registering again from
    /// here makes the login item open this copy. Never turns it on.
    private func moveLoginItemIfRelocated() {
        let service = SMAppService.mainApp
        let here = Bundle.main.bundlePath
        guard LoginItemMove.needsMove(enabled: service.status == .enabled,
                                      registeredPath: defaults.string(forKey: Self.loginItemPathKey),
                                      currentPath: here,
                                      pathExists: { FileManager.default.fileExists(atPath: $0) }) else { return }
        try? service.unregister() // the old entry; an error here only means there was none to remove
        do {
            try service.register()
            defaults.set(here, forKey: Self.loginItemPathKey)
            Diag.note("launch at login re-registered at the app's current location")
        } catch {
            Diag.note("launch at login: re-registering at the app's current location failed")
            errorText = "Launch at Login couldn't follow the move to Solo. Turn it off and on again in Settings."
        }
        syncingLoginItem = true
        launchAtLogin = service.status == .enabled
        syncingLoginItem = false
    }
}

/// Cancel switch for a replay run, read by the engine from its own thread.
final class ReplayCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

/// Forwards engine progress (any thread) only when the label changes or the
/// fraction moves by at least 1%, so the Settings window isn't flooded.
final class ReplayProgressRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var lastFraction = -1.0
    private var lastLabel = ""
    private let forward: (Double, String) -> Void

    init(_ forward: @escaping (Double, String) -> Void) { self.forward = forward }

    func send(_ fraction: Double, _ label: String) {
        let f = max(0, min(1, fraction))
        lock.lock()
        let changed = label != lastLabel || abs(f - lastFraction) >= 0.01
        if changed {
            lastFraction = f
            lastLabel = label
        }
        lock.unlock()
        if changed { forward(f, label) }
    }
}

struct MenuBarIconState: Equatable {
    var name: String
    var alert: Bool
}

@MainActor
final class MenuBarIconModel: ObservableObject {
    @Published private(set) var state = MenuBarIconState(name: "waveform.circle", alert: false)
    func update(_ newState: MenuBarIconState) {
        if newState != state { state = newState }
    }
}

/// Whose voice the training window records (1.5.0).
enum EnrollTarget: Equatable {
    case owner
    case otherVoice
    /// One of his speaking styles (1.7.0), chosen in the window's "What to record" menu.
    case style(VoiceStyleKind)
}

struct VoiceSampleInfo: Codable, Equatable {
    var micName: String
    var trainedAt: Date
}

/// The enrolled voice, one recording per microphone, kept locally as raw 48 kHz
/// float samples (owner-only files). Which mic each belongs to is kept in
/// UserDefaults ("voiceSamples", keyed by the mic's CoreAudio UID).
enum VoiceSampleStore {
    private static let indexKey = "voiceSamples"
    private static var dir: URL { Diag.directory }
    private static var legacyURL: URL { dir.appendingPathComponent("voice-sample-48k.f32") }

    /// Stable file name per mic UID (FNV-1a 64), so the UID itself isn't a path.
    static func url(micUID: String) -> URL {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in micUID.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return dir.appendingPathComponent(String(format: "voice-sample-48k-%016llx.f32", hash))
    }

    static func all() -> [String: VoiceSampleInfo] {
        guard let data = UserDefaults.standard.data(forKey: indexKey),
              let index = try? JSONDecoder().decode([String: VoiceSampleInfo].self, from: data)
        else { return [:] }
        return index.filter { FileManager.default.fileExists(atPath: url(micUID: $0.key).path) }
    }

    private static func writeIndex(_ index: [String: VoiceSampleInfo]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(index), forKey: indexKey)
    }

    static func load(micUID: String) -> [Float]? {
        guard let data = try? Data(contentsOf: url(micUID: micUID)), data.count >= 4 * 48000 * 3 else { return nil }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    static func save(_ samples: [Float], mic: AudioDevice) throws {
        let file = url(micUID: mic.uid)
        // The old training's cached voice profile goes with it.
        if let old = load(micUID: mic.uid) { VoiceProfileStore.forget(old) }
        VoiceProfileStore.allow(samples)
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        try data.write(to: file, options: .atomic)
        // Owner-only: this is a recording of your voice.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        var index = all()
        index[mic.uid] = VoiceSampleInfo(micName: mic.name, trainedAt: Date())
        writeIndex(index)
    }

    static func delete(micUID: String) {
        if let old = load(micUID: micUID) { VoiceProfileStore.forget(old) }
        try? FileManager.default.removeItem(at: url(micUID: micUID))
        var index = all()
        index[micUID] = nil
        writeIndex(index)
    }

    /// Upstream kept one sample for whatever mic was in use. Assign it to the
    /// chosen mic (best guess at the one it was recorded on).
    static func migrateLegacy(toMic mic: AudioDevice?) {
        guard FileManager.default.fileExists(atPath: legacyURL.path), let mic else { return }
        var index = all()
        guard index[mic.uid] == nil else { return }
        do {
            try FileManager.default.moveItem(at: legacyURL, to: url(micUID: mic.uid))
            index[mic.uid] = VoiceSampleInfo(micName: mic.name, trainedAt: Date())
            writeIndex(index)
            Diag.note("moved the old single voice sample to \(mic.name)")
        } catch {
            Diag.error("couldn't move the old voice sample: \(error.localizedDescription)")
        }
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}

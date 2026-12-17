import AppKit
import SwiftUI

/// What the panel, Settings and the training window read and do (Solo rebrand). The app's
/// `AppController` is the only live model; the off-screen renders (UIRender.swift) use a plain
/// stand-in with fixed values, so the real views can be drawn without opening the mic, pinging
/// the driver or showing anything on screen.
@MainActor
protocol SoloModel: ObservableObject {
    // Settings he changes.
    var isEnabled: Bool { get set }
    var removeNoise: Bool { get set }
    var onlyMyVoice: Bool { get set }
    var isolationMode: IsolationMode { get set }
    var selectedInputUID: String { get set }
    var chunkMs: Int { get set }
    var outputGainDB: Double { get set }
    var holdF18: Bool { get set }
    var launchAtLogin: Bool { get set }
    var enrollMessage: String? { get set }
    var otherVoiceLabelDraft: String { get set }

    // Live state.
    var inputs: [AudioDevice] { get }
    var activeInputName: String { get }
    var activeInputUID: String { get }
    var driverInstalled: Bool { get }
    var micAllowed: Bool { get }
    var errorText: String? { get }
    var warningText: String? { get }
    var isIdle: Bool { get }
    var isPreviewing: Bool { get }
    /// The apps reading Solo's mic, for the green status ("Raycast listening", "Listening").
    var listeningText: String { get }
    var dictationKeyState: DictationKeyState { get }
    var lastF18Hold: LastHold? { get }
    var recentlyUnfiltered: Bool { get }
    var inputLevel: Float { get }
    var inputPeakHold: Float { get }
    var inputClipped: Bool { get }
    var outputLevel: Float { get }
    var voiceMatchReadout: String? { get }
    var cpuLoad: Double { get }
    var hasVoiceSample: Bool { get }
    var hasAnyVoiceSample: Bool { get }
    var voiceSamples: [String: VoiceSampleInfo] { get }
    var voiceChecks: [String: VoiceCheck] { get }
    var activeOtherVoices: [OtherVoiceInfo] { get }
    var otherVoiceChecks: [String: VoiceCheck] { get }
    var otherVoicesProblem: String? { get }
    var isCheckingOtherVoice: Bool { get }
    /// His speaking styles (1.7.0): a style just recorded is being checked; why they can't be used
    /// or changed right now (nil normally).
    var isCheckingStyle: Bool { get }
    var voiceStylesProblem: String? { get }
    var isRecording: Bool { get }
    var recordProgress: Double { get }
    var enrollTarget: EnrollTarget { get }
    var replayCollectedSeconds: Int { get }
    var replayMicName: String { get }
    var replayRunning: Bool { get }
    var replayProgress: Double { get }
    var replayLabel: String { get }
    var replayMessage: String? { get }
    var replayMissingModels: [String] { get }
    var replayReady: Bool { get }
    /// The app's version as shown in Settings and About.
    var versionText: String { get }

    func otherVoiceLikeness(_ id: String) -> Float?
    func otherVoiceUse(_ id: String) -> GateRules.OtherVoiceUse?
    /// Every speaking style on one mic, recorded or not, with its state in words.
    func voiceStyleRows(micUID: String) -> [VoiceStyleRow]

    // Actions.
    func openMicPrivacySettings()
    func openAccessibilitySettings()
    func showTraining(otherVoice: Bool)
    /// The training window, open on one speaking style.
    func showStyleTraining(_ kind: VoiceStyleKind)
    /// The training window's What to record: his own voice (nil) or a style.
    func chooseWhatToRecord(_ kind: VoiceStyleKind?)
    func deleteVoiceStyle(_ kind: VoiceStyleKind, micUID: String)
    func showSettings()
    func showAbout()
    func renameOtherVoice(_ id: String, to label: String)
    func deleteOtherVoice(_ id: String)
    func startEnrollment()
    func cancelEnrollment()
    /// Deletes one mic's main training (Settings, or the training window for the mic in use).
    func deleteVoiceSample(micUID: String)
    func refreshReplayModelStatus()
    func chooseFolderAndStartReplayReport()
    func cancelReplayReport()
    func copyDiagnostics()
    func saveDiagnostics()
}

extension SoloModel {
    /// The "Only my voice" row's "i" (the panel and its review render read this one text).
    var onlyMyVoiceInfo: String {
        SoloText.onlyMyVoiceInfo(trainedOn: hasVoiceSample ? activeInputName : nil, on: onlyMyVoice,
                                 modeTitle: isolationMode.title, modeCaption: isolationMode.caption)
    }
}

extension AppController: SoloModel {
    var versionText: String { Self.appVersion }

    func showTraining(otherVoice: Bool) { EnrollmentWindow.show(controller: self, otherVoice: otherVoice) }
    func showStyleTraining(_ kind: VoiceStyleKind) { EnrollmentWindow.show(controller: self, style: kind) }
    func showSettings() { SettingsWindow.show(controller: self) }
    func showAbout() { AboutPanel.show(version: versionText) }

    func chooseFolderAndStartReplayReport() {
        if let folder = ReplayReportPanel.chooseFolder() { startReplayReport(folder: folder) }
    }

    func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(diagnosticsReport(fullLog: false), forType: .string)
    }

    func saveDiagnostics() { DiagnosticsExport.save(diagnosticsReport(fullLog: true), name: "diagnostics") }
}

/// The standard About window, with Solo's full title, the version and the fork's credit.
@MainActor
enum AboutPanel {
    static func show(version: String) {
        let credit = NSAttributedString(string: SoloText.credit, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: SoloText.fullTitle,
            .applicationVersion: version,
            // The build number would repeat the version; leave it out.
            .version: "",
            .credits: credit,
        ])
    }
}

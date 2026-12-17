import Foundation

/// The voice matcher (speaker embedding model) and every value that depends on it, in one place
/// (1.7.0). Scores from different models aren't comparable, so the thresholds, the first-match bar
/// and the guards' likeness lines belong to the model, not to the rules. Pure: no models, no audio,
/// so the test benches compile it alone.
///
/// 1.7.0 switched from WeSpeaker ResNet34 (1.6.3 and earlier) to NVIDIA NeMo TitaNet-small
/// (Caleb, 17 Dec 2026, plan `docs/superpowers/plans/2026-12-17-voice-match-1.7.0.md`). The ResNet
/// values are kept as data only, for documentation and tests; nothing loads them.
struct SpeakerModelSpec: Equatable {
    /// Stored in every voice profile (`VoiceProfile.model`): a profile is used only by its own model.
    let id: String
    /// For the log and the notes.
    let displayName: String
    /// The model file in the app bundle. A new name per model on purpose: no copy of another
    /// model's file (an old dev checkout, the 1.6.x replay download, a 1.6.3 bundle) can ever be
    /// loaded as this one.
    let fileName: String
    /// Folder for this model's voice profiles, inside the app's data folder. Never starts with
    /// `other-voice-`, so the 1.6.3 clean-up sweep can't remove it.
    let profileFolder: String
    /// Numbers per voice. A loaded model that gives another count is refused (`SpeakerEmbedder`).
    let dim: Int

    // Personal threshold: his training's low tenth (10th percentile of his own 1 s windows)
    // minus the margin, kept between the floor and the ceiling (`personalThreshold`).
    let thresholdMargin: Float
    let thresholdFloor: Float
    let thresholdCeiling: Float
    /// While other voices are trained, the first voice match of a fresh stretch needs only this
    /// (`GateRules.matchThreshold`).
    let firstMatchBarWithOthers: Float
    /// A window counts as him only if his score is no more than this below the best colleague's
    /// (`GateRules.otherVoiceMargin`).
    let vetoMargin: Float
    /// Vetoed windows in a row that end a confirmed stretch (`GateRules.confirmationLapseWindows`).
    let confirmationLapseWindows: Int
    /// A colleague profile this like his own is never used (`GateRules.tooLikeOwner`).
    let tooLikeOwner: Float
    /// Share of his training windows a colleague may veto (`GateRules.maxOwnerVetoShare`).
    let maxOwnerVetoShare: Float
    /// A speaking style less like his main training than this isn't him (`GateRules.styleUse` (a)).
    let styleMinLikeness: Float
    /// A style's similarity counts toward his score only at or above this (`GateRules.ownerScore`);
    /// his main training always counts, against his own threshold.
    let styleBar: Float
    /// Share of a colleague's windows a style may credit, or of a style's windows a colleague may
    /// mute (`GateRules.styleUse` (b) and (c)).
    let maxStyleShare: Float

    /// The speaker gate's threshold for one training (the single rule; `VoiceProfile.threshold`).
    func personalThreshold(low: Float) -> Float {
        min(thresholdCeiling, max(thresholdFloor, low - thresholdMargin))
    }

    /// This model's profile folder inside a data folder.
    func profileDirectory(in base: URL) -> URL {
        base.appendingPathComponent(profileFolder, isDirectory: true)
    }

    /// NVIDIA NeMo TitaNet-small (sherpa-onnx release copy `nemo_en_titanet_small.onnx`), 1.7.0.
    /// Evidence: the 17 Dec offline harness on his real recordings (plan section 0). His training:
    /// median 0.612, low tenth 0.469, so 0.369. Colleagues' 1 s windows: maximum 0.355 (the floor
    /// keeps untrained colleagues out); at 0.40 he loses 17% (the ceiling). The harness tested the
    /// 1.6.3 rules shifted by +0.083, so the first-match bar 0.30 was 0.217 in raw TitaNet scores;
    /// the veto margin and the lapse were tested unchanged. Confirmed by the controller's
    /// measurements (17 Dec 2026): first-match bar 0.22, margin 0.10 (ceiling 0.40),
    /// `tooLikeOwner` 0.75 and `styleMinLikeness` 0.45 (at least the most similar colleague's
    /// likeness 0.322 plus 0.10) confirmed. Style bar 0.42 (controller ruling, same day): without
    /// it, styles let untrained voices through 4.6 to 12.9% of the time (up to 17% when closer);
    /// with it the untrained leak stays at the no-styles level (1.47%, at most 3.7% at +6 dB).
    static let titanetSmall = SpeakerModelSpec(
        id: "titanet-small", displayName: "TitaNet-small", fileName: "speaker-titanet-small.onnx",
        profileFolder: "profiles-titanet-small", dim: 192,
        thresholdMargin: 0.10, thresholdFloor: 0.35, thresholdCeiling: 0.40,
        firstMatchBarWithOthers: 0.22, vetoMargin: -0.05, confirmationLapseWindows: 2,
        tooLikeOwner: 0.75, maxOwnerVetoShare: 0.02, styleMinLikeness: 0.45, styleBar: 0.42, maxStyleShare: 0.02)

    /// WeSpeaker ResNet34 VoxCeleb, used until 1.6.3 (its profiles sat at the top level of the data
    /// folder, version 2, with no model recorded). Data only. It had no speaking styles: a
    /// `styleMinLikeness` and a `styleBar` of 1 would refuse or ignore every style if it were ever
    /// made current.
    static let resnet34 = SpeakerModelSpec(
        id: "resnet34", displayName: "WeSpeaker ResNet34", fileName: "speaker.onnx",
        profileFolder: "", dim: 256,
        thresholdMargin: 0.10, thresholdFloor: 0.35, thresholdCeiling: 0.45,
        firstMatchBarWithOthers: 0.30, vetoMargin: -0.05, confirmationLapseWindows: 2,
        tooLikeOwner: 0.75, maxOwnerVetoShare: 0.02, styleMinLikeness: 1, styleBar: 1, maxStyleShare: 0.02)

    /// The model the app loads.
    static let current = titanetSmall
}

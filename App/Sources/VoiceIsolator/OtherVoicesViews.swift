import SwiftUI

/// One other voice as Settings shows it (1.5.0).
struct OtherVoiceRow: Identifiable, Equatable {
    var id: String
    var label: String
    var check: VoiceCheck?
    /// Similarity of its profile to his own; nil until both are known.
    var likeness: Float?
    /// Whether the gate may use it, and if not why (`GateRules.use`); nil until checked.
    var use: GateRules.OtherVoiceUse?
    /// His own voice is trained on this mic (else nothing can be compared or used).
    var ownerTrained: Bool
}

/// Settings > Voice training: "Other voices to reject" for the mic in use. Plain values and
/// actions, so it renders off-screen without the app.
struct OtherVoicesPart: View {
    let micName: String
    let rows: [OtherVoiceRow]
    /// The chosen way of keeping others out uses them (the speaker gates).
    let modeUsesThem: Bool
    let modeTitle: String
    /// Why other voices can't be used or changed right now (an unreadable list, an import
    /// holding the folder); nil normally.
    var problem: String? = nil
    let rename: (String, String) -> Void
    let delete: (String) -> Void
    let train: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                SettingsLabel(micName.isEmpty ? "Other voices to reject" : "Other voices to reject on \(micName)",
                              "person.2.slash").bold()
                InfoButton(text: "Train colleagues who talk near you. A voice that sounds closer to one of them than to you "
                           + "is kept out; once you're talking, your own words come first. Each recording stays on this Mac; delete it any time.",
                           topic: "other voices to reject")
            }
            if let problem {
                Text(problem)
                    .font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !modeUsesThem {
                Text("Only the speaker gates use these. You're on \(modeTitle), so they aren't used right now.")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if rows.isEmpty && problem == nil {
                Text("None yet.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                OtherVoiceRowView(row: row, rename: rename, delete: delete)
            }
            HStack {
                Button("Train another voice...", action: train)
                    .disabled(rows.count >= OtherVoices.maxPerMic || micName.isEmpty || problem != nil)
                if rows.count >= OtherVoices.maxPerMic {
                    Text("Up to \(OtherVoices.maxPerMic) per mic, counting ones not in use. Delete one to add another.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct OtherVoiceRowView: View {
    let row: OtherVoiceRow
    let rename: (String, String) -> Void
    let delete: (String) -> Void
    @State private var text = ""
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                TextField("Name", text: $text)
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                    .focused($editing)
                    .onSubmit { commit() }
                    .help("A name to tell them apart. Stays on this Mac; never written to the log.")
                    .accessibilityLabel("Name of this voice")
                Spacer()
                Button("Delete", role: .destructive) { delete(row.id) }
                    .accessibilityLabel("Delete \(row.label)")
            }
            status
        }
        .padding(.vertical, 2)
        .onAppear { text = row.label }
        .onChange(of: row.label) { text = $0 }
        // Saved when he clicks away too, not only on Enter (review M9).
        .onChange(of: editing) { if !$0 { commit() } }
        .onDisappear { commit() }
    }

    private func commit() {
        if text != row.label { rename(row.id, text) }
    }

    @ViewBuilder
    private var status: some View {
        switch row.check {
        case nil, .checking?:
            Text("Checking the recording...").font(.caption).foregroundStyle(.secondary)
        case let .failed(reason)?:
            Text("Not used: \(reason)")
                .font(.caption).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        case let .ready(p)?:
            VStack(alignment: .leading, spacing: 1) {
                Text(String(format: "Recognises them: %@ (%.2f typical, %.2f low)", p.quality.rawValue, p.matchMedian, p.matchLow))
                    .font(.caption)
                    .foregroundStyle(p.quality == .poor ? Color.red : (p.quality == .fair ? Color.orange : SoloStyle.green))
                Text(useLine)
                    .font(.caption).foregroundStyle(row.use == .usable || row.use == nil ? Color.secondary : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var likeText: String { row.likeness.map { String(format: " Likeness to you %.2f.", $0) } ?? "" }

    private var useLine: String {
        switch row.use {
        case nil: return "Comparing with your voice..."
        case .usable?: return "In use." + likeText
        case .noOwnerVoice?:
            return row.ownerTrained ? "Comparing with your voice..." : "Not used until your own voice is trained on this mic."
        case .poorQuality?: return "Not used: the recording is too weak. Record again with them talking the whole time."
        case let .tooLikeYou(l)?:
            return String(format: "Not used: sounds too much like you (%.2f). Record again while you stay silent.", l)
        case let .vetoesYou(share)?:
            return String(format: "Not used: it would mute %.0f%% of your own training. Record again while you stay silent.", share * 100)
        case .wrongSize?: return "Not used: it can't be compared with your training. Retrain your voice, then this one."
        }
    }
}

/// The training window when it records an other voice (1.5.0): same flow as his own training
/// (30 s on his mic, same checks), different instructions. Plain values and actions, so it
/// renders off-screen without the app.
struct OtherVoiceEnrollmentContent: View {
    let micName: String
    /// Recording length (the app's `AppController.enrollSeconds`).
    let seconds: Int
    @Binding var label: String
    let inputLevel: Float
    let peakHold: Float
    let clipped: Bool
    let isRecording: Bool
    let progress: Double
    let message: String?
    let atCap: Bool
    /// The recording just made is being checked (a few seconds); nothing is saved yet.
    var checking = false
    let start: () -> Void
    let cancel: () -> Void

    private let script = """
    "We've got the team catch-up at ten, then I'm out for lunch. If anyone needs the \
    figures from last week, they're in the shared folder under this month. I still have to \
    call the printer about the brochures, and someone should water the plants before Friday."
    """

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Record a colleague's voice").font(.title2).bold()
            Text("So the app can keep them out, it records \(seconds) seconds of them talking, "
                 + "through your mic. The recording stays on this Mac and you can delete it any time in Settings.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 8) {
                step("person.wave.2", "Ask them to talk normally for the whole \(seconds) seconds, from where they usually sit or stand. Not into your mic.")
                step("speaker.slash", "Stay silent yourself. If your voice gets in, the app won't use the recording.")
                Text("They can read this, or just chat about anything:").font(.caption).foregroundStyle(.secondary)
                Text(script).font(.callout).italic()
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))

            HStack {
                Text("Name")
                TextField("Colleague 1", text: $label)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                    .disabled(isRecording)
                    .accessibilityLabel("Name of this voice")
                Text("Only on this Mac.").font(.caption).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                MicLevelRow(label: "Mic", level: inputLevel, peakHold: peakHold, clipped: clipped)
                (Text("Recording from ") + Text(micName).bold()
                    + Text(verbatim: ". Their voice will look quieter than yours does: that's expected."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if isRecording {
                ProgressView(value: progress) {
                    Text("Recording... you stay silent, they keep talking")
                }
            }
            if let message {
                Text(message).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                if isRecording {
                    Button("Cancel", action: cancel)
                } else {
                    Button("Start recording", action: start)
                        .keyboardShortcut(.defaultAction)
                        .disabled(atCap || checking)
                }
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private func step(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).frame(width: 22).accessibilityHidden(true)
            Text(text)
        }
    }
}

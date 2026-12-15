import SwiftUI

/// Settings section for the F18 tail-saver. Takes plain values, so it renders off-screen
/// without the app's controller.
struct DictationKeySection: View {
    @Binding var isOn: Bool
    let state: DictationKeyState
    let openAccessibilitySettings: () -> Void

    var body: some View {
        Section("Dictation key") {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Hold F18 until dictation audio is delivered", isOn: $isOn)
                Text("When F18 stops dictation, the app passes it on once your last words have reached the dictating app (at most 2 s later).")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isOn && (state == .notResponding || state == .indicatorNotFound) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(state == .notResponding
                          ? "Raycast didn't respond to the held F18; passing F18 straight through"
                          : "Can't see Raycast's dictation indicator; F18 not held",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(state == .notResponding
                         ? "Until you quit and reopen Mac Voice Isolator, F18 goes straight to the dictating app, so the end of a dictation can be cut off again."
                         : "F18 goes straight to the dictating app, so the end of a dictation can be cut off again. Holding resumes by itself once Raycast's indicator is seen during a dictation.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if isOn {
                LabeledContent("Accessibility") {
                    Label(statusText, systemImage: state == .active ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(state == .active ? Color.green : Color.orange)
                }
                if state != .active {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(state == .failed
                             ? "macOS didn't let the app watch the F18 key, so F18 works as before. Turning Mac Voice Isolator off and on again in the Accessibility list usually fixes it."
                             : "Until Mac Voice Isolator is allowed in Accessibility, F18 works as before.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Accessibility Settings...", action: openAccessibilitySettings)
                    }
                }
            }
        }
    }

    private var statusText: String {
        switch state {
        case .active: return "Allowed"
        case .failed: return "Allowed, but not working"
        case .needsPermission, .off, .notResponding, .indicatorNotFound: return "Not allowed"
        }
    }
}

/// The panel's small captions under the status line (1.4.1): what F18 does now, and an orange
/// note while the raw mic stands in for late processing. Plain values, so it renders off-screen.
struct PanelStatusCaptions: View {
    let f18: String
    let busy: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if busy {
                Text(BusyCaption.text)
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(f18)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

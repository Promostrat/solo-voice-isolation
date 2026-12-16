import SwiftUI

/// Settings section for the F18 tail-saver. Takes plain values, so it renders off-screen
/// without the app's controller.
struct DictationKeySection: View {
    @Binding var isOn: Bool
    let state: DictationKeyState
    let openAccessibilitySettings: () -> Void

    var body: some View {
        Section {
            Toggle(isOn: $isOn) {
                SettingsLabel("Hold F18 until dictation audio is delivered", "keyboard")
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
                         ? "Until you quit and reopen \(SoloText.appName), F18 goes straight to the dictating app, so the end of a dictation can be cut off again."
                         : "F18 goes straight to the dictating app, so the end of a dictation can be cut off again. Holding resumes by itself once Raycast's indicator is seen during a dictation.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if isOn {
                LabeledContent {
                    Label(statusText, systemImage: state == .active ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(state == .active ? SoloStyle.green : Color.orange)
                } label: {
                    SettingsLabel("Accessibility", "accessibility")
                }
                if state != .active {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(state == .failed
                             ? "macOS didn't let the app watch the F18 key, so F18 works as before. Turning \(SoloText.appName) off and on again in the Accessibility list usually fixes it."
                             : "Until \(SoloText.appName) is allowed in Accessibility, F18 works as before.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Accessibility Settings...", action: openAccessibilitySettings)
                    }
                }
            }
        } header: {
            SectionHeader("Dictation key",
                          info: "When F18 stops dictation, \(SoloText.appName) passes it on once your last words have "
                              + "reached the dictating app (at most 2 s later).")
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
/// note while the raw mic stands in for late processing; first, a grey note on the status itself
/// when it has one ("Filtering for the meters; no app is using Solo", 1.6.1). Plain values, so it
/// renders off-screen.
struct PanelStatusCaptions: View {
    var note: String? = nil
    let f18: String
    let busy: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let note {
                Text(note)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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

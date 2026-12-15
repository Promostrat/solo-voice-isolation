import SwiftUI

/// What the F18 setting is doing (1.4.0).
enum DictationKeyState: Equatable {
    /// The setting is off: F18 goes straight to the dictating app.
    case off
    /// On, but Accessibility isn't allowed, so no tap: F18 works as before.
    case needsPermission
    /// On and the tap is installed.
    case active
    /// Allowed, but macOS refused the tap: F18 works as before.
    case failed
    /// A held F18 didn't stop the dictating app: F18 passes straight through until the app
    /// restarts.
    case notResponding

    var logText: String {
        switch self {
        case .off: return "off"
        case .needsPermission: return "needs Accessibility permission (F18 passes straight through)"
        case .active: return "on"
        case .failed: return "couldn't watch the key (F18 passes straight through)"
        case .notResponding: return "Raycast didn't respond to the held F18; passing F18 straight through"
        }
    }
}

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
            if isOn && state == .notResponding {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Raycast didn't respond to the held F18; passing F18 straight through",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Until you quit and reopen Mac Voice Isolator, F18 goes straight to the dictating app, so the end of a dictation can be cut off again.")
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
        case .needsPermission, .off, .notResponding: return "Not allowed"
        }
    }
}

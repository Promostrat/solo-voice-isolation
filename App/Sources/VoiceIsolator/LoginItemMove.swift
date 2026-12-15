import Foundation

/// When Launch at Login should be re-registered at this copy of the app (Solo rebrand:
/// "Mac Voice Isolator.app" became "Solo.app", installed by delete-and-copy, so the login item
/// can still read "on" while it points at the deleted bundle). Pure; AppController supplies the
/// login item's state, the recorded path and the file check. Tested by
/// Tests/login_item_move_test.swift.
enum LoginItemMove {
    /// Move only when all three hold: it's on (never turns it on); the copy it was registered
    /// from is unknown (a build from before the path was recorded) or no longer exists; and this
    /// copy is in /Applications. So a dev build, or a second copy launched from elsewhere, never
    /// takes the login item from the installed app.
    static func needsMove(enabled: Bool, registeredPath: String?, currentPath: String,
                          pathExists: (String) -> Bool) -> Bool {
        guard enabled, isInApplications(currentPath) else { return false }
        guard let registeredPath else { return true }
        return !pathExists(registeredPath)
    }

    /// An app inside /Applications (after resolving "..", so a path can't leave it).
    static func isInApplications(_ path: String) -> Bool {
        let standard = (path as NSString).standardizingPath
        return standard.hasPrefix("/Applications/") && standard.count > "/Applications/".count
    }
}

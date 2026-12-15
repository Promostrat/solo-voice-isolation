// Unit test for when Launch at Login follows the app to a new location (Solo rebrand:
// "Mac Voice Isolator.app" became "Solo.app"). Pure, no login item is touched:
//   swiftc -parse-as-library App/Sources/VoiceIsolator/LoginItemMove.swift \
//     Tests/login_item_move_test.swift -o /tmp/login_item_move_test && /tmp/login_item_move_test
// The rule: move only when it's on, the recorded copy is unknown or gone, and this copy is in
// /Applications. A dev build or a second copy launched elsewhere never takes the login item.
import Foundation

@main
enum LoginItemMoveTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        }
    }

    static func main() {
        let installed = "/Applications/Solo.app"
        let oldName = "/Applications/Mac Voice Isolator.app"
        let second = "/Applications/Other/Solo.app"
        let devBuild = "/Users/example/solo/build/Solo.app"
        func move(enabled: Bool = true, recorded: String?, current: String, existing: Set<String>) -> Bool {
            LoginItemMove.needsMove(enabled: enabled, registeredPath: recorded, currentPath: current,
                                    pathExists: { existing.contains($0) })
        }

        // Nothing recorded (a build from before the path was kept): the installed copy takes it.
        check(move(recorded: nil, current: installed, existing: [installed]), "nil recorded path, in /Applications: move")
        // Recorded copy deleted (the rename's delete-and-copy): the installed copy takes it.
        check(move(recorded: oldName, current: installed, existing: [installed]), "recorded copy gone: move")
        // Recorded copy still there: it keeps the login item, whichever copy launched last.
        check(!move(recorded: installed, current: second, existing: [installed, second]), "recorded copy exists: no move")
        check(!move(recorded: installed, current: installed, existing: [installed]), "same copy: no move")
        // This copy isn't in /Applications (a dev build, a download folder): never takes it.
        check(!move(recorded: installed, current: devBuild, existing: [installed, devBuild]), "dev build launched: no move")
        check(!move(recorded: oldName, current: devBuild, existing: [devBuild]), "recorded gone, current a dev build: no move")
        check(!move(recorded: nil, current: devBuild, existing: [devBuild]), "nil recorded, dev build: no move")
        check(!move(recorded: nil, current: "/Applications Extra/Solo.app", existing: []), "look-alike folder isn't /Applications")
        check(!move(recorded: nil, current: "/Applications", existing: []), "the folder itself isn't an app in it")
        check(!move(recorded: nil, current: "/Applications/../tmp/Solo.app", existing: []), "a path that leaves /Applications")
        // Off: never turned on.
        check(!move(enabled: false, recorded: nil, current: installed, existing: [installed]), "disabled, nil recorded: no move")
        check(!move(enabled: false, recorded: oldName, current: installed, existing: [installed]), "disabled, recorded gone: no move")

        if failures > 0 {
            print("login_item_move_test: \(failures) failure(s)")
            exit(1)
        }
        print("login_item_move_test: all passed")
    }
}

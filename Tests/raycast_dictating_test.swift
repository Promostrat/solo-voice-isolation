// Unit test for the installer guard "is Raycast dictating right now?" (Solo rebrand): the
// `--raycast-dictating` answer from a window list, using the same rule the F18 tail-saver uses
// (RaycastHUD.isIndicator), and the exit codes the install and uninstall scripts read
// (App/Sources/VoiceIsolator/RaycastHUDWatcher.swift, DictationKey.swift; pure, no screen):
//   swiftc -parse-as-library App/Sources/VoiceIsolator/DictationKey.swift \
//     App/Sources/VoiceIsolator/RaycastHUDWatcher.swift Tests/raycast_dictating_test.swift \
//     -o /tmp/raycast_dictating_test && /tmp/raycast_dictating_test
// Window lists are written the way CGWindowListCopyWindowInfo returns them (owner pid, owner
// name, layer, bounds); no real window list is read.
import CoreGraphics
import Foundation

@main
enum RaycastDictatingTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        }
    }

    static func window(pid: Int, owner: String?, layer: Int, width: Double = 120, height: Double) -> [String: Any] {
        var w: [String: Any] = [
            kCGWindowOwnerPID as String: pid,
            kCGWindowLayer as String: layer,
            kCGWindowBounds as String: ["X": 600.0, "Y": 800.0, "Width": width, "Height": height],
        ]
        if let owner { w[kCGWindowOwnerName as String] = owner }
        return w
    }

    static func main() {
        typealias Check = RaycastDictatingCheck
        let raycast: Set<Int32> = [500]
        let desktop: [[String: Any]] = [
            window(pid: 90, owner: "Finder", layer: 0, width: 900, height: 600),
            window(pid: 91, owner: "Window Server", layer: 25, width: 1440, height: 24),
            window(pid: 500, owner: "Raycast", layer: 8, width: 750, height: 475), // Raycast's own window, not the indicator
        ]
        let hud = window(pid: 500, owner: "Raycast", layer: 101, height: 36)

        // Not dictating: nothing at layer 101 from Raycast.
        check(Check.answer(windowList: desktop, raycastPIDs: raycast) == .notDictating, "ordinary desktop: not dictating")
        check(Check.answer(windowList: [], raycastPIDs: raycast) == .notDictating, "no windows: not dictating")
        // Dictating: Raycast's 120x36 indicator at layer 101, and its first 10x10 frame.
        check(Check.answer(windowList: desktop + [hud], raycastPIDs: raycast) == .dictating, "indicator up: dictating")
        check(Check.answer(windowList: desktop + [window(pid: 500, owner: "Raycast", layer: 101, width: 10, height: 10)],
                           raycastPIDs: raycast) == .dictating, "first 10x10 frame: dictating")
        // Raycast's ids unknown (lookup failed): falls back to the owner name, like the tap's rule.
        check(Check.answer(windowList: desktop + [hud], raycastPIDs: []) == .dictating, "by owner name when ids unknown")
        // Not the indicator: another app at layer 101, or a tall Raycast window there.
        check(Check.answer(windowList: desktop + [window(pid: 77, owner: "Other", layer: 101, height: 36)],
                           raycastPIDs: raycast) == .notDictating, "another app's layer-101 window")
        check(Check.answer(windowList: desktop + [window(pid: 500, owner: "Raycast", layer: 101, width: 750, height: 400)],
                           raycastPIDs: raycast) == .notDictating, "a tall Raycast window isn't the indicator")
        // Can't tell: the window list couldn't be read (no window server, say). Never "not dictating".
        check(Check.answer(windowList: nil, raycastPIDs: raycast) == .unknown, "unreadable list: unknown")
        // Windows with missing fields are skipped, never crash, never count as the indicator.
        let broken: [[String: Any]] = [[kCGWindowLayer as String: 101], [kCGWindowOwnerName as String: "Raycast"]]
        check(Check.answer(windowList: broken, raycastPIDs: []) == .notDictating, "incomplete entries skipped")

        // One source of truth: the guard's rule is the tap's rule. Every window the tap's
        // RaycastHUD.isIndicator accepts, the guard counts, and only those.
        for layer in [8, 100, 101, 102] {
            for height in [0.0, 10, 36, 79, 80, 400] {
                for (pid, name) in [(500, "Raycast"), (77, "Raycast"), (77, "Other")] {
                    for pids in [raycast, Set<Int32>()] {
                        let tap = RaycastHUD.isIndicator(ownerPID: Int32(pid), ownerName: name, layer: layer,
                                                         height: height, raycastPIDs: pids)
                        let guardSays = Check.answer(windowList: [window(pid: pid, owner: name, layer: layer, height: height)],
                                                     raycastPIDs: pids) == .dictating
                        check(tap == guardSays, "guard agrees with the tap: layer \(layer) h \(height) pid \(pid) \(name) ids \(pids.count)")
                    }
                }
            }
        }

        // The live watcher's single look uses the same parsing (no second copy of the rule).
        check(RaycastHUDWatcher.indicatorPresent(in: RaycastHUDWatcher.screenWindows(desktop + [hud]), raycastPIDs: raycast),
              "watcher finds the indicator")
        check(!RaycastHUDWatcher.indicatorPresent(in: RaycastHUDWatcher.screenWindows(desktop), raycastPIDs: raycast),
              "watcher: no indicator")

        // Exit codes the scripts rely on: 0 not dictating, 1 dictating, 2 couldn't tell.
        check(Check.Answer.notDictating.exitCode == 0, "exit 0: not dictating")
        check(Check.Answer.dictating.exitCode == 1, "exit 1: dictating")
        check(Check.Answer.unknown.exitCode == 2, "exit 2: couldn't tell")
        check(Check.flag == "--raycast-dictating", "the flag the scripts pass")
        // Only the flag runs the check; a normal launch (or the import) doesn't.
        check(Check.isAsked(["/x/VoiceIsolator", "--raycast-dictating"]), "flag asked")
        check(!Check.isAsked(["/x/VoiceIsolator"]), "normal launch")
        check(!Check.isAsked(["/x/VoiceIsolator", "--import-other-voice", "a.wav"]), "import isn't the check")

        if failures > 0 {
            print("raycast_dictating_test: \(failures) failure(s)")
            exit(1)
        }
        print("raycast_dictating_test: all passed")
    }
}

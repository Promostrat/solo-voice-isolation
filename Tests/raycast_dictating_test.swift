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
        // An empty list is also "couldn't tell": a logged-in session always has windows (menu bar,
        // Dock), so an empty one means the list wasn't really read.
        check(Check.answer(windowList: [], raycastPIDs: raycast) == .unknown, "empty list: unknown")
        check(Check.answer(windowList: [], raycastPIDs: []) == .unknown, "empty list, no ids: unknown")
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

        // Exit codes the scripts rely on: 0 not dictating, 3 dictating, anything else couldn't
        // tell (2 from the check itself). Dictating isn't 1, which a crash or a failed exec can return.
        check(Check.Answer.notDictating.exitCode == 0, "exit 0: not dictating")
        check(Check.Answer.dictating.exitCode == 3, "exit 3: dictating")
        check(Check.Answer.unknown.exitCode == 2, "exit 2: couldn't tell")
        check(Set([Check.Answer.notDictating, .dictating, .unknown].map(\.exitCode)).count == 3, "three distinct codes")
        check(Check.flag == "--raycast-dictating", "the flag the scripts pass")
        // Only the flag runs the check; a normal launch (or the import) doesn't.
        check(Check.isAsked(["/x/VoiceIsolator", "--raycast-dictating"]), "flag asked")
        check(!Check.isAsked(["/x/VoiceIsolator"]), "normal launch")
        check(!Check.isAsked(["/x/VoiceIsolator", "--import-other-voice", "a.wav"]), "import isn't the check")

        // The whole entry point, with the window list and Raycast's ids handed in (production
        // passes the live ones). It must answer from these inputs through the fail-safe rule: a
        // version that took its own look (indicatorOnScreen, which reads an unreadable list as
        // "no indicator") would answer 0 for the unreadable and empty lists below.
        func run(_ list: [[String: Any]]?, _ pids: Set<Int32>) -> Int32? {
            Check.runIfAsked(["/x/VoiceIsolator", Check.flag],
                             inputs: Check.Inputs(windowList: { list }, raycastPIDs: { pids }, say: { _ in }))
        }
        check(run(nil, raycast) == 2, "run: unreadable list exits 2")
        check(run(nil, []) == 2, "run: unreadable list, no ids exits 2")
        check(run([], raycast) == 2, "run: empty list exits 2")
        check(run(desktop, raycast) == 0, "run: ordinary desktop exits 0")
        check(run(desktop + [hud], raycast) == 3, "run: indicator up exits 3")
        // Raycast's ids empty (not running, or the lookup failed): the owner name decides.
        check(run(desktop + [hud], []) == 3, "run: no ids, indicator by owner name exits 3")
        check(run(desktop, []) == 0, "run: no ids, no indicator exits 0")
        // Windows without an owner id: never matched by id; with no ids, by owner name only.
        let noPID: [String: Any] = [kCGWindowOwnerName as String: "Raycast", kCGWindowLayer as String: 101,
                                    kCGWindowBounds as String: ["X": 0.0, "Y": 0.0, "Width": 120.0, "Height": 36.0]]
        check(run(desktop + [noPID], raycast) == 0, "run: indicator-shaped window without owner id, ids known: 0")
        check(run(desktop + [noPID], []) == 3, "run: without owner id, no ids, Raycast by name: 3")
        var noPIDOther = noPID
        noPIDOther[kCGWindowOwnerName as String] = "Other"
        check(run(desktop + [noPIDOther], []) == 0, "run: without owner id, another app's name: 0")
        // Not asked: returns nil without reading the window list or Raycast's ids.
        var read = false
        let untouched = Check.Inputs(windowList: { read = true; return nil }, raycastPIDs: { read = true; return [] },
                                     say: { _ in read = true })
        check(Check.runIfAsked(["/x/VoiceIsolator"], inputs: untouched) == nil && !read, "not asked: nothing read or printed")

        if failures > 0 {
            print("raycast_dictating_test: \(failures) failure(s)")
            exit(1)
        }
        print("raycast_dictating_test: all passed")
    }
}

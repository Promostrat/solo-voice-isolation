// Unit test for when the real mic opens and which of its audio counts as dictation
// (App/Sources/VoiceIsolator/MicDemand.swift; pure, no audio):
//   swiftc -parse-as-library App/Sources/VoiceIsolator/MicDemand.swift Tests/mic_demand_test.swift \
//     -o /tmp/mic_demand_test && /tmp/mic_demand_test
import Foundation

@main
enum MicDemandTest {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String, line: Int = #line) {
        if !ok {
            failures += 1
            print("FAIL (line \(line)): \(what)")
        }
    }

    static func main() {
        demandRules()
        listenerCount()
        rawBlockRule()
        previewHold()
        listeningApps()
        readerSource()
        readerAppNames()
        if failures > 0 {
            print("mic_demand_test: \(failures) failure(s)")
            exit(1)
        }
        print("mic_demand_test: all passed")
    }

    static func demandRules() {
        // Nothing wants the mic: it stays closed.
        let none = MicDemand()
        check(!none.micNeeded, "mic closed when nothing needs it")
        check(!none.collectsDictation && !none.previewOnly, "idle collects nothing")

        // Panel or Settings open, no app: mic opens for levels only, never collected.
        let preview = MicDemand(previewOpen: true)
        check(preview.micNeeded, "preview opens the mic")
        check(preview.previewOnly, "preview without an app is preview only")
        check(!preview.collectsDictation, "preview audio is never collected for the replay report")

        // An app starts listening while the panel is open: that audio is dictation.
        let dictating = MicDemand(appListening: true, previewOpen: true)
        check(dictating.micNeeded && dictating.collectsDictation, "dictation with the panel open is collected")
        check(!dictating.previewOnly, "an app listening is not preview only")

        // Training window open, no app: mic on for training, not collected, not "preview only"
        // (the panel shouldn't say it closes with the panel).
        let training = MicDemand(enrollmentWindowOpen: true, previewOpen: true)
        check(training.micNeeded && !training.collectsDictation, "training window opens the mic, collects nothing")
        check(!training.previewOnly, "training window open is not preview only")

        // App alone: as before.
        let app = MicDemand(appListening: true)
        check(app.micNeeded && app.collectsDictation && !app.previewOnly, "app listening: mic on, collected")

        // F18 start pressed (1.4.0): the mic opens before the app listens, collects nothing,
        // and isn't "preview only" (the panel shouldn't say it closes with the panel).
        let warming = MicDemand(prewarm: true)
        check(warming.micNeeded, "F18 start opens the mic ahead of the app")
        check(!warming.collectsDictation && !warming.previewOnly, "warm-up audio isn't dictation or preview")
        check(MicDemand(appListening: true, prewarm: true).collectsDictation, "once the app listens it is dictation")
        check(MicDemand.prewarmSeconds >= 2 && MicDemand.prewarmSeconds <= 5, "warm-up lasts a few seconds: \(MicDemand.prewarmSeconds)")
    }

    static func listenerCount() {
        check(!MicDemand.appListening(virtualMicPresent: false, users: 3), "no virtual mic: nobody listens")
        check(!MicDemand.appListening(virtualMicPresent: true, users: 0), "zero listeners")
        check(MicDemand.appListening(virtualMicPresent: true, users: 2), "two listeners")
        check(MicDemand.appListening(virtualMicPresent: true, users: nil), "old driver can't say: assume listening")
    }

    static func rawBlockRule() {
        check(MicDemand.keepsRawBlock(collectingDictation: true, enrolling: false), "dictation block kept")
        check(!MicDemand.keepsRawBlock(collectingDictation: false, enrolling: false), "preview block dropped")
        check(!MicDemand.keepsRawBlock(collectingDictation: true, enrolling: true), "training recording never kept")
        check(!MicDemand.keepsRawBlock(collectingDictation: false, enrolling: true), "training preview never kept")
    }

    static func previewHold() {
        var h = PreviewHold()
        check(h.set(.panel, visible: false) == .none, "hiding something never shown does nothing")
        check(!h.isOn, "starts off")

        // Open: on at once. Close: asks for a delayed check.
        check(h.set(.panel, visible: true) == .turnedOn, "panel open turns the preview on at once")
        check(h.set(.panel, visible: true) == .none, "repeated open is a no-op")
        check(h.set(.panel, visible: false) == .scheduleClose, "panel close schedules the delayed close")
        check(h.isOn, "still on during the close delay")

        // Reopened within the delay: the pending check finds it showing and keeps it on.
        check(h.set(.panel, visible: true) == .none, "reopen within the delay doesn't restart audio")
        check(!h.closeIfStillHidden(), "stale close check does nothing while the panel shows")
        check(h.isOn, "still on after a stale check")

        // Panel and Settings: on until both are gone.
        check(h.set(.settings, visible: true) == .none, "settings joins the open preview")
        check(h.set(.panel, visible: false) == .none, "closing the panel with Settings open keeps it on")
        check(!h.closeIfStillHidden(), "no close while Settings shows")
        check(h.set(.settings, visible: false) == .scheduleClose, "last window closing schedules the close")
        check(h.closeIfStillHidden(), "close check turns it off once nothing shows")
        check(!h.isOn, "off")
        check(!h.closeIfStillHidden(), "a second check is a no-op")

        // Every open-then-close cycle ends off: it can't stay on by itself.
        for i in 0 ..< 50 {
            let source: PreviewSource = i % 2 == 0 ? .panel : .settings
            check(h.set(source, visible: true) == .turnedOn, "cycle \(i) opens")
            check(h.set(source, visible: false) == .scheduleClose, "cycle \(i) schedules close")
            check(h.closeIfStillHidden(), "cycle \(i) closes")
        }
        check(!h.isOn && h.showing.isEmpty, "off after many cycles")
    }

    /// 1.6.1 (owner's choice, 16 Dec): the green status names the app(s) reading Solo's mic, from
    /// macOS's list of reading processes. Synthetic pids and names.
    static func listeningApps() {
        let names: [Int32: String] = [101: "Raycast", 202: "Zoom", 303: "Discord", 404: "Raycast"]
        let lookup: (Int32) -> String? = { names[$0] }
        check(ListeningApps.status(pids: [101], name: lookup) == "Raycast listening", "one app")
        check(ListeningApps.status(pids: [202, 101], name: lookup) == "Raycast and Zoom listening",
              "two apps, in name order: \(ListeningApps.status(pids: [202, 101], name: lookup))")
        check(ListeningApps.status(pids: [101, 202, 303], name: lookup) == "3 apps listening", "three apps")
        // Two processes of one app (a helper) are one app.
        check(ListeningApps.status(pids: [101, 404], name: lookup) == "Raycast listening", "one app, two processes")
        // Processes without an app name (system helpers, daemons) are left out; none known: plain.
        check(ListeningApps.status(pids: [101, 999], name: lookup) == "Raycast listening", "an unnamed helper left out")
        check(ListeningApps.status(pids: [999], name: lookup) == "Listening", "names unknown")
        check(ListeningApps.status(pids: [], name: lookup) == "Listening", "nobody reads yet (F18 warm-up, training)")
        check(ListeningApps.status(pids: nil, name: lookup) == "Listening", "macOS can't say (driver count only)")
        // Empty names count as unknown.
        check(ListeningApps.status(pids: [5], name: { _ in "" }) == "Listening", "empty name")
        listeningNamesRetry()
    }

    /// 1.6.2: the driver's count can read back empty (seen after an app-only install, the
    /// driver's device removed and re-added without an audio restart). macOS's list of reading
    /// apps is then used on its own; only when neither can say is the count unknown (mic stays open).
    static func readerSource() {
        let both = VirtualMicReaders.decide(driverCount: 2, macOSPids: [101])
        check(both.count == 1 && both.pids == [101] && both.source == .macOS,
              "both known: macOS's list wins (\(both))")
        let driverOnly = VirtualMicReaders.decide(driverCount: 1, macOSPids: nil)
        check(driverOnly.count == 1 && driverOnly.pids == nil && driverOnly.source == .driver,
              "driver only: its count, no pids (\(driverOnly))")
        let macOSOnly = VirtualMicReaders.decide(driverCount: nil, macOSPids: [101, 202])
        check(macOSOnly.count == 2 && macOSOnly.pids == [101, 202] && macOSOnly.source == .macOS,
              "driver count unavailable: macOS's list used (\(macOSOnly))")
        let nobodyMacOSOnly = VirtualMicReaders.decide(driverCount: nil, macOSPids: [])
        check(nobodyMacOSOnly.count == 0 && nobodyMacOSOnly.source == .macOS,
              "driver count unavailable, macOS sees nobody: 0, so the mic can close (\(nobodyMacOSOnly))")
        check(!MicDemand.appListening(virtualMicPresent: true, users: nobodyMacOSOnly.count),
              "macOS sees nobody: no app listening")
        let neither = VirtualMicReaders.decide(driverCount: nil, macOSPids: nil)
        check(neither.count == nil && neither.pids == nil && neither.source == .unknown,
              "neither can say: unknown (\(neither))")
        check(MicDemand.appListening(virtualMicPresent: true, users: neither.count),
              "neither can say: mic stays open (fail-safe)")
    }

    /// 1.6.2 (Caleb's live test, 16 Dec 2026): Zoom showed as "zoom.us" and Google Meet in Chrome
    /// (read by a Chrome helper macOS gives no running app for) as plain "Listening".
    static func readerAppNames() {
        let own = "/Applications/Solo.app"
        let ids = ["/Applications/zoom.us.app": "us.zoom.xos",
                   "/Applications/Google Chrome.app": "com.google.Chrome"]
        let bundleID: (String) -> String? = { ids[$0] }
        func name(_ path: String) -> String? {
            ReaderAppName.name(executablePath: path, ownBundlePath: own, bundleID: bundleID)
        }
        let zoom = name("/Applications/zoom.us.app/Contents/MacOS/zoom.us")
        check(zoom == "Zoom", "Zoom by its bundle id, not \"zoom.us\" (\(String(describing: zoom)))")
        let chrome = name("/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/159.0.8154.59/Helpers/Google Chrome Helper (Aperitif).app/Contents/MacOS/Google Chrome Helper (Aperitif)")
        check(chrome == "Google Chrome", "a Chrome helper is named after the outermost app (\(String(describing: chrome)))")
        check(name("/Applications/Solo.app/Contents/MacOS/VoiceIsolator") == nil, "Solo itself is unnamed")
        check(name("/Applications/Solo.app/Contents/Helpers/Some Helper.app/Contents/MacOS/Some Helper") == nil,
              "anything inside Solo is unnamed")
        check(name("/usr/libexec/some-daemon") == nil, "a system daemon (no .app) is unnamed")
        check(name("/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU") == nil,
              "WebKit's GPU process (no .app) is unnamed")
        check(name("/Applications/Unknown Thing.app/Contents/MacOS/Unknown Thing") == "Unknown Thing",
              "no bundle id: the app's file name")
        check(name("/Applications/Solo Extra.app/Contents/MacOS/x") == "Solo Extra", "a sibling named like Solo is not Solo")
        // A running app (NSRunningApplication known) gets the same friendly override.
        check(ReaderAppName.friendlyName(bundleID: "us.zoom.xos") == "Zoom", "Zoom's friendly name")
        check(ReaderAppName.friendlyName(bundleID: "com.google.Chrome") == nil, "no override for others")
        check(ReaderAppName.friendlyName(bundleID: nil) == nil, "no bundle id: no override")
    }

    /// Review m5: a reading process macOS can't name yet (an app just launching) isn't cached as
    /// unnamed: the same list is looked up again on the next check, a few times at most (a
    /// daemon never gets a name), and a fully named list is looked up once.
    static func listeningNamesRetry() {
        var known: [Int32: String] = [:]
        var lookups = 0
        let lookup: (Int32) -> String? = { lookups += 1; return known[$0] }
        var cache = ListeningNames()
        let first = cache.update(pids: [101], name: lookup)
        check(first?.text == "Listening" && first?.retry == true, "unnamed reader: plain status, look again (\(String(describing: first)))")
        known[101] = "Raycast"
        let again = cache.update(pids: [101], name: lookup)
        check(again?.text == "Raycast listening", "same list looked up again once named: \(String(describing: again))")
        check(again?.retry == false, "all named: no more looking")
        let before = lookups
        check(cache.update(pids: [101], name: lookup) == nil && lookups == before, "a named list isn't looked up again")

        // A process that never gets a name stops being retried after a few tries.
        var daemon = ListeningNames()
        var tries = 0
        while let r = daemon.update(pids: [999], name: { _ in nil }), r.retry, tries < 100 { tries += 1 }
        check(tries == ListeningNames.maxRetries, "retries for an unnamed process: \(tries), \(ListeningNames.maxRetries) expected")
        check(daemon.update(pids: [999], name: { _ in nil }) == nil, "given up: no more lookups for that list")
        // A new list starts over.
        let changed = daemon.update(pids: [999, 101], name: { $0 == 101 ? "Raycast" : nil })
        check(changed?.text == "Raycast listening" && changed?.retry == true, "a new list is looked up: \(String(describing: changed))")
        // macOS can't say (nil): nothing to retry.
        var none = ListeningNames()
        check(none.update(pids: nil, name: lookup)?.retry == false, "no list: nothing to retry")
        check(none.update(pids: nil, name: lookup) == nil, "no list again: unchanged")
    }
}

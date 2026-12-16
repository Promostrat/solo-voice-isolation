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
    }
}

import CAudioIO
import Foundation

/// What the processing thread should do. Copied under a lock by the thread.
struct ProcessingOptions: Equatable {
    var enabled = true          // false = plain pass-through
    var removeNoise = true      // DPDFNet
    var onlyMyVoice = false     // needs a voice sample
    var isolation = IsolationMode.voiceFilter   // how "Only my voice" works
    var chunkMs = 40
    var outputGainDB: Float = 0
}

// `ModelFiles` (the model files shipped inside the app bundle) is in SherpaModels.swift since
// 1.7.0, so its choice of voice matcher file can be tested on its own.

/// Keeps loaded models alive between pipeline runs. The app closes the real mic
/// whenever no app listens to the virtual mic, so without this every Raycast
/// dictation or call start would reload VoxLock (~0.9 s on an M1 Pro) and lose
/// the first words. Only one Processor runs at a time; it checks the models out
/// while it runs and checks them back in when it stops. (Promostrat fork.)
final class ModelCache {
    /// VoxLock needs several threads to run in real time: on an M1 Pro, one
    /// thread takes 140% of real time at 40 ms, four take about 60%.
    static let voiceThreads = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
    /// The gate models are small: one thread each, on the processing thread itself.
    static let gateThreads = 1

    /// The loaded models a Processor takes while it runs.
    struct Models {
        var noise: StreamingDenoiser?
        var voice: StreamingDenoiser?
        var vad: LiveSpeechDetector?
        var speaker: SpeakerEmbedder?
    }

    /// Guards everything below; also signals the end of a preload.
    private let lock = NSCondition()
    private var models = Models()
    private var preloading = false
    /// A preload asked for while another was loading; runs when that one finishes.
    private var preloadAgain: (() -> Void)?
    /// His voice as the gates see it, for the last training sample used. The voice profile
    /// itself is also cached on disk (`VoiceProfileStore`); building it takes seconds.
    private var reference: (key: [Float], value: VoiceGate.Reference)?

    /// The app's own plain threads, recorded at launch before any model loads.
    /// Threads that appear later at normal priority are ONNX Runtime workers
    /// (audio I/O threads are realtime and are skipped).
    private static var baselineThreads: [UInt64] = {
        var ids = [UInt64](repeating: 0, count: 512)
        let n = vi_threads_snapshot(&ids, ids.count)
        return Array(ids.prefix(n))
    }()

    /// Call once at launch, before any model loads.
    static func recordBaselineThreads() { _ = baselineThreads }

    /// Raises inference worker threads to the processing thread's priority band
    /// (user-interactive, 46 instead of 31), so a busy Mac doesn't starve them.
    /// ONNX Runtime starts some workers lazily, so this runs after loading and
    /// again once audio is flowing. Returns how many threads were raised.
    @discardableResult
    static func raiseWorkerThreads() -> Int {
        var ids = baselineThreads
        return Int(vi_threads_boost_new(&ids, ids.count, 15))
    }

    /// "priority x count" for the app's plain threads, to check the raise worked.
    static func describeThreads() -> String {
        var buf = [CChar](repeating: 0, count: 256)
        vi_threads_describe(&buf, buf.count)
        return String(cString: buf)
    }

    static func makeBoosted<T>(_ name: String, _ make: () -> T?) -> T? {
        let started = Date()
        let model = make()
        let raised = raiseWorkerThreads()
        Diag.note("\(name) model \(model == nil ? "FAILED to load" : "loaded") in \(Int(Date().timeIntervalSince(started) * 1000)) ms, \(raised) worker threads raised")
        return model
    }

    static func loadVoice(_ m: ModelFiles) -> StreamingDenoiser? {
        makeBoosted("voice") {
            StreamingDenoiser.voiceIsolator(enrollModel: m.voxEnroll, chunkModel: m.voxChunk, threads: voiceThreads)
        }
    }

    static func loadNoise(_ m: ModelFiles) -> StreamingDenoiser? {
        makeBoosted("noise") { StreamingDenoiser.noiseSuppressor(model: m.noise) }
    }

    static func loadSpeechDetector(_ m: ModelFiles) -> LiveSpeechDetector? {
        guard let url = m.vad else { return nil }
        return makeBoosted("speech detector") { LiveSpeechDetector(model: url) }
    }

    /// The voice matcher (`SpeakerModelSpec.current`), logged by name either way. Missing or
    /// failing: nil, and the gate modes say loudly that other voices are NOT being removed.
    private static let missingSpeakerLock = NSLock()
    private static var missingSpeakerLogged = false

    static func loadSpeaker(_ m: ModelFiles) -> SpeakerEmbedder? {
        let spec = SpeakerModelSpec.current
        guard let url = m.speaker else {
            // Once per run: every gate rebuild asks again (chunk 1 review, minor 5). The gate modes'
            // own loud warning stays up the whole time.
            missingSpeakerLock.lock()
            let first = !missingSpeakerLogged
            missingSpeakerLogged = true
            missingSpeakerLock.unlock()
            if first { Diag.note("voice matcher FAILED to load: \(spec.fileName) is missing from the app") }
            return nil
        }
        let embedder = makeBoosted("voice matcher") { SpeakerEmbedder(model: url, threads: gateThreads) }
        Diag.note(embedder.map { "voice matcher: \(spec.displayName) (\(spec.fileName), \($0.dim)-dim)" }
                  ?? "voice matcher FAILED to load (\(spec.fileName))")
        return embedder
    }

    /// Frees the loaded models (the app calls this after an hour unused).
    func purge() {
        lock.lock()
        let had = models.noise != nil || models.voice != nil || models.vad != nil || models.speaker != nil
        models = Models()
        reference = nil
        lock.unlock()
        if had { Diag.note("models unloaded after 1 h unused") }
    }

    /// Takes the loaded models. If a preload is still loading, waits for it (up to 10 s)
    /// rather than loading the same model a second time alongside it.
    func checkout() -> Models {
        lock.lock()
        defer { lock.unlock() }
        if preloading {
            let started = Date()
            let deadline = started.addingTimeInterval(10)
            while preloading, lock.wait(until: deadline) {}
            Diag.note("waited \(Int(Date().timeIntervalSince(started) * 1000)) ms for models loading at launch")
        }
        let taken = models
        models = Models()
        return taken
    }

    func checkin(_ m: Models) {
        m.noise?.reset()
        m.voice?.reset()
        m.vad?.reset()
        lock.lock()
        if models.noise == nil { models.noise = m.noise }
        if models.voice == nil { models.voice = m.voice }
        if models.vad == nil { models.vad = m.vad }
        if models.speaker == nil { models.speaker = m.speaker }
        lock.unlock()
    }

    /// His voice as the gates see it. Never builds a voice profile here (this runs on the
    /// processing thread and in the preload): on a miss it starts a background check and
    /// returns `.notReady`; `onReady` runs (on the build queue) once the check is done.
    func gateReference(sample: [Float], speaker: Bool, models files: ModelFiles?,
                       onReady: (() -> Void)?) -> Result<VoiceGate.Reference, VoiceProfile.Failure> {
        lock.lock()
        if let r = reference, r.key == sample, r.value.voice != nil || !speaker {
            lock.unlock()
            return .success(r.value)
        }
        lock.unlock()
        let started = Date()
        let lookup: (() -> Result<VoiceProfile, VoiceProfile.Failure>)? = speaker
            ? { VoiceProfileStore.known(for: sample) ?? .failure(.notReady) } : nil
        let result = VoiceGate.reference(sample48k: sample, voiceProfile: lookup)
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        if case .failure(.notReady) = result {
            Diag.note("voice gate waiting: the voice training check is running in the background")
            VoiceProfileStore.ensure(sample: sample, speakerModel: files?.speaker, vadModel: files?.vad) { _ in onReady?() }
            return result
        }
        switch result {
        case let .success(ref):
            let voice = ref.voice.map { String(format: ", speaker threshold %.2f (recognises you %@, median %.2f)", $0.threshold, $0.quality.rawValue, $0.matchMedian) } ?? ""
            Diag.note("voice gate reference ready in \(ms) ms\(String(format: ", training speech level %.1f dBFS", ref.speechLevelDB))\(voice)")
            lock.lock()
            reference = (sample, ref)
            lock.unlock()
        case let .failure(f):
            Diag.note("voice gate reference FAILED in \(ms) ms: \(f.message)")
        }
        return result
    }

    /// Loads the models the chosen setup needs in the background, if they aren't loaded
    /// yet; with `voiceSample`, also prepares the gates' view of his voice.
    func preload(models files: ModelFiles?, noise wantNoise: Bool, voice wantVoice: Bool,
                 gate wantGate: Bool, speaker wantSpeaker: Bool, voiceSample: [Float]?) {
        guard let files, wantNoise || wantVoice || wantGate else { return }
        lock.lock()
        let needNoise = wantNoise && models.noise == nil
        let needVoice = wantVoice && models.voice == nil
        let needVAD = wantGate && models.vad == nil
        let needSpeaker = wantGate && wantSpeaker && models.speaker == nil
        let needRef = wantGate && voiceSample != nil && reference?.key != voiceSample
        let needed = needNoise || needVoice || needVAD || needSpeaker || needRef
        let start = needed && !preloading
        if start { preloading = true }
        if needed, !start {
            // Ask again once the current preload is done (it may already cover this).
            preloadAgain = { [weak self] in
                self?.preload(models: files, noise: wantNoise, voice: wantVoice,
                              gate: wantGate, speaker: wantSpeaker, voiceSample: voiceSample)
            }
        }
        lock.unlock()
        guard start else { return }
        DispatchQueue.global(qos: .userInteractive).async { [self] in
            var loaded = Models()
            if needNoise { loaded.noise = Self.loadNoise(files) }
            if needVoice { loaded.voice = Self.loadVoice(files) }
            if needVAD { loaded.vad = Self.loadSpeechDetector(files) }
            if needSpeaker { loaded.speaker = Self.loadSpeaker(files) }
            if needRef, let sample = voiceSample {
                _ = gateReference(sample: sample, speaker: wantSpeaker, models: files, onReady: nil)
            }
            checkin(loaded)
            lock.lock()
            preloading = false
            let again = preloadAgain
            preloadAgain = nil
            lock.broadcast()
            lock.unlock()
            again?()
        }
    }
}

/// Runs the AI models on a dedicated thread between the two realtime callbacks:
/// mic ring (device rate) -> [feeder thread] 48 kHz -> processing queue -> [processing thread]
/// [DPDFNet] -> ["Only my voice": VoxLock and/or a voice gate, see IsolationStage] -> output
/// timeline. The feeder also puts the raw mic on the timeline, so when the processing is late
/// (busy Mac) the virtual mic plays the raw mic for that stretch instead of silence (see
/// FailOpenPlan and CAudioIO.h). Since 1.3.2.
final class Processor {
    static let rate = 48000

    struct Stats {
        var load: Double = 0         // processing time / audio time
        // Session totals, for the diagnostics log.
        var chunks = 0
        var loadSum = 0.0
        var maxChunkLoad = 0.0
        var slowChunks = 0           // chunks that took longer than real time
        var firstAudioMs: Int?       // start of processing to first audio out
        var modelError: String?
        /// Set while "Only my voice" is switched on but not working (any mode).
        var voiceFilterDown = false
        /// Gate modes: share of this session's output the gate let through.
        var gateOpenFraction: Double?
        /// Gate modes: what the gate is doing right now (panel readout); nil otherwise.
        var voiceMatch: VoiceGate.LiveMatch?
        /// Speaker gate with other voices to reject (1.5.0): how many it used (newest gate),
        /// and over the session, the windows they vetoed and the time their comparisons took.
        var otherVoicesInGate = 0
        var otherVetoes = 0
        var otherCompareNanos: UInt64 = 0
        var otherCompareWindows = 0
        /// Speaker gate with his speaking styles (1.7.0): how many it used (newest gate), and over
        /// the session the time their comparisons took.
        var ownerStylesInGate = 0
        var styleCompareNanos: UInt64 = 0
        var styleCompareWindows = 0
        /// Over the session, every voice match window's score (his best over his main training
        /// and styles) in `VoiceGate.histogramBins` bins (0.00 to 0.99), and per profile slot (main
        /// training, then each style slot) the windows it won that counted as him. Filled by
        /// `currentStats()`; empty when no speaker gate ran.
        var matchHistogram: [Int] = []
        var styleWins: [Int] = []
        /// The processing thread's scheduling as read back from the kernel (diagnostics).
        var threadPolicy: String?
        /// Times the processing thread skipped a backlog it could no longer catch up on.
        var backlogSkips = 0
        /// Raw mic frames played while the models were still loading (cold start).
        var startupUnfilteredFrames: UInt64 = 0
        /// Raw mic frames played while a planned switch rebuilt the stage (1.6.1).
        var switchUnfilteredFrames: UInt64 = 0
    }

    private let io: UnsafeMutablePointer<vi_io>
    private let inputRate: Double
    private let models: ModelFiles?
    private let cache: ModelCache

    private let lock = NSLock()
    private var options = ProcessingOptions()
    private var optionsVersion = 0
    private var voiceSample: [Float]?    // 48 kHz
    private var voiceSampleVersion = 0
    /// Other voices to reject on this mic (1.5.0), already checked against his voice.
    private var otherVoices: [OtherVoiceRef] = []
    private var otherVoicesVersion = 0
    /// His speaking styles on this mic (1.7.0), already checked by `GateRules.styleUse`.
    private var ownerStyles: [OwnerStyleRef] = []
    private var ownerStylesVersion = 0
    /// The session's match histogram and style wins (`Stats`), written in place by the processing
    /// thread under the lock; `currentStats()` hands out copies, so these buffers are never shared
    /// and updating them never allocates on the processing thread.
    private var liveHistogram = [Int](repeating: 0, count: VoiceGate.histogramBins)
    private var liveStyleWins = [Int](repeating: 0, count: VoiceGate.maxOwnerStyles + 1)
    /// `currentStats()`'s own copies of those (its lock, never the processing thread's).
    private let snapshotLock = NSLock()
    private var snapHistogram = [Int](repeating: 0, count: VoiceGate.histogramBins)
    private var snapStyleWins = [Int](repeating: 0, count: VoiceGate.maxOwnerStyles + 1)
    /// Bumped when a background voice training check finishes, so the gate is rebuilt.
    private var profileReadyVersion = 0
    private var running = false
    private var thread: Thread?
    private let done = DispatchSemaphore(value: 0)
    /// Feeder: mic ring -> 48 kHz -> raw layer and processing queue (light; real-time).
    private var feederThread: Thread?
    private let feederDone = DispatchSemaphore(value: 0)

    private var stats = Stats()

    // Enrollment capture.
    private var captureTarget = 0
    private var captureBuffer: [Float] = []
    private var captureCompletion: (([Float]) -> Void)?
    private var captureProgress: ((Double) -> Void)?

    // Raw mic audio of the session that just ended, for the replay report
    // (Promostrat fork). Handed over when the thread stops; see takeRawAudio().
    private var sessionRaw: [Float] = []
    /// Raw audio is kept only while an app listens (MicDemand.collectsDictation): audio
    /// heard only to show levels in the panel or Settings is not dictation.
    private var collectingDictation = false

    init(io: UnsafeMutablePointer<vi_io>, inputRate: Double, models: ModelFiles?, cache: ModelCache) {
        self.io = io
        self.inputRate = inputRate
        self.models = models
        self.cache = cache
    }

    func update(options newValue: ProcessingOptions) {
        lock.lock()
        if newValue != options {
            options = newValue
            optionsVersion += 1
        }
        lock.unlock()
    }

    func update(voiceSample: [Float]?) {
        lock.lock()
        self.voiceSample = voiceSample
        voiceSampleVersion += 1
        lock.unlock()
    }

    /// Other voices for the speaker gate (rebuilds the gate when they change).
    func update(otherVoices: [OtherVoiceRef]) {
        lock.lock()
        if otherVoices != self.otherVoices {
            self.otherVoices = otherVoices
            otherVoicesVersion += 1
        }
        lock.unlock()
    }

    /// His speaking styles for the speaker gate (1.7.0): swapped into a running gate in place
    /// (`VoiceGate.setStyles`), so a style finishing its check mid-session doesn't rebuild it.
    func update(ownerStyles: [OwnerStyleRef]) {
        lock.lock()
        if ownerStyles != self.ownerStyles {
            self.ownerStyles = ownerStyles
            ownerStylesVersion += 1
        }
        lock.unlock()
    }

    /// Whether raw blocks from now on count as dictation for the replay report.
    func update(collectsDictation: Bool) {
        lock.lock()
        collectingDictation = collectsDictation
        lock.unlock()
    }

    /// A background voice training check finished: rebuild the gate on the next pass.
    private func voiceProfileReady() {
        lock.lock()
        profileReadyVersion += 1
        lock.unlock()
    }

    func currentStats() -> Stats {
        // Under the processing thread's lock only fixed-size copies into storage of the caller's
        // side (no allocation while the processing thread may be waiting); the arrays handed out
        // are made after the lock is released (chunk 1 review, minor 6).
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        lock.lock()
        var s = stats
        for i in snapHistogram.indices { snapHistogram[i] = liveHistogram[i] }
        for i in snapStyleWins.indices { snapStyleWins[i] = liveStyleWins[i] }
        lock.unlock()
        // Fresh copies (never sharing the snapshot buffers, so the next snapshot writes in place).
        s.matchHistogram = snapHistogram.withUnsafeBufferPointer { Array($0) }
        s.styleWins = snapStyleWins.withUnsafeBufferPointer { Array($0) }
        if s.matchHistogram.allSatisfy({ $0 == 0 }) {
            s.matchHistogram = []
            s.styleWins = []
        }
        return s
    }

    /// Records `seconds` of the (noise-reduced) mic signal for voice enrollment.
    func capture(seconds: Double, progress: @escaping (Double) -> Void, completion: @escaping ([Float]) -> Void) {
        lock.lock()
        captureTarget = Int(seconds * Double(Self.rate))
        captureBuffer = []
        captureBuffer.reserveCapacity(captureTarget)
        captureProgress = progress
        captureCompletion = completion
        lock.unlock()
    }

    /// The session's raw mic audio (48 kHz mono, newest 120 s, before any
    /// processing or gain). Call after stop(); returns it once, then empties.
    func takeRawAudio() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let raw = sessionRaw
        sessionRaw = []
        return raw
    }

    func cancelCapture() {
        lock.lock()
        captureTarget = 0
        captureBuffer = []
        captureCompletion = nil
        captureProgress = nil
        lock.unlock()
    }

    private var startedAt = DispatchTime.now()

    func start() {
        lock.lock()
        startedAt = DispatchTime.now()
        running = true
        let o = options
        lock.unlock()
        // Before any audio flows: the pacing and the raw lead the processing will most likely
        // use (corrected by the processing thread once its stage is built), so the first
        // second isn't fed with the wrong lead.
        let isolating = o.enabled && o.onlyMyVoice
        let plan = FailOpenPlan.make(enabled: o.enabled, noiseFilter: o.enabled && o.removeNoise, isolating: isolating,
                                     gateOnly: isolating && o.isolation.isGateOnly,
                                     lookAheadSamples: Self.lookAheadSamples)
        vi_io_set_pacing(io, UInt32(o.chunkMs * Self.rate / 1000), plan.failOpen)
        vi_io_set_raw_lead(io, UInt32(plan.rawLeadSamples), Self.gain(o))
        let f = Thread { [weak self] in self?.runFeeder() }
        f.name = "VoiceIsolator.Feeder"
        f.qualityOfService = .userInteractive
        feederThread = f
        f.start()
        let t = Thread { [weak self] in self?.run() }
        t.name = "VoiceIsolator.Processor"
        t.qualityOfService = .userInteractive
        t.stackSize = 4 << 20
        thread = t
        t.start()
    }

    func stop() {
        lock.lock()
        let wasRunning = running
        running = false
        lock.unlock()
        if wasRunning, thread != nil {
            done.wait()
        }
        if wasRunning, feederThread != nil {
            feederDone.wait()
        }
        thread = nil
        feederThread = nil
    }

    static let lookAheadSamples = VoiceGate.rate * VoiceGate.lookAheadMs / 1000

    /// Output gain as a factor (pass-through when processing is off, as before).
    static func gain(_ o: ProcessingOptions) -> Float {
        o.enabled && o.outputGainDB != 0 ? powf(10, o.outputGainDB / 20) : 1
    }

    // MARK: - Feeder thread

    /// Mic ring -> 48 kHz -> vi_io_feed (raw layer + processing queue). Also keeps the raw
    /// tap for the replay report, so it holds every block even when the processing skips.
    private func runFeeder() {
        defer { feederDone.signal() }
        // Small and bounded work (a resampler and copies), woken by every mic block.
        let ten = UInt64(10_000_000)
        let kr = vi_thread_set_realtime(ten, ten / 5, ten / 2)
        Diag.note("feeder thread: \(Self.describeThreadPolicy())\(kr == 0 ? "" : " (real-time refused, error \(kr))")")

        let inResampler: StreamResampler? =
            inputRate == Double(Self.rate) ? nil : StreamResampler(from: inputRate, to: Double(Self.rate))
        let readCapacity = 16384
        var readBuffer = [Float](repeating: 0, count: readCapacity)
        // Raw tap for the replay report: the newest 2 minutes of this session,
        // handed over when the thread stops (before stop() returns).
        var rawTap = RawRing(capacity: RawCaptureStore.maxSamples)
        defer {
            let raw = rawTap.ordered()
            lock.lock()
            sessionRaw = raw
            lock.unlock()
        }
        while true {
            lock.lock()
            let keepGoing = running
            lock.unlock()
            if !keepGoing { break }
            _ = vi_io_wait(io, 20)
            let n = vi_ring_read(io.pointee.in_ring, &readBuffer, readCapacity)
            if n == 0 { continue }
            // A 48 kHz mic (the usual case) is fed straight from the read buffer; only a
            // resampled one or a block kept for the replay report allocates. (This thread
            // isn't CoreAudio's I/O thread, so the resampler's allocations and the short
            // lock below are tolerable; they are kept off the common path anyway.)
            var resampled: [Float]?
            if let inResampler {
                resampled = inResampler.process(Array(readBuffer[0..<n]))
                if resampled!.isEmpty { continue }
                resampled!.withUnsafeBufferPointer { vi_io_feed(io, $0.baseAddress, $0.count) }
            } else {
                readBuffer.withUnsafeBufferPointer { vi_io_feed(io, $0.baseAddress, n) }
            }
            // Raw 48 kHz block, before any processing or gain. Only dictation
            // (an app listening) is collected; never voice training or a preview.
            lock.lock()
            let keepRaw = MicDemand.keepsRawBlock(collectingDictation: collectingDictation,
                                                  enrolling: captureTarget > 0)
            lock.unlock()
            if keepRaw { rawTap.append(resampled ?? Array(readBuffer[0..<n])) }
        }
    }

    static func describeThreadPolicy() -> String {
        var buf = [CChar](repeating: 0, count: 200)
        vi_thread_describe_self(&buf, buf.count)
        return String(cString: buf)
    }

    /// Sets the processing thread's scheduling for this plan and returns what the kernel
    /// reports back (logged, so the policy is verified rather than assumed).
    private func applyThreadPolicy(realtime: Bool, chunkMs: Int) -> String {
        if realtime {
            // One chunk per period, due within the period. The kernel caps the computation
            // at 50 ms; a voice-match chunk overruns it about 2x (5x at 20 ms chunks). That
            // is harmless while the thread blocks between chunks (measured: never demoted);
            // only ~1 s of running without blocking gets it demoted, which the log shows.
            let period = UInt64(chunkMs) * 1_000_000
            let kr = vi_thread_set_realtime(period, min(period, 50_000_000), period)
            let got = Self.describeThreadPolicy()
            return kr == 0 ? got : "real-time refused (error \(kr)); \(got)"
        }
        _ = vi_thread_set_standard()
        return Self.describeThreadPolicy()
    }

    // MARK: - Processing thread

    private func run() {
        defer { done.signal() }

        var held = cache.checkout()
        defer { cache.checkin(held) }
        // "Only my voice" processing for the current mode, rebuilt when the mode, the
        // models or the voice sample change. nil while it can't work (see isolationError).
        var stage: IsolationStage?
        var isolationError: String?

        var opts = ProcessingOptions()
        var seenOptions = -1
        var seenVoice = -1
        var seenProfile = 0
        var seenOthers = -1
        var seenStyles = -1
        var voiceSampleSet = false   // VoxLock holds the current sample

        // Queue bookkeeping: which chunk next, where its output goes, backlog skips.
        let pump = ChunkPump(io: io, maxChunk: Self.rate)
        var plan = FailOpenPlan(failOpen: io.pointee.fail_open, rawLeadSamples: 0, realtime: false)
        var policyChunkMs = 0
        var startupLogged = false
        // Planned reconfigurations: the raw mic standing in while the stage is rebuilt is a
        // switch-over, not the Mac falling behind (1.6.1, owner's log 16 Dec).
        var switchNotes = SwitchOverNotes()
        // `stageRunning` nil: the settings (whether to open a window); else whether an Only my
        // voice stage actually runs (the log reason, review m6).
        func setup(_ o: ProcessingOptions, stageRunning: Bool? = nil) -> SwitchSetup {
            SwitchSetup(enabled: o.enabled, noiseFilter: o.removeNoise,
                        isolating: stageRunning ?? o.onlyMyVoice,
                        modeTitle: o.isolation.title)
        }
        var rawLead = 0
        var loadEMA = 0.0
        var sessionChunks = 0, sessionSlow = 0
        var sessionLoadSum = 0.0, sessionMaxLoad = 0.0
        var firstAudioMs: Int?
        var chunksDone = 0
        // Gate share of time open, over the whole session (across mode changes).
        var gateOut = 0, gateOpen = 0
        var vetoes = 0, compareNanos: UInt64 = 0, compareWindows = 0
        var styleNanos: UInt64 = 0, styleWindows = 0
        // Match histogram and style wins of the gates already replaced this session (fixed size).
        var pastHistogram = [Int](repeating: 0, count: VoiceGate.histogramBins)
        var pastStyleWins = [Int](repeating: 0, count: VoiceGate.maxOwnerStyles + 1)
        func tallyGate() {
            if let g = stage?.gate {
                gateOut += g.samplesOut
                gateOpen += g.samplesOpen
                vetoes += g.otherVetoes
                compareNanos += g.otherCompareNanos
                compareWindows += g.otherCompareWindows
                styleNanos += g.styleCompareNanos
                styleWindows += g.styleCompareWindows
                g.addMatchTallies(histogram: &pastHistogram, wins: &pastStyleWins)
            }
        }
        while true {
            lock.lock()
            let keepGoing = running
            let o = options
            let ov = optionsVersion
            let vs = voiceSample
            let vv = voiceSampleVersion
            let pv = profileReadyVersion
            let others = otherVoices
            let otv = otherVoicesVersion
            let styles = ownerStyles
            let stv = ownerStylesVersion
            lock.unlock()
            if !keepGoing { break }

            // Apply option or voice changes. Models are loaded lazily, once.
            if ov != seenOptions || vv != seenVoice || pv != seenProfile || otv != seenOthers || stv != seenStyles {
                // Model loads (up to a second) never run under real-time scheduling: the
                // kernel would demote the thread. The plan below sets it again.
                if plan.realtime { _ = vi_thread_set_standard() }
                let isolating = o.enabled && o.onlyMyVoice
                // Only the other voices (or his styles, 1.7.0) changed while no stage runs (e.g.
                // waiting for his profile): no retry, so no repeated "voice gate waiting" lines; the
                // next build uses them (review round 2, m5).
                let onlyOthersChanged = ov == seenOptions && vv == seenVoice && pv == seenProfile
                let rebuild = isolating && !(onlyOthersChanged && stage == nil)
                    && (stage == nil || vv != seenVoice || pv != seenProfile || o.isolation != opts.isolation
                        || !opts.enabled || !opts.onlyMyVoice)
                let hadStage = stage != nil
                // A change mid-session (not the session's first setup, whose raw mic is
                // counted as models loading) that re-routes or rebuilds something: open the
                // switch-over window before the rebuild. The gain, the latency or the other
                // voices alone open none, so lateness going on then stays reported (review m1).
                // The stage changes if one runs and is rebuilt or dropped, or one can start (a
                // voice is trained); a retry with no voice trained leaves it absent.
                let stageChanges = (rebuild && (hadStage || vs != nil)) || (hadStage && !isolating)
                var planned = seenOptions != -1
                    && SwitchOver.opensWindow(from: setup(opts), to: setup(o), stageChanges: stageChanges)
                // Raw mic counted so far: the previous switch's share (the log line).
                var framesAtBegin = io.pointee.switch_frames
                if planned { vi_io_switch_begin(io) }
                var error: String?
                if o.enabled, o.removeNoise, held.noise == nil, let m = models {
                    held.noise = ModelCache.loadNoise(m)
                    if held.noise == nil { error = "Noise model could not be loaded." }
                }
                if o.removeNoise != opts.removeNoise { held.noise?.reset() }
                if !isolating || rebuild {
                    tallyGate()
                    stage = nil
                    isolationError = nil
                }
                if vv != seenVoice { voiceSampleSet = false }
                // Other voices changed only: swapped into the running speaker gate in place, so
                // the gate's stretch and the voice filter carry on (review M5).
                if !rebuild, otv != seenOthers, let g = stage?.gate, g.kind == .speaker {
                    g.setOthers(others)
                    Diag.note("only my voice: \(g.reference.others.count) other voice(s) to reject now")
                }
                // His styles changed only: swapped in place the same way (1.7.0).
                if !rebuild, stv != seenStyles, let g = stage?.gate, g.kind == .speaker {
                    g.setStyles(styles)
                    Diag.note("only my voice: \(g.reference.styles.count) speaking style(s) now")
                }
                if rebuild {
                    let mode = o.isolation
                    var voice: StreamingDenoiser?
                    if mode.usesVoiceFilter {
                        if held.voice == nil, let m = models { held.voice = ModelCache.loadVoice(m) }
                        if let v = held.voice {
                            if !voiceSampleSet, let vs { voiceSampleSet = v.setVoiceSample(vs, sampleRate: Self.rate) }
                            if voiceSampleSet {
                                v.reset()
                                voice = v
                            } else if vs != nil {
                                isolationError = "Your voice sample could not be loaded, so other voices are NOT being removed. Train it again in Settings → Voice training."
                            }
                        } else {
                            isolationError = "The voice model could not be loaded, so other voices are NOT being removed."
                        }
                    }
                    var gate: VoiceGate?
                    if let kind = mode.gateKind, isolationError == nil {
                        if held.vad == nil, let m = models { held.vad = ModelCache.loadSpeechDetector(m) }
                        if kind == .speaker, held.speaker == nil, let m = models { held.speaker = ModelCache.loadSpeaker(m) }
                        let embedder = kind == .speaker ? held.speaker : nil
                        if kind == .speaker, held.vad == nil || held.speaker == nil {
                            isolationError = "The speech models could not be loaded, so other voices are NOT being removed. Reinstall the app."
                        } else if let vs {
                            switch cache.gateReference(sample: vs, speaker: kind == .speaker, models: models,
                                                       onReady: { [weak self] in self?.voiceProfileReady() }) {
                            case var .success(ref):
                                if kind == .speaker {
                                    ref.others = others
                                    ref.styles = styles
                                }
                                gate = VoiceGate(kind: kind, reference: ref, detector: held.vad, embedder: embedder)
                                if gate == nil {
                                    isolationError = "The voice gate could not start, so other voices are NOT being removed."
                                } else if held.vad == nil {
                                    // Still gating on level, but say so: the install is incomplete.
                                    isolationError = "The speech detector could not be loaded, so the level gate also lets loud noises through. Reinstall the app."
                                }
                            case .failure(.notReady):
                                isolationError = "Checking your voice training on this mic (a few seconds). Other voices are NOT being removed until it's done."
                            case let .failure(f):
                                isolationError = "Your voice training could not be used (\(f.message)) Other voices are NOT being removed."
                            }
                        }
                    }
                    if gate != nil || !mode.usesVoiceFilter || voice != nil {
                        stage = IsolationStage(mode: mode, gate: gate, voice: voice)
                    }
                    if stage == nil, isolationError == nil, vs != nil {
                        isolationError = "\"Only my voice\" could not start, so other voices are NOT being removed."
                    }
                    let otherCount = gate?.reference.others.count ?? 0
                    let styleCount = gate?.reference.styles.count ?? 0
                    Diag.note("only my voice: \(mode.title) \(stage == nil ? "NOT running" : "ready")\(otherCount > 0 ? ", \(otherCount) other voice(s) to reject" : "")\(styleCount > 0 ? ", \(styleCount) speaking style(s)" : "")")
                }
                // Fail-open, raw lead and scheduling for what now runs (FailOpenPlan).
                let noiseOn = o.enabled && o.removeNoise && held.noise != nil
                let isolatingNow = isolating && stage != nil
                let newPlan = FailOpenPlan.make(enabled: o.enabled, noiseFilter: noiseOn, isolating: isolatingNow,
                                                gateOnly: isolatingNow && stage?.mode.isGateOnly == true,
                                                lookAheadSamples: Self.lookAheadSamples)
                let lead = pump.setPlan(exact: newPlan.failOpen, stageDelay: newPlan.rawLeadSamples)
                // The plan or the raw lead changed anyway (e.g. the noise model loaded only now):
                // still a switch, opened before they are published.
                if !planned, seenOptions != -1, newPlan != plan || lead != rawLead {
                    planned = true
                    framesAtBegin = io.pointee.switch_frames
                    vi_io_switch_begin(io)
                }
                if planned {
                    // The reason names what actually runs now: a gate only if one started (m6).
                    let reason = SwitchOver.reason(from: setup(opts, stageRunning: hadStage),
                                                   to: setup(o, stageRunning: isolatingNow),
                                                   trainingChanged: vv != seenVoice || pv != seenProfile)
                    if let line = switchNotes.begin(reason: reason, frames: framesAtBegin) {
                        Diag.note(line)
                    }
                }
                if newPlan != plan || o.chunkMs != opts.chunkMs || seenOptions == -1 {
                    vi_io_set_pacing(io, UInt32(o.chunkMs * Self.rate / 1000), newPlan.failOpen)
                }
                rawLead = lead
                vi_io_set_raw_lead(io, UInt32(lead), Self.gain(o))
                let got = applyThreadPolicy(realtime: newPlan.realtime, chunkMs: o.chunkMs)
                if newPlan.realtime != plan.realtime || o.chunkMs != policyChunkMs || seenOptions == -1 {
                    policyChunkMs = o.chunkMs
                    Diag.note("processing thread: \(got); raw mic stands in when processing is late: \(newPlan.failOpen ? "yes" : "no (voice filter or noise filter in use)")")
                    lock.lock()
                    stats.threadPolicy = got
                    lock.unlock()
                }
                plan = newPlan
                opts = o
                seenOptions = ov
                seenVoice = vv
                seenProfile = pv
                seenOthers = otv
                seenStyles = stv
                // The new stage is ready: the window closes where its output is back, at the
                // latest a second past the newest mic sample, so real lateness still shows.
                if planned { vi_io_switch_ready(io, UInt32(SwitchOver.graceSamples)) }
                lock.lock()
                stats.modelError = error ?? (isolating ? isolationError : nil)
                stats.voiceFilterDown = isolating && stage == nil
                lock.unlock()
            }

            _ = vi_io_wait_model(io, 20)

            let chunk = opts.chunkMs * Self.rate / 1000
            // Fell too far behind (a stall far longer than the cushion): skip to the newest
            // audio rather than work through a backlog that is only ever played raw.
            if let skipped = pump.skipBacklogIfNeeded(chunk: chunk) {
                held.noise?.reset()
                stage?.reset()
                pump.stageReset()
                if pump.skips <= 3 || pump.skips % 50 == 0 {
                    Diag.note(String(format: "processing fell %.1f s behind; skipped to the newest audio (the raw mic covers the gap), skip %d this session",
                                     skipped, pump.skips))
                }
            }

            // At most the chunks queued now, so settings, the skip above, the stats and stop()
            // are never held up by a feeder that keeps adding audio (1.3.2 review C1).
            let processed = pump.pump(chunk: chunk, keepGoing: { [self] in
                lock.lock()
                defer { lock.unlock() }
                return running
            }) { block in
                let started = DispatchTime.now().uptimeNanoseconds
                var out = block
                if opts.enabled {
                    if opts.removeNoise, let noise = held.noise {
                        out = noise.process(out, sampleRate: Self.rate)
                    }
                    // Training audio is taken before any gate or filter.
                    feedCapture(out)
                    if opts.onlyMyVoice, let stage, !out.isEmpty {
                        out = stage.process(out)
                    }
                    if opts.outputGainDB != 0 {
                        let g = powf(10, opts.outputGainDB / 20)
                        for i in out.indices { out[i] = max(-1, min(1, out[i] * g)) }
                    }
                } else {
                    feedCapture(out)
                }
                if !out.isEmpty, firstAudioMs == nil {
                    firstAudioMs = Int((DispatchTime.now().uptimeNanoseconds - startedAt.uptimeNanoseconds) / 1_000_000)
                }

                chunksDone += 1
                if chunksDone == 10 || chunksDone == 100 {
                    let raised = ModelCache.raiseWorkerThreads()
                    if raised > 0 { Diag.note("raised \(raised) more worker threads") }
                    if chunksDone == 100 {
                        Diag.note("thread priorities: \(ModelCache.describeThreads())")
                        // Read back what the kernel runs this thread at now: it demotes a
                        // real-time thread that runs ~1 s without blocking.
                        Diag.note("processing thread after 100 chunks: \(Self.describeThreadPolicy())")
                    }
                }

                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9
                let load = elapsed / (Double(chunk) / Double(Self.rate))
                loadEMA = loadEMA * 0.9 + load * 0.1
                sessionChunks += 1
                sessionLoadSum += load
                sessionMaxLoad = max(sessionMaxLoad, load)
                if load > 1 { sessionSlow += 1 }
                return out
            }
            if processed > 0, !startupLogged {
                startupLogged = true
                // Raw mic played while the models loaded (cold start): said as such, not as
                // the Mac being too busy.
                let early = io.pointee.startup_frames
                if early > 0 {
                    Diag.note(String(format: "models loading: the first %.1f s passed unfiltered (raw mic) until filtering started",
                                     Double(early) / Double(Self.rate)))
                }
            }

            if vi_io_switch_settled(io), let line = switchNotes.settled(frames: io.pointee.switch_frames) {
                Diag.note(line)
            }

            let gate = stage?.gate
            let gOut = gateOut + (gate?.samplesOut ?? 0)
            let gOpen = gateOpen + (gate?.samplesOpen ?? 0)
            lock.lock()
            stats.load = loadEMA
            stats.chunks = sessionChunks
            stats.loadSum = sessionLoadSum
            stats.maxChunkLoad = sessionMaxLoad
            stats.slowChunks = sessionSlow
            stats.firstAudioMs = firstAudioMs
            stats.gateOpenFraction = gOut > 0 ? Double(gOpen) / Double(gOut) : nil
            stats.voiceMatch = opts.enabled && opts.onlyMyVoice ? gate?.liveMatch : nil
            stats.otherVoicesInGate = gate?.reference.others.count ?? 0
            stats.otherVetoes = vetoes + (gate?.otherVetoes ?? 0)
            stats.otherCompareNanos = compareNanos + (gate?.otherCompareNanos ?? 0)
            stats.otherCompareWindows = compareWindows + (gate?.otherCompareWindows ?? 0)
            stats.ownerStylesInGate = gate?.reference.styles.count ?? 0
            stats.styleCompareNanos = styleNanos + (gate?.styleCompareNanos ?? 0)
            stats.styleCompareWindows = styleWindows + (gate?.styleCompareWindows ?? 0)
            for i in liveHistogram.indices { liveHistogram[i] = pastHistogram[i] }
            for i in liveStyleWins.indices { liveStyleWins[i] = pastStyleWins[i] }
            gate?.addMatchTallies(histogram: &liveHistogram, wins: &liveStyleWins)
            stats.backlogSkips = pump.skips
            stats.startupUnfilteredFrames = io.pointee.startup_frames
            stats.switchUnfilteredFrames = io.pointee.switch_frames
            lock.unlock()
        }
    }

    private func feedCapture(_ samples: [Float]) {
        lock.lock()
        guard captureTarget > 0, !samples.isEmpty else {
            lock.unlock()
            return
        }
        let need = captureTarget - captureBuffer.count
        captureBuffer.append(contentsOf: samples.prefix(need))
        let progress = Double(captureBuffer.count) / Double(captureTarget)
        let progressHandler = captureProgress
        var finished: ([Float], ([Float]) -> Void)?
        if captureBuffer.count >= captureTarget, let completion = captureCompletion {
            finished = (captureBuffer, completion)
            captureTarget = 0
            captureBuffer = []
            captureCompletion = nil
            captureProgress = nil
        }
        lock.unlock()

        DispatchQueue.main.async {
            progressHandler?(min(1, progress))
            if let finished {
                finished.1(finished.0)
            }
        }
    }
}

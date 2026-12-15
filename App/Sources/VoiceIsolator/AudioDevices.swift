import CoreAudio
import Foundation

/// UID of the virtual microphone published by the Voice Isolator driver.
let virtualDeviceUID = "VoiceIsolatorDevice_UID"

struct AudioDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let inputChannels: Int
    let outputChannels: Int

    var isVirtualMic: Bool { uid == virtualDeviceUID }
}

enum AudioDevices {
    static func all() -> [AudioDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr
        else { return [] }

        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }

        return ids.compactMap { id in
            guard let uid = stringProperty(id, kAudioDevicePropertyDeviceUID) else { return nil }
            let name = stringProperty(id, kAudioObjectPropertyName) ?? uid
            return AudioDevice(
                id: id, uid: uid, name: name,
                inputChannels: channelCount(id, scope: kAudioObjectPropertyScopeInput),
                outputChannels: channelCount(id, scope: kAudioObjectPropertyScopeOutput))
        }
    }

    /// Real microphones the app can listen to (never its own virtual device).
    static func inputs() -> [AudioDevice] {
        all().filter { $0.inputChannels > 0 && !$0.isVirtualMic }
    }

    static func virtualMic() -> AudioDevice? {
        all().first { $0.isVirtualMic }
    }

    static func defaultInputID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let err = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return err == noErr && id != 0 ? id : nil
    }

    /// The mic to capture from. `uid` empty means "follow the system default".
    /// When the system default is our own virtual mic, falls back to another
    /// input so the app never records its own output.
    static func resolveInput(uid: String) -> AudioDevice? {
        let inputs = inputs()
        if !uid.isEmpty, let match = inputs.first(where: { $0.uid == uid }) {
            return match
        }
        if let def = defaultInputID(), let match = inputs.first(where: { $0.id == def }) {
            return match
        }
        // Prefer the built-in microphone, then anything else.
        return inputs.first(where: { $0.name.localizedCaseInsensitiveContains("MacBook") })
            ?? inputs.first
    }

    /// Frames a sample spends in one direction of a device beyond our callback (F18
    /// tail-saver, 1.4.0): its latency and safety offset in that direction, the first stream's
    /// latency, and the I/O buffer size this app uses on it. Properties a device doesn't have
    /// count as 0.
    static func ioFrames(_ id: AudioDeviceID, input: Bool) -> Int {
        let scope = input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput
        func u32(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> Int {
            var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var v: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v) == noErr ? Int(v) : 0
        }
        var total = u32(id, kAudioDevicePropertyLatency, scope)
            + u32(id, kAudioDevicePropertySafetyOffset, scope)
            + u32(id, kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal)
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope,
                                           mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioStreamID>.size) {
            var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
            if AudioObjectGetPropertyData(id, &a, 0, nil, &size, &streams) == noErr, let first = streams.first {
                total += u32(first, kAudioStreamPropertyLatency, kAudioObjectPropertyScopeGlobal)
            }
        }
        return total
    }

    private static func stringProperty(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let err = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, ptr)
        }
        guard err == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func channelCount(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

/// Calls `onChange` on the main queue when devices are added or removed or the
/// default input changes.
final class AudioDeviceWatcher {
    private let onChange: () -> Void
    private var addresses: [AudioObjectPropertyAddress] = [
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain),
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain),
    ]
    private var block: AudioObjectPropertyListenerBlock?

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onChange()
        }
        self.block = block
        for i in addresses.indices {
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &addresses[i], DispatchQueue.main, block)
        }
    }

    deinit {
        guard let block else { return }
        for i in addresses.indices {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &addresses[i], DispatchQueue.main, block)
        }
    }
}

// MARK: - Who is using the virtual mic

/// Custom property published by the driver: how many apps (other than this
/// one) are running I/O on the virtual mic right now.
private var activeUsersAddress = AudioObjectPropertyAddress(
    mSelector: AudioObjectPropertySelector(0x7669_5573), // 'viUs'
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain)

/// Last driver/macOS listener disagreement logged, so it's logged once per change.
/// Main thread only (every caller of virtualMicUsers runs there).
private var disagreementLogged: String?

extension AudioDevices {
    /// Number of call apps listening to the virtual mic, or nil when the
    /// installed driver is too old to report it.
    static func virtualMicUsers(_ device: AudioDeviceID) -> Int? {
        guard let driverCount = driverListenerCount(device) else { return nil }
        // Fork: the driver's count can go stale (a client that started I/O but was
        // never seen to stop left a phantom listener, which kept processing running
        // for hours). macOS 14+ can say which processes really read the device, so
        // trust that and log any disagreement. The driver's change notification
        // still tells us when to re-check.
        if #available(macOS 14.0, *), let real = processesReading(device) {
            if real != driverCount, disagreementLogged != "\(driverCount)/\(real)" {
                disagreementLogged = "\(driverCount)/\(real)"
                Diag.note("virtual mic: driver reports \(driverCount) listener(s), macOS reports \(real); using macOS")
            }
            if real == driverCount { disagreementLogged = nil }
            return real
        }
        return driverCount
    }

    /// The driver's own count of apps running I/O on the virtual mic (one property read, any
    /// thread), or nil when the driver is too old to report it. It can stay too high (a phantom
    /// listener) but has not been seen too low.
    static func driverListenerCount(_ device: AudioDeviceID) -> Int? {
        var address = activeUsersAddress
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value: Unmanaged<CFPropertyList>?
        var size = UInt32(MemoryLayout<Unmanaged<CFPropertyList>?>.size)
        let err = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, ptr)
        }
        guard err == noErr, let value else { return nil }
        let number = value.takeRetainedValue() as? NSNumber
        return number?.intValue ?? 0
    }

    /// Number of other processes currently reading `device`'s input, or nil if
    /// macOS can't say.
    @available(macOS 14.0, *)
    static func processesReading(_ device: AudioDeviceID) -> Int? {
        func objects(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
                     _ scope: AudioObjectPropertyScope) -> [AudioObjectID]? {
            var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(obj, &a, 0, nil, &size) == noErr else { return nil }
            var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
            guard ids.isEmpty || AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &ids) == noErr else { return nil }
            return ids
        }
        func u32(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> UInt32 {
            var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal,
                                               mElement: kAudioObjectPropertyElementMain)
            var v: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v)
            return v
        }
        guard let processes = objects(AudioObjectID(kAudioObjectSystemObject),
                                      kAudioHardwarePropertyProcessObjectList, kAudioObjectPropertyScopeGlobal)
        else { return nil }
        let me = getpid()
        var count = 0
        for p in processes where u32(p, kAudioProcessPropertyIsRunningInput) != 0 {
            var a = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID, mScope: kAudioObjectPropertyScopeGlobal,
                                               mElement: kAudioObjectPropertyElementMain)
            var pid: pid_t = 0
            var size = UInt32(MemoryLayout<pid_t>.size)
            AudioObjectGetPropertyData(p, &a, 0, nil, &size, &pid)
            if pid == me { continue }
            if objects(p, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeInput)?.contains(device) == true {
                count += 1
            }
        }
        return count
    }
}

/// Calls `onChange` on the main queue when the number of apps listening to the
/// virtual mic changes.
final class VirtualMicUsageWatcher {
    private let device: AudioDeviceID
    private var address = activeUsersAddress
    private var block: AudioObjectPropertyListenerBlock?
    // Fork (15 Dec 2026): the driver's count can stick at 1 (a phantom listener).
    // Then a real app starting to listen doesn't change it, no notification comes,
    // and the mic stayed closed: Raycast got silence until the panel was opened.
    // So also watch what macOS itself reports: the list of audio processes and
    // each one's "is reading input" flag. Event-driven, nothing polled.
    private var processListAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyProcessObjectList,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private var runningInputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioProcessPropertyIsRunningInput,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private var processBlock: AudioObjectPropertyListenerBlock?
    private var listBlock: AudioObjectPropertyListenerBlock?
    private var watchedProcesses: [AudioObjectID] = []
    // Fork (15 Dec 2026, second fix): on his Mac Raycast started reading at 12:30:44 and none
    // of the notifications above arrived, though macOS's list of readers was right. The
    // virtual mic's own "running somewhere" flag did flip. So also listen to that flag, and
    // as a backstop check it twice a second (one cheap property read). On each flip, and
    // every 2 s while it's on, ask for a re-check; the decision itself still comes from
    // macOS's list of readers (AudioDevices.virtualMicUsers).
    private var runningAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private var runningBlock: AudioObjectPropertyListenerBlock?
    private var pollTimer: Timer?
    private var lastRunning: Bool?
    private var runningTicks = 0

    init(device: AudioDeviceID, onChange: @escaping () -> Void) {
        self.device = device
        // Re-check shortly after each change too: macOS may update its list of
        // reading processes a moment after the driver announces a change.
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            onChange()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { onChange() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { onChange() }
        }
        self.block = block
        AudioObjectAddPropertyListenerBlock(device, &address, DispatchQueue.main, block)

        runningBlock = block
        AudioObjectAddPropertyListenerBlock(device, &runningAddress, DispatchQueue.main, block)
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let running = self.isRunningSomewhere()
            defer { self.lastRunning = running }
            if running != self.lastRunning {
                self.runningTicks = 0
                if self.lastRunning != nil { onChange() }
            } else if running {
                self.runningTicks += 1
                if self.runningTicks % 4 == 0 { onChange() }
            }
        }
        pollTimer?.tolerance = 0.1

        if #available(macOS 14.0, *) {
            processBlock = block
            listBlock = { [weak self] _, _ in
                self?.rewatchProcesses()
                onChange()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { onChange() }
            }
            if let listBlock {
                AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                    &processListAddress, DispatchQueue.main, listBlock)
            }
            rewatchProcesses()
        }
    }

    private func isRunningSomewhere() -> Bool {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &runningAddress, 0, nil, &size, &value) == noErr && value != 0
    }

    /// Listens to every audio process's "is reading input" flag (the list changes as apps come and go).
    private func rewatchProcesses() {
        guard let processBlock else { return }
        for p in watchedProcesses {
            AudioObjectRemovePropertyListenerBlock(p, &runningInputAddress, DispatchQueue.main, processBlock)
        }
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &processListAddress, 0, nil, &size) == noErr else {
            watchedProcesses = []
            return
        }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        if !ids.isEmpty, AudioObjectGetPropertyData(system, &processListAddress, 0, nil, &size, &ids) != noErr {
            ids = []
        }
        // Our own mic starting and stopping isn't news (and would trigger needless checks).
        let me = getpid()
        watchedProcesses = ids.filter { p in
            var a = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID, mScope: kAudioObjectPropertyScopeGlobal,
                                               mElement: kAudioObjectPropertyElementMain)
            var pid: pid_t = 0
            var size = UInt32(MemoryLayout<pid_t>.size)
            return AudioObjectGetPropertyData(p, &a, 0, nil, &size, &pid) == noErr && pid != me
        }.filter {
            AudioObjectAddPropertyListenerBlock($0, &runningInputAddress, DispatchQueue.main, processBlock) == noErr
        }
    }

    deinit {
        pollTimer?.invalidate()
        if let block {
            AudioObjectRemovePropertyListenerBlock(device, &address, DispatchQueue.main, block)
        }
        if let runningBlock {
            AudioObjectRemovePropertyListenerBlock(device, &runningAddress, DispatchQueue.main, runningBlock)
        }
        if let processBlock {
            for p in watchedProcesses {
                AudioObjectRemovePropertyListenerBlock(p, &runningInputAddress, DispatchQueue.main, processBlock)
            }
        }
        if let listBlock {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                   &processListAddress, DispatchQueue.main, listBlock)
        }
    }
}

/// The virtual mic and whether an app listens, for the F18 tap (1.4.1).
/// - `cachedListening` (inside the tap's callback, no audio-system calls): the main thread's
///   latest answer from macOS's list of readers, plus a few optimistic seconds after a start
///   (ListenerCache). The driver's own count is not used here: live on 15 Dec it read 0 while
///   Raycast listened, and before that it stuck at 1.
/// - `appListeningNow` (never inside the callback): asks macOS afresh (18 ms median, 111 ms worst
///   over 50 reads on the MacBook Pro). The stored answer is used only where macOS can't say
///   (before macOS 14).
final class ListenerSnapshot: @unchecked Sendable {
    private let lock = NSLock()
    private var device: AudioDeviceID = 0
    private var cache = ListenerCache()
    private var lastAnswer = false

    /// Main thread, every time it works out who needs the mic.
    func set(device: AudioDeviceID, appListening: Bool) {
        lock.lock()
        self.device = device
        lastAnswer = appListening
        cache.set(listening: appListening)
        lock.unlock()
    }

    /// The tap passed a start: the app is about to listen.
    func markStarting() {
        lock.lock()
        cache.markStarting(now: ProcessInfo.processInfo.systemUptime)
        lock.unlock()
    }

    func cachedListening() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return device != 0 && cache.value(now: ProcessInfo.processInfo.systemUptime)
    }

    func appListeningNow() -> Bool {
        lock.lock()
        let (device, cached) = (self.device, lastAnswer)
        lock.unlock()
        guard device != 0 else { return false } // no virtual mic: nobody can listen
        if #available(macOS 14.0, *), let readers = AudioDevices.processesReading(device) {
            return MicDemand.appListening(virtualMicPresent: true, users: readers)
        }
        return cached
    }
}

import Foundation
import CoreAudio
import Synchronization

/// Only stereo audio sent to this display is eligible. Never change the
/// system alert device, the built-in speaker level, or the microphone.
enum DisplayAudio {
    struct Device: Equatable {
        let id: AudioObjectID
        let uid: String
        let name: String
    }
    struct Routes: Equatable {
        var monitor: Device?
        var current: Device?
        var onMonitor: Bool { monitor != nil && monitor == current }
    }
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func string(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var key = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(device, &key, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
    static func format(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> AudioStreamBasicDescription? {
        var key = address(kAudioDevicePropertyStreamFormat, scope)
        var f = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: f))
        guard AudioObjectGetPropertyData(id, &key, 0, nil, &size, &f) == noErr else { return nil }
        return f
    }
    static func routes() -> Routes {
        var key = address(kAudioHardwarePropertyDevices)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &key, 0, nil, &bytes) == noErr, bytes > 0 else { return Routes() }
        var ids = [AudioObjectID](repeating: 0, count: Int(bytes)/4)
        guard AudioObjectGetPropertyData(system, &key, 0, nil, &bytes, &ids) == noErr else { return Routes() }
        key = address(kAudioHardwarePropertyDefaultOutputDevice)
        var current: AudioObjectID = 0
        var size: UInt32 = 4
        guard AudioObjectGetPropertyData(system, &key, 0, nil, &size, &current) == noErr else { return Routes() }
        var result = Routes()
        var monitors: [Device] = []
        for id in ids where id != 0 {
            guard let name = string(id, kAudioObjectPropertyName), id == current || name == "32X3A",
                  let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty else { continue }
            let device = Device(id: id, uid: uid, name: name)
            if id == current { result.current = device }
            if name == "32X3A", string(id, kAudioObjectPropertyManufacturer)?.uppercased().contains("TCL") == true,
               format(id, scope: kAudioDevicePropertyScopeOutput)?.mChannelsPerFrame == 2 {
                monitors.append(device)
            }
        }
        if monitors.count == 1 { result.monitor = monitors[0] }
        return result
    }
    static func select(_ device: Device, replacing old: Device) -> Bool {
        guard routes().current == old, string(device.id, kAudioDevicePropertyDeviceUID) == device.uid else { return false }
        var key = address(kAudioHardwarePropertyDefaultOutputDevice)
        var value = device.id
        return AudioObjectSetPropertyData(system, &key, 0, nil, 4, &value) == noErr
    }
}

/// The callback never locks, allocates, or touches AppKit. IO is restricted to
/// the target's native single interleaved stereo Float32 stream.
final class DisplayGain: Sendable {
    let percent: Atomic<Int>
    let received = Atomic<Bool>(false)
    let invalid = Atomic<Bool>(false)
    private let previous: Atomic<Float>
    init(_ value: Int) {
        percent = Atomic(value)
        previous = Atomic(Self.scale(value))
    }
    static func scale(_ value: Int) -> Float {
        let fraction = Float(max(0, min(value, 100))) / 100
        return fraction * fraction
    }
    func render(_ src: UnsafePointer<AudioBufferList>, _ dst: UnsafeMutablePointer<AudioBufferList>) {
        let output = UnsafeMutableAudioBufferListPointer(dst)
        // A silent source can supply no data at a buffer boundary.
        if src.pointee.mNumberBuffers == 0 || src.pointee.mBuffers.mData == nil || src.pointee.mBuffers.mDataByteSize == 0 {
            for buffer in output { if let p = buffer.mData { memset(p, 0, Int(buffer.mDataByteSize)) } }
            return
        }
        guard src.pointee.mNumberBuffers == 1, output.count == 1,
              src.pointee.mBuffers.mNumberChannels == 2, output[0].mNumberChannels == 2,
              src.pointee.mBuffers.mDataByteSize == output[0].mDataByteSize, output[0].mDataByteSize % 8 == 0,
              let into = output[0].mData, let from = src.pointee.mBuffers.mData else {
            for buffer in output { if let p = buffer.mData { memset(p, 0, Int(buffer.mDataByteSize)) } }
            invalid.store(true, ordering: .relaxed)
            return
        }
        let count = Int(output[0].mDataByteSize)/8
        guard count > 0 else { return }
        let target = Self.scale(percent.load(ordering: .relaxed))
        let initial = previous.exchange(target, ordering: .relaxed)
        let a = from.assumingMemoryBound(to: Float.self)
        let b = into.assumingMemoryBound(to: Float.self)
        for frame in 0..<count {
            let g = initial == target ? target : initial + (target - initial) * Float(frame+1)/Float(count)
            b[frame*2] = a[frame*2] * g
            b[frame*2+1] = a[frame*2+1] * g
        }
        received.store(true, ordering: .relaxed)
    }
    static func selfTest() -> Bool {
        let gain = DisplayGain(50)
        let input: [Float] = [1,-1,0.5,-0.5]
        var output = [Float](repeating: 0, count: 4)
        func run() {
            input.withUnsafeBytes { src in
                output.withUnsafeMutableBytes { dst in
                    var i = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: 2, mDataByteSize: 16, mData: .init(mutating: src.baseAddress)))
                    var o = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: 2, mDataByteSize: 16, mData: dst.baseAddress))
                    gain.render(&i, &o)
                }
            }
        }
        run()
        guard output == [0.25,-0.25,0.125,-0.125] else { return false }
        gain.percent.store(0, ordering: .relaxed)
        run()
        guard output == [0.125,-0.125,0,0] else { return false }
        run()
        guard output == [0,0,0,0] else { return false }
        gain.percent.store(100, ordering: .relaxed)
        run(); run()
        return output == input && scale(-1) == 0 && scale(110) == 1
    }
}

/// A private aggregate uses the same display for its clock and output. It
/// never becomes the system output. Only the user's Start button creates a tap.
final class DisplayPlayback {
    let target: DisplayAudio.Device
    let gain: DisplayGain
    private var tap: AudioObjectID = 0
    private var aggregate: AudioObjectID = 0
    private var proc: AudioDeviceIOProcID?
    private var started = false
    init(target: DisplayAudio.Device, level: Int) {
        self.target = target
        gain = DisplayGain(level)
    }
    deinit { stop() }
    func stop() {
        if let proc {
            if started { AudioDeviceStop(aggregate, proc) }
            AudioDeviceDestroyIOProcID(aggregate, proc)
        }
        proc = nil
        started = false
        if aggregate != 0 { AudioHardwareDestroyAggregateDevice(aggregate); aggregate = 0 }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }
    private func check(_ status: OSStatus) throws {
        if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
    private func stereo(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Bool {
        guard let f = DisplayAudio.format(id, scope: scope) else { return false }
        return f.mFormatID == kAudioFormatLinearPCM && f.mFormatFlags & kAudioFormatFlagIsFloat != 0 &&
            f.mChannelsPerFrame == 2 && f.mBitsPerChannel == 32 && f.mBytesPerFrame == 8
    }
    func start() throws {
        guard DisplayAudio.routes().monitor == target, stereo(target.id, kAudioDevicePropertyScopeOutput) else { throw Failure.format }
        var pid = getpid()
        var own: AudioObjectID = 0
        var bytes: UInt32 = 4
        var key = DisplayAudio.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        try check(AudioObjectGetPropertyData(DisplayAudio.system, &key, 4, &pid, &bytes, &own))
        guard own != 0 else { throw Failure.noProcess }
        let description = CATapDescription(excludingProcesses: [own], deviceUID: target.uid, stream: 0)
        description.name = "Mac 工具集 · 32X3A"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        try check(AudioHardwareCreateProcessTap(description, &tap))
        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: description.name,
            kAudioAggregateDeviceUIDKey: "local.chen.mactoolkit.audio." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceMainSubDeviceKey: target.uid,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: target.uid]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                             kAudioSubTapDriftCompensationKey: true]],
            kAudioAggregateDeviceTapAutoStartKey: false
        ]
        try check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregate))
        guard stereo(aggregate, kAudioDevicePropertyScopeInput), stereo(aggregate, kAudioDevicePropertyScopeOutput) else { throw Failure.format }
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, nil) { [gain] _, input, _, output, _ in
            gain.render(input, output)
        })
        guard let proc else { throw Failure.noProcess }
        try check(AudioDeviceStart(aggregate, proc))
        started = true
        for _ in 0..<60 {
            if gain.received.load(ordering: .relaxed) { return }
            Thread.sleep(forTimeInterval: 0.02)
        }
        throw Failure.noStream
    }
    enum Failure: Error { case format, noProcess, noStream }
}

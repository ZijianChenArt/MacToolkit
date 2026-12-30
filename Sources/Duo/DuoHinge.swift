import Foundation
import IOKit.hid
import IOKit.pwr_mgt
import QuartzCore

/// The power manager reports lid changes even if the angle device went away
/// before its final sample. Keep only this event subscription during sleep.
final class DuoLidObserver {
    private let port: IONotificationPortRef
    private var token: io_object_t = 0
    private let changed: @MainActor (Bool) -> Void

    @MainActor init?(_ changed: @escaping @MainActor (Bool) -> Void) {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        self.port = port
        self.changed = changed
        let result = IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { context, _, type, argument in
            // kIOPMMessageClamshellStateChange in IOPM.h is a C-only macro.
            guard type == 0xe0034100, let context else { return }
            let closed = Int(bitPattern: argument) & Int(kClamshellStateBit) != 0
            let observer = Unmanaged<DuoLidObserver>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { observer.changed(closed) }
        }, Unmanaged.passUnretained(self).toOpaque(), &token)
        guard result == kIOReturnSuccess else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .commonModes)
    }

    deinit {
        if token != 0 { IOObjectRelease(token) }
        IONotificationPortDestroy(port)
    }
}

/// Keep one native subscription while the screen is still. Only movement
/// starts a burst of high-resolution samples, on a separate serial queue.
final class DuoHinge {
    static var lidClosed: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, nil, 0)?
            .takeRetainedValue() as? Bool == true
    }

    private let manager: IOHIDManager
    private let device: IOHIDDevice
    private let queue = DispatchQueue(label: "local.chen.mactoolkit.duo.hinge", qos: .userInitiated)
    private let report: Int
    let initial: Double
    private var previous: Double
    private var lastChange = 0.0
    private var lastPush = 0.0
    private var lastDegree: Double?
    private var failures = 0
    private var burst: DispatchSourceTimer?
    private var watchdog: DispatchSourceTimer?
    private var onChange: (@MainActor (Double?) -> Void)?
    private var followUntil = 0.0

    // The callback context remains valid until the manager drains its
    // cancellation handler, even across rapid screen and sleep changes.
    private final class Relay {
        weak var owner: DuoHinge?
    }

    init?() {
        let manager = IOHIDManagerCreate(nil, 0)
        let matching = [kIOHIDDeviceUsagePageKey: 0x20, kIOHIDDeviceUsageKey: 0x8a, kIOHIDVendorIDKey: 1452]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>,
              let device = devices.first(where: {
                  IOHIDDeviceGetProperty($0, kIOHIDBuiltInKey as CFString) as? Bool == true
              }), IOHIDManagerOpen(manager, 0) == kIOReturnSuccess else { return nil }
        let precise = Self.read(device, report: 7)
        guard let angle = precise ?? Self.read(device, report: 1) else {
            IOHIDManagerClose(manager, 0)
            return nil
        }
        report = precise == nil ? 1 : 7
        self.manager = manager
        self.device = device
        previous = angle
        initial = angle
    }

    private static func read(_ device: IOHIDDevice, report: Int) -> Double? {
        var bytes = [UInt8](repeating: 0, count: 8)
        var size = bytes.count
        guard IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, report, &bytes, &size) == kIOReturnSuccess,
              size >= 3, bytes[0] == report else { return nil }
        let degrees = Double(Int(bytes[1]) | Int(bytes[2]) << 8) / (report == 7 ? 100 : 1)
        return degrees <= 180 ? degrees : nil
    }

    func start(waking: Bool = false, _ onChange: @escaping @MainActor (Double?) -> Void) {
        self.onChange = onChange
        let relay = Relay()
        relay.owner = self
        IOHIDManagerRegisterInputReportCallback(manager, { context, result, _, _, id, bytes, length in
            guard let context, result == kIOReturnSuccess, id == 1, length >= 3 else { return }
            let ref = Unmanaged<Relay>.fromOpaque(context).takeUnretainedValue()
            ref.owner?.pushed(Double(Int(bytes[1]) | Int(bytes[2]) << 8))
        }, Unmanaged.passUnretained(relay).toOpaque())
        IOHIDManagerSetDispatchQueue(manager, queue)
        IOHIDManagerSetCancelHandler(manager) { withExtendedLifetime(relay) {} }
        lastPush = CACurrentMediaTime()
        let watchdog = DispatchSource.makeTimerSource(queue: queue)
        self.watchdog = watchdog
        watchdog.schedule(deadline: .now() + 2, repeating: 1, leeway: .milliseconds(100))
        watchdog.setEventHandler { [weak self] in
            guard let self, self.burst == nil, CACurrentMediaTime() - self.lastPush > 1.6 else { return }
            self.schedule(fast: false)
        }
        watchdog.resume()
        if waking {
            // The first push after wake can arrive after the lid is fully open.
            queue.async { [weak self] in self?.schedule(fast: true) }
        }
        IOHIDManagerActivate(manager)
    }

    private func pushed(_ angle: Double) {
        guard angle <= 180 else { return }
        let now = CACurrentMediaTime()
        let interval = now - lastPush
        lastPush = now
        // A single degree can cross the clear angle after parking. Compare
        // consecutive integer reports so identical pushes don't wake polling.
        let moved = angle != (lastDegree ?? previous.rounded())
        lastDegree = angle
        if burst == nil && moved {
            // If a slow notification missed the leading edge, keep watching
            // briefly for an immediate reversal, then return to push only.
            if interval > 0.3 && abs(previous - angle) >= 8 { followUntil = now + 2 }
            schedule(fast: true)
        } else if interval < 0.2 {
            followUntil = 0
        }
    }

    private func schedule(fast: Bool) {
        burst?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        burst = timer
        if fast { lastChange = CACurrentMediaTime() }
        timer.schedule(deadline: .now(), repeating: .milliseconds(fast ? 10 : 250),
                       leeway: .milliseconds(fast ? 1 : 30))
        timer.setEventHandler { [weak self] in self?.sample(fast: fast) }
        timer.resume()
    }

    private func sample(fast: Bool) {
        guard let angle = Self.read(device, report: report) else {
            failures += 1
            if failures == 4 {
                burst?.cancel()
                DispatchQueue.main.async { [onChange] in onChange?(nil) }
            }
            return
        }
        failures = 0
        let now = CACurrentMediaTime()
        // Fine reports fluctuate by a few hundredths of a degree at rest.
        if abs(angle - previous) >= (fast ? 0.16 : DuoMotion.resumeDelta) {
            previous = angle
            lastChange = now
            if !fast { schedule(fast: true) }
            DispatchQueue.main.async { [onChange] in onChange?(angle) }
        } else if !fast || now - lastChange >= 0.28 {
            if now >= followUntil && now - lastPush <= 1.6 {
                burst?.cancel()
                burst = nil
            } else if fast { schedule(fast: false) }
        }
    }

    deinit {
        burst?.cancel()
        watchdog?.cancel()
        if onChange != nil { IOHIDManagerCancel(manager) }
        IOHIDManagerClose(manager, 0)
    }
}

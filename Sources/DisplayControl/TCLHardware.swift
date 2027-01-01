import Foundation
import IOKit

/// Synchronous DDC/CI transactions. Run on a worker queue, never on the menu thread.
/// A missing device, unsupported feature or invalid reply yields nil, never a guessed value.
enum TCLHardware {
    private static let lock = NSLock()

    enum Feature: UInt8, CaseIterable {
        case brightness = 0x10, contrast = 0x12, volume = 0x62
        case red = 0x16, green = 0x18, blue = 0x1A
        var isGain: Bool { self == .red || self == .green || self == .blue }
    }
    struct Readings {
        var levels: [Feature:Int] = [:]
        var temperature: DisplayTemperature?
    }

    static func read() -> Readings {
        lock.lock()
        defer { lock.unlock() }
        guard let display = Display.find() else { return Readings() }
        var result = Readings()
        result.temperature = display.temperature()
        for feature in Feature.allCases {
            result.levels[feature] = display.get(feature.rawValue)?.percent
        }
        return result
    }

    /// Recheck the device's actual preset just before a gain write. A physical
    /// menu change since our last refresh must not overwrite another preset.
    static func set(_ feature: Feature, percent: Int) -> Int? {
        guard (0...100).contains(percent) else { return nil }
        let code = feature.rawValue
        lock.lock()
        defer { lock.unlock() }
        guard let display = Display.find(),
              !feature.isGain || display.temperature() == .user,
              let initial = display.get(code) else { return nil }
        let target = (percent * initial.maximum + 50) / 100
        if target == initial.current { return initial.percent }
        guard display.send([0x84, 0x03, code, UInt8(target >> 8), UInt8(target & 255)]) else { return nil }
        usleep(65_000)
        return display.get(code)?.percent
    }

    static func select(_ preset: DisplayTemperature) -> DisplayTemperature? {
        lock.lock()
        defer { lock.unlock() }
        guard let display = Display.find(), let before = display.temperature() else { return nil }
        if before == preset { return before }
        // A preset is a discrete VCP value. Never apply the percentage conversion.
        guard display.send([0x84, 0x03, 0x14, 0, preset.rawValue]) else { return nil }
        usleep(150_000)
        return display.temperature()
    }

    private struct Level {
        let current, maximum: Int
        var percent: Int { (100 * current + maximum / 2) / maximum }
    }

    // IOAVService is private to IOKit. Resolve it at runtime so unrelated features
    // keep working if a later macOS version removes the interface.
    private struct AV {
        typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
        typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
        let create: Create
        let receive, send: Transfer

        init?() {
            let scope = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
            guard let create = dlsym(scope, "IOAVServiceCreateWithService"),
                  let receive = dlsym(scope, "IOAVServiceReadI2C"),
                  let send = dlsym(scope, "IOAVServiceWriteI2C") else { return nil }
            self.create = unsafeBitCast(create, to: Create.self)
            self.receive = unsafeBitCast(receive, to: Transfer.self)
            self.send = unsafeBitCast(send, to: Transfer.self)
        }
    }

    private struct Display {
        let av: AV
        let service: CFTypeRef

        // Rebind on each transaction. Neither CG display indices nor port order
        // reliably identify the same monitor across reconnects.
        static func find() -> Display? {
            var iterator: io_iterator_t = 0
            guard let av = AV(),
                  IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"),
                                               &iterator) == KERN_SUCCESS else { return nil }
            defer { IOObjectRelease(iterator) }
            var match: Display?
            while true {
                let proxy = IOIteratorNext(iterator)
                if proxy == 0 { break }
                defer { IOObjectRelease(proxy) }
                let location = IORegistryEntryCreateCFProperty(proxy, "Location" as CFString, nil, 0)?
                    .takeRetainedValue() as? String
                guard location == "External" else { continue }
                guard let service = av.create(nil, proxy)?.takeRetainedValue() else { return nil }
                var edid = [UInt8](repeating: 0, count: 128)
                guard av.receive(service, 0x50, 0, &edid, 128) == KERN_SUCCESS,
                      edid.starts(with: [0, 255, 255, 255, 255, 255, 255, 0]),
                      edid.reduce(0, &+) == 0 else { return nil }
                guard edid[8] == 0x50, edid[9] == 0x6C, // TCL
                      stride(from: 54, through: 108, by: 18).contains(where: { offset in
                          let descriptor = edid[offset..<(offset + 18)]
                          return descriptor.starts(with: [0, 0, 0, 0xFC, 0]) &&
                              String(decoding: descriptor.dropFirst(5), as: UTF8.self)
                                  .trimmingCharacters(in: .whitespacesAndNewlines) == "32X3A"
                      }) else { continue }
                guard match == nil else { return nil }
                match = Display(av: av, service: service)
            }
            return IOIteratorIsValid(iterator) != 0 ? match : nil
        }

        func send(_ message: [UInt8]) -> Bool {
            var packet = message + [message.reduce(0x6E ^ 0x51, ^)]
            let size = UInt32(packet.count)
            usleep(25_000)
            return av.send(service, 0x37, 0x51, &packet, size) == KERN_SUCCESS
        }

        func temperature() -> DisplayTemperature? {
            guard let code = get(0x14)?.current, let raw = UInt8(exactly: code) else { return nil }
            return DisplayTemperature(rawValue: raw)
        }

        func get(_ code: UInt8) -> Level? {
            // Retry only Get VCP requests, never a Set. Ignore empty, stale or corrupt packets.
            for wait: useconds_t in [55_000, 90_000, 150_000] {
                guard send([0x82, 0x01, code]) else { continue }
                usleep(wait)
                var bytes = [UInt8](repeating: 0, count: 12)
                guard av.receive(service, 0x37, 0x51, &bytes, 12) == KERN_SUCCESS,
                      bytes.starts(with: [0x6E, 0x88, 0x02]), bytes[4] == code,
                      bytes.prefix(11).reduce(0x50, ^) == 0 else { continue }
                guard bytes[3] == 0, bytes[5] == 0 else { return nil }
                let maximum = Int(bytes[6]) * 256 + Int(bytes[7])
                let current = Int(bytes[8]) * 256 + Int(bytes[9])
                guard maximum > 0, current <= maximum else { return nil }
                return Level(current: current, maximum: maximum)
            }
            return nil
        }
    }
}

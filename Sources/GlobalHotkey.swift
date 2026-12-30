import AppKit
import Carbon
import SwiftUI

struct HotkeySpec: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32 // Carbon modifier flags (cmdKey, shiftKey, optionKey, controlKey)

    static let defaultScreenshot = HotkeySpec(
        keyCode: UInt32(kVK_ANSI_2),
        modifiers: UInt32(cmdKey | shiftKey)
    )
    static let defaultClipboard = HotkeySpec(
        keyCode: UInt32(kVK_ANSI_V),
        modifiers: UInt32(cmdKey | shiftKey)
    )

    var displayString: String {
        var parts: [String] = []
        if modifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
        parts.append(Self.keyName(for: keyCode))
        return parts.joined(separator: " ")
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        return result
    }

    private static let keyNames: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D",
        kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H",
        kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
        kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P",
        kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
        kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
        kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
        kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7",
        kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫",
        kVK_Escape: "Esc", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4",
        kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9",
        kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16",
        kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[",
        kVK_ANSI_RightBracket: "]", kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'",
        kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/", kVK_ANSI_Grave: "`",
        kVK_ANSI_Backslash: "\\",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_ForwardDelete: "⌦", kVK_Home: "↖", kVK_End: "↘",
        kVK_PageUp: "⇞", kVK_PageDown: "⇟"
    ]

    static func keyName(for code: UInt32) -> String {
        keyNames[Int(code)] ?? "Key\(code)"
    }

    static func load(forKey key: String, fallback: HotkeySpec) -> HotkeySpec {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(HotkeySpec.self, from: data) else {
            return fallback
        }
        return decoded
    }

    func save(forKey key: String) {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

@MainActor
final class GlobalHotkeyCenter {
    static let shared = GlobalHotkeyCenter()
    private static let signature: OSType = 0x4D544B48 // 'MTKH'
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private struct Registration {
        let spec: HotkeySpec
        let onRestore: ((Bool) -> Void)?
        let handler: () -> Void
    }
    private var registrations: [UInt32: Registration] = [:]
    private var eventHandler: EventHandlerRef?
    private var suspendCount = 0

    private init() {}

    private func installHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr, hotKeyID.signature == GlobalHotkeyCenter.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let id = hotKeyID.id
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        GlobalHotkeyCenter.shared.fire(id: id)
                    }
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &eventHandler
        )
        if status != noErr {
            eventHandler = nil
        }
    }

    private func fire(id: UInt32) {
        guard suspendCount == 0, refs[id] != nil else { return }
        registrations[id]?.handler()
    }

    @discardableResult
    func register(id: UInt32, spec: HotkeySpec, onRestore: ((Bool) -> Void)? = nil,
                  handler: @escaping () -> Void) -> Bool {
        unregister(id: id)
        // Never queue two shortcuts for the same combination while recording.
        guard !registrations.values.contains(where: { $0.spec == spec }),
              suspendCount > 0 || installRef(id: id, spec: spec) else { return false }
        registrations[id] = Registration(spec: spec, onRestore: onRestore, handler: handler)
        return true
    }

    @discardableResult
    private func installRef(id: UInt32, spec: HotkeySpec) -> Bool {
        installHandlerIfNeeded()
        guard eventHandler != nil else { return false }
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(
            spec.keyCode,
            spec.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        return true
    }

    func suspendAll() {
        suspendCount += 1
        guard suspendCount == 1 else { return }
        for (_, ref) in refs {
            UnregisterEventHotKey(ref)
        }
        refs.removeAll()
    }

    func resumeAll() {
        resumeAll(install: installRef)
    }

    private func resumeAll(install: (UInt32, HotkeySpec) -> Bool) {
        guard suspendCount > 0 else { return }
        suspendCount -= 1
        guard suspendCount == 0 else { return }
        for id in registrations.keys.sorted() where refs[id] == nil {
            guard let registration = registrations[id] else { continue }
            // Another app can claim the key during recording. Keep the desired binding
            // for the next retry but report whether Carbon actually granted it now.
            let restored = install(id, registration.spec)
            registration.onRestore?(restored)
        }
    }

    func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) {
            UnregisterEventHotKey(ref)
        }
        registrations.removeValue(forKey: id)
    }

    func unregisterAll() {
        for (_, ref) in refs {
            UnregisterEventHotKey(ref)
        }
        refs.removeAll()
        registrations.removeAll()
        suspendCount = 0
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
    }

    static func selfTest() -> Bool {
        // Simulate Carbon failures without installing a global shortcut or event handler.
        let center = GlobalHotkeyCenter()
        center.suspendAll()
        center.suspendAll()
        var fired = false
        var restored: [Bool] = []
        guard center.register(id: 1, spec: .defaultScreenshot, onRestore: { restored.append($0) },
                              handler: { fired = true }),
              !center.register(id: 2, spec: .defaultScreenshot, handler: {}),
              center.registrations.count == 1, center.registrations[2] == nil else { return false }
        center.resumeAll { _, _ in true }
        center.fire(id: 1)
        guard !fired, restored.isEmpty,
              center.register(id: 2, spec: .defaultClipboard, handler: {}) else { return false }
        center.resumeAll { id, _ in id != 1 }
        center.fire(id: 1)
        guard !fired, restored == [false] else { return false }
        center.suspendAll()
        center.resumeAll { _, _ in true }
        guard restored == [false, true] else { return false }
        center.suspendAll()
        center.unregister(id: 1)
        guard center.register(id: 2, spec: .defaultScreenshot, handler: {}) else { return false }
        center.resumeAll { _, _ in false }
        return restored == [false, true] &&
            center.refs.isEmpty && center.eventHandler == nil &&
            HotkeySpec.keyName(for: UInt32(kVK_F13)) == "F13"
    }
}

private let hotkeyRecorderCancelNotification = Notification.Name("local.chen.mactoolkit.hotkeyRecorderCancel")

struct HotkeyRecorderButton: View {
    @Binding var spec: HotkeySpec
    var defaultSpec: HotkeySpec
    @State private var recording = false
    @State private var monitor: Any?
    @State private var observers: [NSObjectProtocol] = []
    @State private var recorderID = UUID()

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if recording { stopRecording() } else { startRecording() }
            } label: {
                Text(recording ? "请按下快捷键…" : spec.displayString)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .frame(minWidth: 84)
            }
            .buttonStyle(.bordered)
            .tint(recording ? .accentColor : nil)
            .accessibilityLabel(recording ? "取消录入快捷键" : "录入快捷键")
            .accessibilityValue(recording ? "等待按键" : spec.displayString)
            .help(recording ? "按下带修饰键的快捷键，按 Esc 取消" : "点击更改快捷键")
            if spec != defaultSpec {
                Button {
                    stopRecording()
                    spec = defaultSpec
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .help("恢复默认快捷键（\(defaultSpec.displayString)）")
                .accessibilityLabel("恢复默认快捷键")
            }
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        NotificationCenter.default.post(name: hotkeyRecorderCancelNotification, object: recorderID)
        if recording { stopRecording() }
        recording = true
        GlobalHotkeyCenter.shared.suspendAll()
        let nc = NotificationCenter.default
        let cancelHandler: (Notification) -> Void = { note in
            if let sender = note.object as? UUID, sender == recorderID { return }
            MainActor.assumeIsolated { stopRecording() }
        }
        observers = [
            nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main, using: cancelHandler),
            nc.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main, using: cancelHandler),
            nc.addObserver(forName: hotkeyRecorderCancelNotification, object: nil, queue: .main, using: cancelHandler)
        ]
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }
            let mods = HotkeySpec.carbonModifiers(from: event.modifierFlags)
            guard mods != 0 else { return nil }
            let newSpec = HotkeySpec(keyCode: UInt32(event.keyCode), modifiers: mods)
            stopRecording()
            spec = newSpec
            return nil
        }
        if monitor == nil { stopRecording() }
    }

    private func stopRecording() {
        let wasRecording = recording
        recording = false
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
        observers.removeAll()
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if wasRecording {
            GlobalHotkeyCenter.shared.resumeAll()
        }
    }
}

import AppKit
import Carbon
import CoreGraphics

enum RelayModifier: String, Codable, CaseIterable {
    case leftControl, rightControl, leftShift, rightShift
    case leftOption, rightOption, leftCommand, rightCommand, fn

    var key: CGKeyCode {
        switch self {
        case .leftControl: CGKeyCode(kVK_Control)
        case .rightControl: CGKeyCode(kVK_RightControl)
        case .leftShift: CGKeyCode(kVK_Shift)
        case .rightShift: CGKeyCode(kVK_RightShift)
        case .leftOption: CGKeyCode(kVK_Option)
        case .rightOption: CGKeyCode(kVK_RightOption)
        case .leftCommand: CGKeyCode(kVK_Command)
        case .rightCommand: 54
        case .fn: CGKeyCode(kVK_Function)
        }
    }

    var shared: CGEventFlags {
        switch self {
        case .leftControl, .rightControl: .maskControl
        case .leftShift, .rightShift: .maskShift
        case .leftOption, .rightOption: .maskAlternate
        case .leftCommand, .rightCommand: .maskCommand
        case .fn: .maskSecondaryFn
        }
    }

    var sideFlag: UInt64 {
        // IOKit's IOLLEvent.h defines device-side flags separately from shared flags.
        switch self {
        case .leftControl: 0x0001
        case .rightControl: 0x2000
        case .leftShift: 0x0002
        case .rightShift: 0x0004
        case .leftOption: 0x0020
        case .rightOption: 0x0040
        case .leftCommand: 0x0008
        case .rightCommand: 0x0010
        case .fn: 0
        }
    }

    var fullFlag: UInt64 { shared.rawValue | sideFlag }

    var label: String {
        switch self {
        case .leftControl: "左 ⌃"
        case .rightControl: "右 ⌃"
        case .leftShift: "左 ⇧"
        case .rightShift: "右 ⇧"
        case .leftOption: "左 ⌥"
        case .rightOption: "右 ⌥"
        case .leftCommand: "左 ⌘"
        case .rightCommand: "右 ⌘"
        case .fn: "Fn"
        }
    }

    static let sharedFlags = allCases.reduce(UInt64(0)) { $0 | $1.shared.rawValue }
    static let generic: [RelayModifier] = [.leftControl, .leftShift, .leftOption, .leftCommand, .fn]

    static func held(in flags: UInt64, explicitFn: Bool = true) -> Set<Self> {
        Set(allCases.filter { modifier in
            modifier == .fn
                ? explicitFn && flags & modifier.shared.rawValue != 0
                : flags & modifier.sideFlag != 0
        })
    }

    static func recorded(in flags: UInt64, observed: Set<Self>, explicitFn: Bool = true) -> Set<Self> {
        let marked = held(in: flags, explicitFn: explicitFn)
        return marked.union(observed.filter { modifier in
            (explicitFn || modifier != .fn) &&
            flags & modifier.shared.rawValue != 0 &&
            !marked.contains { $0.shared == modifier.shared }
        })
    }

    static func unsided(in flags: UInt64, explicitFn: Bool) -> [Self] {
        generic.filter { flags & $0.shared.rawValue != 0 && ($0 != .fn || explicitFn) }
    }
}

struct RelayInput {
    let type: CGEventType
    let key: CGKeyCode
    let flags: UInt64
    var repeated = false

    init(type: CGEventType, key: CGKeyCode, flags: UInt64, repeated: Bool = false) {
        self.type = type
        self.key = key
        self.flags = flags
        self.repeated = repeated
    }

    init(_ event: CGEvent) {
        self.init(type: event.type, key: CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)),
                  flags: event.flags.rawValue, repeated: event.type == .keyDown &&
                    event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
    }

    var held: Set<RelayModifier> { RelayModifier.held(in: flags) }
    var modifiersCleared: Bool { flags & RelayModifier.sharedFlags == 0 }

    fileprivate static let functionKeyCodes: [Int] = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8,
        kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15,
        kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]

    // The Fn flag is also part of a native function/navigation key. Only an
    // observed modifier press distinguishes Fn+F13 from F13 on those keys.
    func hasExplicitFn(observed: Set<RelayModifier>) -> Bool {
        guard flags & CGEventFlags.maskSecondaryFn.rawValue != 0 else { return false }
        if observed.contains(.fn) { return true }
        switch Int(key) {
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
             kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete, kVK_Help:
            return false
        default:
            return !Self.functionKeyCodes.contains(Int(key))
        }
    }
}

struct RelayShortcut: Codable, Equatable {
    let key: CGKeyCode?
    let modifiers: [RelayModifier]
    let genericOnly: Bool
    let keyLabel: String?

    init(key: CGKeyCode? = nil, modifiers: [RelayModifier], genericOnly: Bool = false,
         keyLabel: String? = nil) {
        self.key = key
        self.modifiers = modifiers
        self.genericOnly = genericOnly
        self.keyLabel = keyLabel
    }

    static let trigger = RelayShortcut(key: CGKeyCode(kVK_ANSI_9), modifiers: [.leftControl, .leftShift],
                                       genericOnly: true, keyLabel: "9")
    static let command = RelayShortcut(modifiers: [.rightOption])

    var display: String {
        let labels = modifiers.map { modifier in
            genericOnly ? String(modifier.label.split(separator: " ").last ?? "") : modifier.label
        }
        return (labels + [keyLabel].compactMap { $0 }).joined(separator: " + ")
    }

    var shared: UInt64 { modifiers.reduce(0) { $0 | $1.shared.rawValue } }
    private var sides: UInt64 { modifiers.reduce(0) { $0 | $1.sideFlag } }

    func overlaps(_ other: RelayShortcut) -> Bool {
        key == other.key && shared == other.shared &&
            (genericOnly || other.genericOnly || sides == other.sides)
    }

    func stillHeld(_ input: RelayInput) -> Bool {
        guard input.flags & shared == shared else { return false }
        if genericOnly { return true }
        // Software shortcuts may omit sided bits for some or all modifiers.
        for mod in modifiers where mod.sideFlag != 0 {
            if input.flags & mod.sideFlag == 0 &&
                input.held.contains(where: { $0.shared == mod.shared }) { return false }
        }
        return true
    }

    func matchesKeyDown(_ input: RelayInput, observed: Set<RelayModifier> = []) -> Bool {
        guard input.type == .keyDown, input.key == (key ?? UInt16.max) else { return false }
        // Options+ marks the one synthetic key-down for a modifier-only chord as a repeat.
        if key != nil && input.repeated { return false }
        if key == nil && modifiers.isEmpty { return false }
        var flags = input.flags & RelayModifier.sharedFlags
        if flags & CGEventFlags.maskSecondaryFn.rawValue != 0 && !input.hasExplicitFn(observed: observed) {
            flags &= ~CGEventFlags.maskSecondaryFn.rawValue
        }
        guard flags == shared else { return false }
        if genericOnly { return true }
        let known = RelayModifier.recorded(in: input.flags, observed: observed)
        let knownSides = known.reduce(UInt64(0)) { $0 | $1.sideFlag }
        guard knownSides & ~sides == 0 else { return false }
        // The shared bit alone cannot distinguish one Shift from both Shifts.
        // Respect every requested side where the device supplied side information.
        return modifiers.allSatisfy { modifier in
            known.contains(modifier) || !known.contains { $0.shared == modifier.shared }
        }
    }

    func matchesModifierPress(_ input: RelayInput, previous: Set<RelayModifier>) -> Bool {
        guard key == nil, input.type == .flagsChanged,
              input.flags & RelayModifier.sharedFlags == shared,
              let changed = RelayModifier.allCases.first(where: { $0.key == input.key }),
              !previous.contains(changed), input.held.contains(changed) else { return false }
        if genericOnly { return true }
        return input.held == Set(modifiers)
    }

    struct Output: Equatable {
        let type: CGEventType
        let key: CGKeyCode
        let flags: UInt64

        func makeEvent(source: CGEventSource?, marker: Int64) -> CGEvent? {
            let pressed = type == .keyDown || (type == .flagsChanged && flags != 0)
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: pressed)
            else { return nil }
            event.type = type
            event.flags = CGEventFlags(rawValue: flags)
            event.setIntegerValueField(.eventSourceUserData, value: marker)
            return event
        }
    }

    func outputSequence() -> (press: [Output], release: [Output]) {
        var held: [RelayModifier] = []
        var press: [Output] = []
        var release: [Output] = []
        func flags() -> UInt64 { held.reduce(0) { $0 | $1.fullFlag } }
        for modifier in modifiers {
            held.append(modifier)
            press.append(Output(type: .flagsChanged, key: modifier.key, flags: flags()))
        }
        if let key {
            press.append(Output(type: .keyDown, key: key, flags: flags()))
            release.append(Output(type: .keyUp, key: key, flags: flags()))
        }
        while let modifier = held.popLast() {
            release.append(Output(type: .flagsChanged, key: modifier.key, flags: flags()))
        }
        return (press, release)
    }
}

struct ShortcutRecording {
    private(set) var candidate: RelayShortcut?
    private var peakModifiers: Set<RelayModifier> = []
    private var hasMainKey = false
    private var fnHeld = false
    private var observedModifiers: Set<RelayModifier> = []

    mutating func read(_ event: RelayInput, label: String?) {
        if event.type == .flagsChanged {
            if event.key == RelayModifier.fn.key { fnHeld = !event.modifiersCleared &&
                event.flags & CGEventFlags.maskSecondaryFn.rawValue != 0 }
            let observed = RelayModifier.held(in: event.flags, explicitFn: fnHeld)
            observedModifiers = observed
            let generic = RelayModifier.unsided(in: event.flags, explicitFn: fnHeld)
            let missingSide = generic.contains { mod in !observed.contains(where: { $0.shared == mod.shared }) }
            let held = missingSide ? Set(generic) : observed
            if held.isEmpty {
                peakModifiers = []
                hasMainKey = false
            } else if held.count > peakModifiers.count {
                peakModifiers = held
                if !hasMainKey { candidate = RelayShortcut(modifiers: ordered(held), genericOnly: missingSide) }
            }
            return
        }
        guard event.type == .keyDown, !event.repeated || event.key == UInt16.max else { return }
        let explicitFn = event.hasExplicitFn(observed: observedModifiers)
        let actual = RelayModifier.recorded(in: event.flags, observed: observedModifiers, explicitFn: explicitFn)
        let selected = RelayModifier.unsided(in: event.flags, explicitFn: explicitFn)
        let genericOnly = selected.contains { mod in !actual.contains(where: { $0.shared == mod.shared }) }
        let modifiers = genericOnly ? selected : ordered(actual)
        if event.key == UInt16.max {
            if !modifiers.isEmpty {
                candidate = RelayShortcut(modifiers: modifiers, genericOnly: true)
            }
        } else if let label {
            candidate = RelayShortcut(key: event.key, modifiers: modifiers,
                                      genericOnly: genericOnly && !modifiers.isEmpty, keyLabel: label)
            hasMainKey = true
        }
    }

    private func ordered(_ modifiers: Set<RelayModifier>) -> [RelayModifier] {
        RelayModifier.allCases.filter { modifiers.contains($0) }
    }

    private static let namedKeyLabels: [Int: String] = [
        kVK_Return: "回车", kVK_Tab: "Tab", kVK_Space: "空格",
        kVK_Delete: "⌫", kVK_Escape: "Esc", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down"
    ]
    private static let numberKeyCodes: [Int] = [
        kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
        kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9
    ]
    static func keyLabel(_ event: NSEvent) -> String? {
        let code = Int(event.keyCode)
        if let name = namedKeyLabels[code] { return name }
        if let index = numberKeyCodes.firstIndex(of: code) { return String(index) }
        if let index = RelayInput.functionKeyCodes.firstIndex(of: code) { return "F\(index + 1)" }
        guard event.keyCode != UInt16.max else { return nil }
        if let characters = event.charactersIgnoringModifiers,
           !characters.isEmpty, characters.unicodeScalars.allSatisfy({
               !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value)
           }) {
            return characters.uppercased()
        }
        return "键码 \(code)"
    }

    static func selfTest() -> Bool {
        let logi = RelayInput(type: .keyDown, key: 25, flags: 0x00060000)
        let physical = RelayInput(type: .keyDown, key: 25, flags: 0x00060103)
        var recorder = ShortcutRecording()
        recorder.read(RelayInput(type: .flagsChanged, key: 61, flags: 0x00080040), label: nil)
        recorder.read(RelayInput(type: .flagsChanged, key: 61, flags: 0), label: nil)
        let option = RelayShortcut.command.outputSequence()
        guard recorder.candidate == .command,
              option.press.count == 1, option.release.count == 1,
              option.press[0] == RelayShortcut.Output(type: .flagsChanged, key: 61, flags: 0x00080040),
              option.release[0] == RelayShortcut.Output(type: .flagsChanged, key: 61, flags: 0),
              RelayShortcut.trigger.matchesKeyDown(logi), RelayShortcut.trigger.matchesKeyDown(physical)
        else { return false }
        recorder.read(RelayInput(type: .flagsChanged, key: 59, flags: 0x00040001), label: nil)
        recorder.read(RelayInput(type: .flagsChanged, key: 56, flags: 0x00060003), label: nil)
        // Some delivery paths put the side bits on flagsChanged only.
        recorder.read(logi, label: "9")
        recorder.read(RelayInput(type: .flagsChanged, key: 56, flags: 0x00040001), label: nil)
        recorder.read(RelayInput(type: .flagsChanged, key: 59, flags: 0), label: nil)
        guard let chord = recorder.candidate, chord.matchesKeyDown(logi),
              chord.matchesKeyDown(physical), chord.outputSequence().press.last?.key == 25,
              !chord.genericOnly, chord.modifiers == [.leftControl, .leftShift],
              !chord.matchesKeyDown(RelayInput(type: .keyDown, key: 25, flags: 0x00062004)),
              !chord.matchesKeyDown(logi, observed: [.rightControl, .rightShift]),
              chord.outputSequence().release.last?.flags == 0,
              let archived = try? JSONEncoder().encode(chord),
              (try? JSONDecoder().decode(RelayShortcut.self, from: archived)) == chord else { return false }
        let bare = RelayShortcut(key: CGKeyCode(kVK_F13), modifiers: [], keyLabel: "F13")
        let fnF13 = RelayShortcut(key: CGKeyCode(kVK_F13), modifiers: [.fn], keyLabel: "F13")
        let f13 = RelayInput(type: .keyDown, key: CGKeyCode(kVK_F13), flags: RelayModifier.fn.fullFlag)
        var fnRecorder = ShortcutRecording()
        fnRecorder.read(f13, label: "F13")
        guard fnRecorder.candidate == bare, bare.matchesKeyDown(f13), !fnF13.matchesKeyDown(f13) else { return false }
        fnRecorder.read(RelayInput(type: .flagsChanged, key: RelayModifier.fn.key, flags: RelayModifier.fn.fullFlag), label: nil)
        fnRecorder.read(f13, label: "F13")
        guard fnRecorder.candidate == fnF13, fnF13.matchesKeyDown(f13, observed: [.fn]),
              !bare.matchesKeyDown(f13, observed: [.fn]) else { return false }
        let both = RelayShortcut(key: 12, modifiers: [.leftShift, .rightShift])
        let pair = RelayInput(type: .keyDown, key: 12, flags: 0x20006)
        let unsided = RelayInput(type: .keyDown, key: 12, flags: 0x20000)
        guard both.matchesKeyDown(pair), both.matchesKeyDown(unsided),
              !both.matchesKeyDown(RelayInput(type: .keyDown, key: 12, flags: 0x20002)),
              !both.matchesKeyDown(unsided, observed: [.rightShift]),
              both.matchesKeyDown(unsided, observed: [.leftShift, .rightShift]) else { return false }
        let threeModifiers = RelayShortcut(modifiers: [.leftControl, .leftShift, .leftCommand])
        let logitechPress = RelayInput(type: .keyDown, key: UInt16.max, flags: 0x00160000, repeated: true)
        let leftPress = RelayInput(type: .flagsChanged, key: 56, flags: 0x0016010B)
        let rightPress = RelayInput(type: .flagsChanged, key: 60, flags: 0x0016010D)
        var mouseRecorder = ShortcutRecording()
        mouseRecorder.read(logitechPress, label: nil)
        return threeModifiers.matchesKeyDown(logitechPress) &&
            threeModifiers.matchesModifierPress(leftPress, previous: [.leftControl, .leftCommand]) &&
            !threeModifiers.matchesModifierPress(rightPress, previous: [.leftControl, .leftCommand]) &&
            !threeModifiers.matchesModifierPress(leftPress, previous: [.leftControl, .leftShift, .leftCommand]) &&
            mouseRecorder.candidate?.genericOnly == true &&
            mouseRecorder.candidate?.modifiers == threeModifiers.modifiers &&
            RelayShortcut.command.matchesModifierPress(RelayInput(type: .flagsChanged, key: 61, flags: 0x80040),
                                                       previous: [])
    }
}

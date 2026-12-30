import Foundation
import CoreGraphics

enum KeyMode: String, CaseIterable, Codable {
    case click, hold
    var title: String { self == .click ? "单击" : "按住" }
}

struct KeyRule: Identifiable, Codable, Equatable {
    var id = UUID()
    var trigger: RelayShortcut
    var command: RelayShortcut
    var mode: KeyMode = .click
    var enabled = true

    static func legacy(_ preferences: [String: Any]) -> KeyRule {
        func shortcut(_ key: String, fallback: RelayShortcut) -> RelayShortcut {
            guard let data = preferences[key] as? Data,
                  let shortcut = try? JSONDecoder().decode(RelayShortcut.self, from: data),
                  shortcut.key != nil || !shortcut.modifiers.isEmpty else { return fallback }
            return shortcut
        }
        return KeyRule(trigger: shortcut("relay.trigger.v2", fallback: .trigger),
                       command: shortcut("relay.command.v2", fallback: .command))
    }
}

// Keep only matched shortcuts and the current modifier state. Never collect text.
struct KeyRouting {
    enum Action: Equatable {
        case click(KeyRule), hold(KeyRule), release(UUID), ambiguous
    }
    struct Result {
        var consume = false
        var actions: [Action] = []
    }

    private var previous: Set<RelayModifier> = []
    private var previousFlags: UInt64 = 0
    private var chord: KeyRule?
    private var pressed: [CGKeyCode: KeyRule] = [:]
    private var consumed: Set<CGKeyCode> = []
    private var chordUsed = false
    private let candidates: [CGKeyCode: [KeyRule]]

    init(rules: [KeyRule]) {
        // Modifier-only rules also receive the synthetic key used by Options+.
        candidates = Dictionary(grouping: rules.filter(\.enabled)) { $0.trigger.key ?? .max }
    }

    mutating func read(_ input: RelayInput, dragging: @autoclosure () -> Bool = false) -> Result {
        var result = Result()
        switch input.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if let current = chord, current.mode == .hold {
                result.actions.append(.release(current.id))
            }
            chord = nil
            chordUsed = !input.modifiersCleared
        case .flagsChanged:
            let prior = previous
            let priorFlags = previousFlags
            previous = input.held
            previousFlags = input.flags & RelayModifier.sharedFlags
            if input.modifiersCleared { chordUsed = false }
            // Release as soon as a required modifier leaves a held combination.
            for (code, rule) in pressed where rule.mode == .hold && !rule.trigger.stillHeld(input) {
                pressed.removeValue(forKey: code)
                result.actions.append(.release(rule.id))
            }
            guard let modifierRules = candidates[.max] else { break }
            let dragging = dragging()
            if dragging { chordUsed = !input.modifiersCleared }
            if let current = chord {
                if current.mode == .hold {
                    if dragging || !current.trigger.stillHeld(input) {
                        chord = nil
                        result.actions.append(.release(current.id))
                    }
                } else if dragging {
                    chord = nil
                } else if input.modifiersCleared {
                    result.actions.append(.click(current))
                    chord = nil
                } else if input.flags & RelayModifier.sharedFlags & ~current.trigger.shared != 0 ||
                            (!current.trigger.genericOnly && !input.held.isSubset(of: Set(current.trigger.modifiers))) {
                    chord = nil
                }
            }
            guard !dragging, !chordUsed, chord == nil, !input.modifiersCleared else { break }
            let matches = modifierRules.filter { rule in
                guard rule.trigger.key == nil else { return false }
                if rule.trigger.matchesModifierPress(input, previous: prior) { return true }
                // Some utilities emit only flagsChanged with no sided key code.
                return previousFlags & ~priorFlags != 0 && previousFlags == rule.trigger.shared &&
                    rule.trigger.stillHeld(input)
            }
            if matches.count > 1 {
                result.actions.append(.ambiguous)
            } else if let rule = matches.first {
                chord = rule
                if rule.mode == .hold { result.actions.append(.hold(rule)) }
            }
            // Preserve native modifier events for system shortcuts and Finder drag/copy.
        case .keyDown:
            if consumed.contains(input.key) {
                result.consume = true
                break
            }
            if input.key != UInt16.max {
                chordUsed = !input.modifiersCleared
                if let current = chord, current.mode == .click { chord = nil }
            }
            // A normal keystroke should not query global mouse state or scan unrelated rules.
            guard let rules = candidates[input.key] else { break }
            let matches = rules.filter { $0.trigger.matchesKeyDown(input, observed: previous) }
            guard let rule = matches.first, !dragging() else { break }
            guard matches.count <= 1 else {
                result.actions.append(.ambiguous)
                break
            }
            if input.key == UInt16.max {
                // Options+ may use a synthetic repeated key with no ordinary main key.
                guard chord?.id != rule.id else {
                    consumed.insert(input.key)
                    result.consume = true
                    break
                }
                if let previousChord = chord, previousChord.mode == .hold {
                    result.actions.append(.release(previousChord.id))
                }
                chord = rule
            } else {
                pressed[input.key] = rule
            }
            consumed.insert(input.key)
            result.consume = true
            if rule.mode == .hold { result.actions.append(.hold(rule)) }
        case .keyUp:
            guard consumed.remove(input.key) != nil else { break }
            result.consume = true
            var rule = pressed.removeValue(forKey: input.key)
            if input.key == UInt16.max {
                rule = chord
                chord = nil
            }
            if let rule {
                if rule.mode == .hold { result.actions.append(.release(rule.id)) }
                else if !dragging() { result.actions.append(.click(rule)) }
            }
        default:
            break
        }
        if input.modifiersCleared { consumed.remove(UInt16.max) }
        return result
    }

    static func selfTest() -> Bool {
        let left = RelayShortcut(modifiers: [.leftControl, .leftShift, .leftCommand])
        let physical = KeyRule(trigger: left, command: .command)
        let second = KeyRule(trigger: .trigger, command: left, mode: .hold)
        let rules = [physical, second]
        var router = KeyRouting(rules: rules)
        func send(_ type: CGEventType, _ key: CGKeyCode, _ flags: UInt64, _ repeated: Bool = false) -> Result {
            router.read(RelayInput(type: type, key: key, flags: flags, repeated: repeated))
        }
        guard send(.flagsChanged, 55, 0x16010b).actions.isEmpty,
              send(.flagsChanged, 55, 0).actions == [.click(physical)],
              send(.keyDown, .max, 0x160000, true).consume,
              send(.flagsChanged, .max, 0).actions == [.click(physical)],
              send(.keyUp, .max, 0).actions.isEmpty,
              send(.keyDown, 25, 0x060000).actions == [.hold(second)],
              send(.keyDown, 25, 0x060000, true).actions.isEmpty,
              send(.keyUp, 25, 0).actions == [.release(second.id)],
              send(.flagsChanged, 55, 0x16010b).actions.isEmpty,
              send(.keyDown, 0, 0x16010b).actions.isEmpty,
              send(.flagsChanged, 55, 0).actions.isEmpty,
              send(.flagsChanged, 55, 0x16010b).actions.isEmpty,
              send(.leftMouseDown, 0, 0x16010b).actions.isEmpty,
              send(.flagsChanged, 55, 0).actions.isEmpty else { return false }
        var held = physical
        held.mode = .hold
        let down = RelayInput(type: .flagsChanged, key: 55, flags: 0x16010b)
        let up = RelayInput(type: .flagsChanged, key: 55, flags: 0x060103)
        router = KeyRouting(rules: [held])
        guard router.read(down).actions == [.hold(held)],
              router.read(up).actions == [.release(held.id)],
              router.read(down, dragging: true).actions.isEmpty,
              let encoded = try? JSONEncoder().encode(rules),
              (try? JSONDecoder().decode([KeyRule].self, from: encoded)) == rules else { return false }
        router = KeyRouting(rules: [held])
        let unsided = RelayInput(type: .flagsChanged, key: .max, flags: 0x160000)
        let cleared = RelayInput(type: .flagsChanged, key: .max, flags: 0)
        var recorder = ShortcutRecording()
        recorder.read(unsided, label: nil)
        recorder.read(cleared, label: nil)
        guard recorder.candidate?.genericOnly == true,
              recorder.candidate?.overlaps(left) == true,
              router.read(unsided).actions == [.hold(held)],
              router.read(cleared).actions == [.release(held.id)] else { return false }
        let other = KeyRule(trigger: RelayShortcut(modifiers: [.rightControl, .rightShift, .rightCommand]),
                            command: .command)
        router = KeyRouting(rules: [physical, other])
        guard router.read(unsided).actions == [.ambiguous],
              router.read(cleared).actions.isEmpty,
              router.read(down).actions.isEmpty,
              router.read(cleared).actions == [.click(physical)] else { return false }

        // Verify overwriting an active .hold chord on synthetic UInt16.max emits .release first
        let altHeld = KeyRule(trigger: RelayShortcut(modifiers: [.rightOption, .rightCommand], genericOnly: true),
                              command: .command, mode: .hold)
        router = KeyRouting(rules: [held, altHeld])
        let activateHeld = RelayInput(type: .flagsChanged, key: 55, flags: 0x16010b)
        let synthB = RelayInput(type: .keyDown, key: .max, flags: 0x180000)
        guard router.read(activateHeld).actions == [.hold(held)],
              router.read(synthB).actions == [.release(held.id), .hold(altHeld)] else {
            return false
        }
        // Disabled rules and unrelated keys must not trigger the mouse-state query.
        var disabled = physical
        disabled.enabled = false
        router = KeyRouting(rules: [disabled, second])
        var queries = 0
        func dragging() -> Bool { queries += 1; return false }
        guard router.read(down, dragging: dragging()).actions.isEmpty,
              !router.read(RelayInput(type: .keyDown, key: 0, flags: 0), dragging: dragging()).consume,
              !router.read(RelayInput(type: .keyUp, key: 0, flags: 0), dragging: dragging()).consume,
              !router.read(RelayInput(type: .keyDown, key: 25, flags: 0), dragging: dragging()).consume,
              queries == 0,
              !router.read(RelayInput(type: .keyDown, key: 25, flags: 0x060000), dragging: true).consume,
              send(.keyDown, 25, 0x060000).actions == [.hold(second)],
              send(.flagsChanged, 56, 0).actions == [.release(second.id)],
              send(.keyUp, 25, 0).consume else { return false }
        let fn = RelayModifier.fn.fullFlag
        let a = KeyRule(trigger: RelayShortcut(key: 0, modifiers: []), command: .command)
        let fnA = KeyRule(trigger: RelayShortcut(key: 0, modifiers: [.fn]), command: .trigger)
        for group in [[a], [fnA], [a, fnA]] {
            router = KeyRouting(rules: group)
            _ = send(.flagsChanged, RelayModifier.fn.key, fn)
            let press = send(.keyDown, 0, fn)
            guard press.consume == group.contains(fnA), press.actions.isEmpty,
                  send(.keyUp, 0, fn).actions == (group.contains(fnA) ? [.click(fnA)] : []),
                  send(.flagsChanged, RelayModifier.fn.key, 0).actions.isEmpty,
                  send(.keyDown, 0, 0).consume == group.contains(a),
                  send(.keyUp, 0, 0).actions == (group.contains(a) ? [.click(a)] : []) else { return false }
        }
        return true
    }
}

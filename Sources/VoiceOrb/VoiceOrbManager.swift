import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import SwiftUI

enum VoiceOrbPlacement: String, CaseIterable, Identifiable, Codable {
    case left
    case beside
    case caretAbove
    case above

    var id: String { rawValue }

    var title: String {
        switch self {
        case .left: return "对话框左侧（推荐，不遮挡内容）"
        case .beside: return "对话框右侧"
        case .caretAbove: return "输入光标上方"
        case .above: return "对话框上方"
        }
    }
}

enum VoiceOrbTriggerStyle: String, CaseIterable, Identifiable, Codable {
    case tap
    case doubleTap
    case hold

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tap: return "单击触发"
        case .doubleTap: return "双击触发（如双击 Fn）"
        case .hold: return "按住说话（松开结束）"
        }
    }

    var shortTitle: String {
        switch self {
        case .tap: return "单击"
        case .doubleTap: return "双击"
        case .hold: return "按住"
        }
    }
}

struct VoiceOrbShortcutConfig: Codable, Equatable {
    var shortcut: RelayShortcut
    var triggerStyle: VoiceOrbTriggerStyle

    var displayText: String {
        switch triggerStyle {
        case .tap: return shortcut.display
        case .doubleTap: return "双击 \(shortcut.display)"
        case .hold: return "按住 \(shortcut.display)"
        }
    }
}

@MainActor
final class VoiceOrbManager: ObservableObject {
    private static let shortcutKey = "voiceOrb.shortcut.v1"
    private static let placementKey = "voiceOrb.placement.v1"
    private static let syntheticMarker: Int64 = 0x564F_4943_454F_5242

    nonisolated static let orbSize: CGFloat = 32
    static let panelPadding: CGFloat = 12
    private static let offsetKey = "voiceOrb.offset.v1"
    @Published private(set) var offset = NSPointFromString(UserDefaults.standard.string(forKey: VoiceOrbManager.offsetKey) ?? "{0, 0}")
    private var baseFrame = NSRect.zero
    private var probing = false
    private var lastProbeTime: TimeInterval = 0

    func resetOffset() {
        offset = .zero
        UserDefaults.standard.removeObject(forKey: Self.offsetKey)
        lastProbeTime = 0
        pollFocusedElement(animated: true)
    }

    static func bounded(_ frame: NSRect, in area: NSRect) -> NSRect {
        var result = frame
        result.origin.x = min(max(frame.minX, area.minX + 6), area.maxX - frame.width - 6)
        result.origin.y = min(max(frame.minY, area.minY + 6), area.maxY - frame.height - 6)
        return result
    }

    @Published private(set) var isRunning = false
    @Published private(set) var isOrbVisible = false
    @Published private(set) var isHolding = false
    @Published private(set) var lastFocusedApp = ""
    @Published var isRecordingShortcut = false {
        didSet {
            if isRecordingShortcut { hideOrb(animated: true) }
        }
    }

    @Published var config: VoiceOrbShortcutConfig? {
        didSet {
            guard config != oldValue else { return }
            if let config, let data = try? JSONEncoder().encode(config) {
                UserDefaults.standard.set(data, forKey: Self.shortcutKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.shortcutKey)
            }
            orbPanel?.updateAppearance(configured: config != nil, active: isHolding)
        }
    }

    @Published var placement: VoiceOrbPlacement {
        didSet {
            guard placement != oldValue else { return }
            UserDefaults.standard.set(placement.rawValue, forKey: Self.placementKey)
            resetOffset()
        }
    }

    var onRequestSettings: (() -> Void)?

    private var enabled = false
    private var pollTimer: Timer?
    private var monitors: [Any] = []
    private var workspaceObserver: NSObjectProtocol?
    private var orbPanel: VoiceOrbPanel?
    private var lastAnchorRect: NSRect = .zero
    private var suppressedUntil: TimeInterval = 0
    private var holdReleaseSequence: [RelayShortcut.Output] = []

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.shortcutKey),
           let decoded = try? JSONDecoder().decode(VoiceOrbShortcutConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = nil
        }
        self.placement = UserDefaults.standard.string(forKey: Self.placementKey)
            .flatMap(VoiceOrbPlacement.init(rawValue:)) ?? .left
    }

    var statusText: String {
        guard enabled else { return "已关闭" }
        guard AXIsProcessTrusted() else { return "等待辅助功能授权" }
        guard let config else { return "待绑定快捷键" }
        return config.displayText
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on { start() } else { stop() }
    }

    func refresh() {
        guard enabled else { return }
        isRunning = AXIsProcessTrusted()
        pollFocusedElement(animated: true)
    }

    private func start() {
        stopMonitors()
        isRunning = AXIsProcessTrusted()

        let panel = ensurePanel()
        panel.updateAppearance(configured: config != nil, active: false)

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollFocusedElement(animated: true)
            }
        }

        let mask: NSEvent.EventTypeMask = [.leftMouseUp, .keyDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                self?.pollFocusedElement(animated: true)
            }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                self?.pollFocusedElement(animated: true)
            }
            return event
        }) {
            monitors.append(local)
        }

        let timer = Timer(timeInterval: 0.18, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollFocusedElement(animated: true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        pollFocusedElement(animated: false)
    }

    func stop() {
        enabled = false
        isRunning = false
        endHoldIfNeeded()
        stopMonitors()
        hideOrb(animated: false)
    }

    private func stopMonitors() {
        pollTimer?.invalidate()
        pollTimer = nil
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceObserver = nil
        }
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
    }

    private func ensurePanel() -> VoiceOrbPanel {
        if let orbPanel { return orbPanel }
        let panel = VoiceOrbPanel(size: Self.orbSize)
        panel.onMouseDown = { [weak self] in self?.handleOrbMouseDown() }
        panel.onMouseUp = { [weak self] in self?.handleOrbMouseUp() }
        panel.onOpenSettings = { [weak self] in self?.onRequestSettings?() }
        panel.onDismissTemporarily = { [weak self] in
            self?.suppressedUntil = ProcessInfo.processInfo.systemUptime + 12
            self?.hideOrb(animated: true)
        }
        panel.onChangePlacement = { [weak self] next in
            if self?.placement == next { self?.resetOffset() }
            else { self?.placement = next }
        }
        panel.onDragEnd = { [weak self] rect in
            guard let self else { return }
            self.offset = NSPoint(x: rect.minX - self.baseFrame.minX, y: rect.minY - self.baseFrame.minY)
            self.lastAnchorRect = rect
            UserDefaults.standard.set(NSStringFromPoint(self.offset), forKey: Self.offsetKey)
        }
        orbPanel = panel
        return panel
    }

    func suppressBriefly() {
        suppressedUntil = ProcessInfo.processInfo.systemUptime + 8
        hideOrb(animated: true)
    }

    private func handleOrbMouseDown() {
        guard let config else {
            onRequestSettings?()
            return
        }
        if config.triggerStyle == .hold {
            isHolding = true
            orbPanel?.updateAppearance(configured: true, active: true)
            let seq = config.shortcut.outputSequence()
            holdReleaseSequence = seq.release
            post(seq.press)
        } else {
            orbPanel?.pulseTrigger()
            triggerShortcut(config)
        }
    }

    private func handleOrbMouseUp() {
        endHoldIfNeeded()
    }

    private func endHoldIfNeeded() {
        guard isHolding else { return }
        isHolding = false
        orbPanel?.updateAppearance(configured: config != nil, active: false)
        let release = holdReleaseSequence
        holdReleaseSequence = []
        if !release.isEmpty {
            post(release)
        }
    }

    func testTriggerNow() {
        guard let config else {
            onRequestSettings?()
            return
        }
        orbPanel?.pulseTrigger()
        triggerShortcut(config)
    }

    private func triggerShortcut(_ config: VoiceOrbShortcutConfig) {
        let seq = config.shortcut.outputSequence()
        switch config.triggerStyle {
        case .tap:
            post(seq.press)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) { [weak self] in
                self?.post(seq.release)
            }
        case .doubleTap:
            post(seq.press)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                self?.post(seq.release)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.post(seq.press)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.post(seq.release)
            }
        case .hold:
            post(seq.press)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.post(seq.release)
            }
        }
    }

    private func post(_ events: [RelayShortcut.Output]) {
        let source = CGEventSource(stateID: .hidSystemState)
        for item in events {
            item.makeEvent(source: source, marker: Self.syntheticMarker)?.post(tap: .cghidEventTap)
        }
    }

    private func pollFocusedElement(animated: Bool) {
        guard enabled, !isRecordingShortcut else {
            hideOrb(animated: animated)
            return
        }
        guard ProcessInfo.processInfo.systemUptime >= suppressedUntil else {
            hideOrb(animated: animated)
            return
        }
        let trusted = AXIsProcessTrusted()
        if isRunning != trusted { isRunning = trusted }
        guard trusted else {
            hideOrb(animated: animated)
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        guard !probing, orbPanel?.trackingPress != true, now - lastProbeTime >= 0.075 else { return }
        lastProbeTime = now
        probing = true
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .utility) { Self.readFocus() }.value
            guard let self else { return }
            self.probing = false
            guard self.enabled, !self.isRecordingShortcut, self.orbPanel?.trackingPress != true,
                  ProcessInfo.processInfo.systemUptime >= self.suppressedUntil,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == front else { return }
            guard let result else { self.hideOrb(animated: animated); return }
            self.applyFocus(result, animated: animated)
        }
    }

    private struct Focus: Sendable {
        let box: CGRect
        let caret: CGRect?
        let pid: pid_t
    }

    nonisolated private static func readFocus() -> Focus? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.12)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedObj = focusedRef, CFGetTypeID(focusedObj) == AXUIElementGetTypeID() else { return nil }
        let element = focusedObj as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.12)
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, isEditableTextElement(element),
              let box = elementFrame(element), box.width >= 36, box.height >= 14 else { return nil }
        return Focus(box: box, caret: caretFrame(for: element, within: box), pid: pid)
    }

    private func applyFocus(_ focus: Focus, animated: Bool) {
        let pid = focus.pid, axRect = focus.box
        if pid > 0 {
            if pid == ProcessInfo.processInfo.processIdentifier, NSApp.keyWindow is NSPanel {
                hideOrb(animated: animated)
                return
            }
            if let app = NSRunningApplication(processIdentifier: pid) {
                let name = app.localizedName ?? ""
                if lastFocusedApp != name { lastFocusedApp = name }
            }
        }

        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? (NSScreen.main?.frame.maxY ?? 1000)
        let appKitRect = NSRect(
            x: axRect.origin.x,
            y: primaryMaxY - axRect.origin.y - axRect.size.height,
            width: axRect.size.width,
            height: axRect.size.height
        )
        let appKitCaretRect: NSRect? = focus.caret.map { c in
            NSRect(
                x: c.origin.x,
                y: primaryMaxY - c.origin.y - c.size.height,
                width: c.size.width,
                height: c.size.height
            )
        }
        let targetScreen = NSScreen.screens.first(where: { $0.frame.intersects(appKitCaretRect ?? appKitRect) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let targetScreen else { return }

        let orbFrame = Self.computeOrbFrame(
            for: appKitRect,
            caretRect: appKitCaretRect,
            in: targetScreen.visibleFrame,
            placement: placement,
            orbSize: Self.orbSize
        )
        baseFrame = orbFrame
        let positioned = Self.bounded(orbFrame.offsetBy(dx: offset.x, dy: offset.y), in: targetScreen.visibleFrame)
        showOrb(at: positioned, animated: animated)
    }

    nonisolated private static func isEditableTextElement(_ element: AXUIElement) -> Bool {
        var roleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef)
        let role = roleRef as? String ?? ""

        var subroleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef)
        let subrole = subroleRef as? String ?? ""

        // Never float a voice dictation orb over password fields.
        if subrole == (kAXSecureTextFieldSubrole as String) { return false }

        let standardTextRoles: Set<String> = [
            kAXTextFieldRole as String,
            kAXTextAreaRole as String,
            kAXComboBoxRole as String,
            "AXSearchField"
        ]
        if standardTextRoles.contains(role) || subrole == (kAXSearchFieldSubrole as String) {
            // Confirm not disabled/read-only when possible.
            var enabledRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabledRef) == .success,
               let isEnabled = enabledRef as? Bool, !isEnabled {
                return false
            }
            return true
        }

        // Chromium / Electron / WebKit contentEditable areas often report AXGroup or AXWebArea
        // with a settable AXSelectedTextRange or AXEditable == true.
        if role == (kAXGroupRole as String) || role == "AXWebArea" || role == (kAXStaticTextRole as String) {
            var editableRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, "AXEditable" as CFString, &editableRef) == .success,
               let editable = editableRef as? Bool, editable {
                return true
            }
            var settable = DarwinBoolean(false)
            if AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
               settable.boolValue {
                return true
            }
        }
        return false
    }

    nonisolated private static func elementFrame(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, let sizeVal = sizeRef else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz),
              pt.x.isFinite, pt.y.isFinite, sz.width.isFinite, sz.height.isFinite else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }

    nonisolated private static func caretFrame(for element: AXUIElement, within boxRect: CGRect) -> CGRect? {
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeVal = rangeRef else {
            return nil
        }
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(rangeVal as! AXValue, .cfRange, &range) else { return nil }

        // Probe the caret position (zero-length range at the end of selection / insertion point).
        var caretRange = CFRange(location: range.location + range.length, length: 0)
        var boundsRef: CFTypeRef?
        if let caretRangeVal = AXValueCreate(.cfRange, &caretRange),
           AXUIElementCopyParameterizedAttributeValue(
               element,
               kAXBoundsForRangeParameterizedAttribute as CFString,
               caretRangeVal,
               &boundsRef
           ) == .success,
           let boundsVal = boundsRef {
            var rect = CGRect.zero
            if AXValueGetValue(boundsVal as! AXValue, .cgRect, &rect),
               rect.origin.x.isFinite, rect.origin.y.isFinite, rect.height >= 8, rect.height < 200,
               boxRect.insetBy(dx: -24, dy: -24).contains(rect.origin) {
                return rect
            }
        }

        // Some Web/Electron inputs only return bounds for a 1-character range right before the caret.
        if caretRange.location > 0 {
            var prevRange = CFRange(location: caretRange.location - 1, length: 1)
            boundsRef = nil
            if let prevVal = AXValueCreate(.cfRange, &prevRange),
               AXUIElementCopyParameterizedAttributeValue(
                   element,
                   kAXBoundsForRangeParameterizedAttribute as CFString,
                   prevVal,
                   &boundsRef
               ) == .success,
               let boundsVal = boundsRef {
                var rect = CGRect.zero
                if AXValueGetValue(boundsVal as! AXValue, .cgRect, &rect),
                   rect.origin.x.isFinite, rect.origin.y.isFinite, rect.height >= 8, rect.height < 200,
                   boxRect.insetBy(dx: -24, dy: -24).contains(rect.origin) {
                    return CGRect(x: rect.maxX, y: rect.origin.y, width: 1, height: rect.height)
                }
            }
        }
        return nil
    }

    static func computeOrbFrame(
        for textRect: NSRect,
        caretRect: NSRect? = nil,
        in visibleFrame: NSRect,
        placement: VoiceOrbPlacement,
        orbSize: CGFloat = VoiceOrbManager.orbSize
    ) -> NSRect {
        let gap: CGFloat = 10
        var x: CGFloat
        var y: CGFloat

        switch placement {
        case .left:
            // Float outside to the left of the text box so it never covers attachments, images, or typed text.
            x = textRect.minX - orbSize - gap
            if let caretRect {
                let clampedMidY = min(max(caretRect.midY, textRect.minY + orbSize / 2), textRect.maxY - orbSize / 2)
                y = clampedMidY - orbSize / 2
            } else {
                y = textRect.midY - orbSize / 2
            }
            // If flush against the left screen edge, flip cleanly to the right side of the box.
            if x < visibleFrame.minX + 6 {
                x = textRect.maxX + gap
            }
        case .caretAbove:
            if let caretRect {
                // Float cleanly right above the blinking insertion caret (like macOS input indicator).
                x = caretRect.midX - orbSize / 2
                y = caretRect.maxY + 10
                if y + orbSize > visibleFrame.maxY - 6 {
                    y = caretRect.minY - 10 - orbSize
                }
            } else if textRect.height <= 46 {
                // Fallback for single-line fields that don't expose caret bounds: right side.
                x = textRect.maxX + gap
                y = textRect.midY - orbSize / 2
                if x + orbSize > visibleFrame.maxX - 6 {
                    x = textRect.maxX - orbSize
                    y = textRect.maxY + gap
                }
            } else {
                // Fallback for multiline fields without caret bounds: top-left above start of text.
                x = textRect.minX + 6
                y = textRect.maxY + gap
                if y + orbSize > visibleFrame.maxY - 6 {
                    y = textRect.minY - gap - orbSize
                }
            }
        case .beside:
            x = textRect.maxX + gap
            y = textRect.midY - orbSize / 2
            if x + orbSize > visibleFrame.maxX - 6 {
                x = textRect.maxX - orbSize
                y = textRect.maxY + gap
            }
        case .above:
            x = textRect.maxX - orbSize
            y = textRect.maxY + gap
            if y + orbSize > visibleFrame.maxY - 6 {
                if textRect.maxX + gap + orbSize <= visibleFrame.maxX - 6 {
                    x = textRect.maxX + gap
                    y = min(visibleFrame.maxY - orbSize - 6, textRect.maxY - orbSize)
                } else {
                    y = textRect.minY - gap - orbSize
                }
            }
        }

        x = min(max(x, visibleFrame.minX + 6), visibleFrame.maxX - orbSize - 6)
        y = min(max(y, visibleFrame.minY + 6), visibleFrame.maxY - orbSize - 6)
        return NSRect(x: x.rounded(), y: y.rounded(), width: orbSize, height: orbSize)
    }

    private func showOrb(at frame: NSRect, animated: Bool) {
        let panel = ensurePanel()
        panel.updateAppearance(configured: config != nil, active: isHolding)
        panel.holdMode = config?.triggerStyle == .hold
        panel.currentPlacement = placement
        panel.toolTipText = config.map { "语音转文字（\($0.displayText)）" } ?? "点击设置语音转文字快捷键"

        if !panel.isVisible || !isOrbVisible {
            lastAnchorRect = frame
            panel.present(at: frame, animated: animated)
            isOrbVisible = true
        } else if abs(lastAnchorRect.minX - frame.minX) > 2 || abs(lastAnchorRect.minY - frame.minY) > 2 {
            lastAnchorRect = frame
            panel.move(to: frame, animated: animated)
        }
    }

    private func hideOrb(animated: Bool) {
        guard isOrbVisible || orbPanel?.isVisible == true else { return }
        isOrbVisible = false
        orbPanel?.dismiss(animated: animated)
    }

    static func selfTest() -> Bool {
        let sample = VoiceOrbShortcutConfig(
            shortcut: RelayShortcut(key: CGKeyCode(49), modifiers: [.leftOption], genericOnly: true, keyLabel: "空格"),
            triggerStyle: .tap
        )
        guard let encoded = try? JSONEncoder().encode(sample),
              let decoded = try? JSONDecoder().decode(VoiceOrbShortcutConfig.self, from: encoded),
              decoded == sample,
              !decoded.shortcut.outputSequence().press.isEmpty else {
            return false
        }
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let singleLine = NSRect(x: 200, y: 400, width: 320, height: 32)
        let caret = NSRect(x: 260, y: 406, width: 1, height: 18)
        let multiLine = NSRect(x: 200, y: 300, width: 420, height: 140)
        let leftOrb = computeOrbFrame(for: multiLine, in: visible, placement: .left)
        let caretOrb = computeOrbFrame(for: singleLine, caretRect: caret, in: visible, placement: .caretAbove)
        let beside = computeOrbFrame(for: singleLine, in: visible, placement: .beside)
        let above = computeOrbFrame(for: multiLine, in: visible, placement: .above)
        let moved = bounded(leftOrb.offsetBy(dx: 80, dy: -45), in: visible)
        guard moved == leftOrb.offsetBy(dx: 80, dy: -45),
              visible.contains(bounded(leftOrb.offsetBy(dx: -9000, dy: 9000), in: visible)) else { return false }
        let paddedSize = orbSize + panelPadding * 2
        let maxAnimatedSize = orbSize * 1.15
        return paddedSize >= maxAnimatedSize + 4 &&
            leftOrb.maxX < multiLine.minX &&
            caretOrb.minY > caret.maxY && abs(caretOrb.midX - caret.midX) <= 1 &&
            beside.minX > singleLine.maxX && above.minY > multiLine.maxY &&
            visible.contains(leftOrb) && visible.contains(caretOrb) && visible.contains(beside) && visible.contains(above)
    }
}

@MainActor
private final class VoiceOrbPanel: NSPanel {
    private let orbView: VoiceOrbView
    var trackingPress: Bool { orbView.trackingPress }
    var holdMode = false { didSet { orbView.holdMode = holdMode } }
    var onDragEnd: ((NSRect) -> Void)? { didSet { orbView.onDragEnd = onDragEnd } }
    private var visibilityID = 0
    private let pad: CGFloat = VoiceOrbManager.panelPadding
    var onMouseDown: (() -> Void)? {
        didSet { orbView.onMouseDown = onMouseDown }
    }
    var onMouseUp: (() -> Void)? {
        didSet { orbView.onMouseUp = onMouseUp }
    }
    var onOpenSettings: (() -> Void)? {
        didSet { orbView.onOpenSettings = onOpenSettings }
    }
    var onDismissTemporarily: (() -> Void)? {
        didSet { orbView.onDismissTemporarily = onDismissTemporarily }
    }
    var onChangePlacement: ((VoiceOrbPlacement) -> Void)? {
        didSet { orbView.onChangePlacement = onChangePlacement }
    }
    var currentPlacement: VoiceOrbPlacement = .left {
        didSet { orbView.currentPlacement = currentPlacement }
    }
    var toolTipText: String = "" {
        didSet { orbView.toolTip = toolTipText }
    }

    init(size: CGFloat) {
        let total = size + VoiceOrbManager.panelPadding * 2
        orbView = VoiceOrbView(frame: NSRect(x: 0, y: 0, width: total, height: total), orbSize: size, padding: VoiceOrbManager.panelPadding)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: total, height: total),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = orbView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func updateAppearance(configured: Bool, active: Bool) {
        orbView.updateAppearance(configured: configured, active: active)
    }

    func pulseTrigger() {
        orbView.pulseTrigger()
    }

    private func paddedFrame(for logicalFrame: NSRect) -> NSRect {
        logicalFrame.insetBy(dx: -pad, dy: -pad)
    }

    func present(at frame: NSRect, animated: Bool) {
        visibilityID &+= 1
        setFrame(paddedFrame(for: frame), display: true)
        if animated && !GlassAppearance.shared.reduceMotion {
            alphaValue = 0
            orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = 1
            }
        } else {
            alphaValue = 1
            orderFrontRegardless()
        }
    }

    func move(to frame: NSRect, animated: Bool) {
        let target = paddedFrame(for: frame)
        if animated && !GlassAppearance.shared.reduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().setFrame(target, display: true)
            }
        } else {
            setFrame(target, display: true)
        }
    }

    func dismiss(animated: Bool) {
        orbView.cancelPress()
        visibilityID &+= 1
        let request = visibilityID
        guard isVisible else { return }
        if animated && !GlassAppearance.shared.reduceMotion {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
                animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    if self?.visibilityID == request { self?.orderOut(nil) }
                }
            })
        } else {
            orderOut(nil)
        }
    }
}

@MainActor
private final class VoiceOrbUIState: ObservableObject {
    @Published var isConfigured = false
    @Published var isActive = false
    @Published var hovering = false
    @Published var pulseToken = 0
}

private struct VoiceOrbGlassContentView: View {
    @ObservedObject var state: VoiceOrbUIState
    @ObservedObject private var appearance = GlassAppearance.shared
    let orbSize: CGFloat
    let totalSize: CGFloat
    @State private var pulsing = false

    var body: some View {
        let active = state.isActive || pulsing
        let scale: CGFloat = appearance.reduceMotion ? 1 : (active ? 0.96 : (state.hovering ? 1.08 : 1))
        // One native material. Let the system resolve contrast and the reduced-transparency fallback.
        Image(systemName: active ? "waveform" : (state.isConfigured ? "mic.fill" : "mic"))
            .font(.system(size: 15, weight: .medium))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(.primary)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: orbSize, height: orbSize)
            .glassEffect(.regular.interactive(), in: Circle())
            .scaleEffect(scale)
            .animation(appearance.reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.12), value: scale)
            .frame(width: totalSize, height: totalSize)
        .onChange(of: state.pulseToken) { _, _ in
            guard !appearance.reduceMotion else { return }
            pulsing = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                pulsing = false
            }
        }
    }
}

@MainActor
private final class OrbContact: NSGestureRecognizer {
    override func touchesBegan(with event: NSEvent) {
        guard state == .possible else { state = .cancelled; return }
        state = .began
    }
    override func touchesMoved(with event: NSEvent) { state = .changed }
    override func touchesEnded(with event: NSEvent) { state = .ended }
    override func touchesCancelled(with event: NSEvent) { state = .cancelled }
}

@MainActor
private final class VoiceOrbView: NSView {
    var onMouseDown: (() -> Void)?
    var onMouseUp: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onDismissTemporarily: (() -> Void)?
    var onChangePlacement: ((VoiceOrbPlacement) -> Void)?
    var currentPlacement: VoiceOrbPlacement = .left

    private let orbSize: CGFloat
    private let padding: CGFloat
    private let uiState = VoiceOrbUIState()
    private let hostView: NSHostingView<VoiceOrbGlassContentView>
    private var tracking: NSTrackingArea?

    private var orbRect: NSRect {
        NSRect(x: padding, y: padding, width: orbSize, height: orbSize)
    }

    init(frame: NSRect, orbSize: CGFloat, padding: CGFloat) {
        self.orbSize = orbSize
        self.padding = padding
        let total = orbSize + padding * 2
        let root = VoiceOrbGlassContentView(state: uiState, orbSize: orbSize, totalSize: total)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: total, height: total)
        host.autoresizingMask = [.width, .height]
        self.hostView = host
        super.init(frame: frame)
        addSubview(host)
        ShelfTouch.install(OrbContact(target: self, action: #selector(contact(_:))), on: self)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let dx = local.x - orbRect.midX
        let dy = local.y - orbRect.midY
        let r = orbSize / 2 + 2
        return (dx * dx + dy * dy) <= r * r ? self : nil
    }

    override func layout() {
        super.layout()
        hostView.frame = bounds
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: orbRect,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        uiState.hovering = true
    }

    override func mouseExited(with event: NSEvent) {
        uiState.hovering = false
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var holdMode = false
    var onDragEnd: ((NSRect) -> Void)?
    private var press: (point: NSPoint, frame: NSRect, area: NSRect)?
    private var pendingHold: DispatchWorkItem?
    private var dragging = false
    private var speaking = false
    var trackingPress: Bool { press != nil }

    @objc private func contact(_ gesture: OrbContact) {
        switch gesture.state {
        case .began: beginPress(at: gesture.location(in: nil))
        case .changed: movePress(to: gesture.location(in: nil))
        case .ended: finishPress()
        case .cancelled, .failed: cancelPress()
        default: break
        }
    }

    override func mouseDown(with event: NSEvent) { beginPress(at: event.locationInWindow) }

    private func beginPress(at location: NSPoint) {
        guard let window, let screen = window.screen else { return }
        cancelPress()
        press = (window.convertPoint(toScreen: location), window.frame.insetBy(dx: padding, dy: padding), screen.visibleFrame)
        if holdMode {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.trackingPress, !self.dragging else { return }
                self.speaking = true
                self.onMouseDown?()
            }
            pendingHold = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24, execute: work)
        }
    }

    override func mouseDragged(with event: NSEvent) { movePress(to: event.locationInWindow) }

    private func movePress(to location: NSPoint) {
        guard let press, !speaking, let window else { return }
        let point = window.convertPoint(toScreen: location)
        let dx = point.x - press.point.x, dy = point.y - press.point.y
        guard dragging || hypot(dx, dy) >= 4 else { return }
        pendingHold?.cancel()
        dragging = true
        let rect = VoiceOrbManager.bounded(press.frame.offsetBy(dx: dx, dy: dy), in: press.area)
        window.setFrameOrigin(NSPoint(x: rect.minX - padding, y: rect.minY - padding))
    }

    override func mouseUp(with event: NSEvent) { finishPress() }

    private func finishPress() {
        guard trackingPress else { return }
        defer { cancelPress() }
        if dragging, let window {
            onDragEnd?(window.frame.insetBy(dx: padding, dy: padding))
        } else if !holdMode && !speaking {
            onMouseDown?()
            onMouseUp?()
        }
    }

    func cancelPress() {
        pendingHold?.cancel()
        pendingHold = nil
        press = nil
        dragging = false
        if speaking { speaking = false; onMouseUp?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        let configItem = menu.addItem(withTitle: uiState.isConfigured ? "修改语音快捷键…" : "绑定语音快捷键…", action: #selector(openSettingsAction), keyEquivalent: "")
        configItem.target = self
        menu.addItem(.separator())
        for mode in VoiceOrbPlacement.allCases {
            let item = menu.addItem(withTitle: mode.title, action: #selector(selectPlacement(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = mode == currentPlacement ? .on : .off
        }
        menu.addItem(.separator())
        let hideItem = menu.addItem(withTitle: "暂时隐藏 12 秒", action: #selector(dismissAction), keyEquivalent: "")
        hideItem.target = self
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func openSettingsAction() { onOpenSettings?() }
    @objc private func dismissAction() { onDismissTemporarily?() }
    @objc private func selectPlacement(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = VoiceOrbPlacement(rawValue: raw) {
            onChangePlacement?(mode)
        }
    }

    func updateAppearance(configured: Bool, active: Bool) {
        if uiState.isConfigured != configured { uiState.isConfigured = configured }
        if uiState.isActive != active { uiState.isActive = active }
    }

    func pulseTrigger() {
        uiState.pulseToken &+= 1
    }
}

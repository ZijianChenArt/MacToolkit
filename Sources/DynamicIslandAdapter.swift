import AppKit
import ApplicationServices
import Combine
import CoreAudio
import IOKit
import SwiftUI

enum TopCutoutMode: String, CaseIterable, Identifiable {
    case auto
    case notch
    case dynamicIsland

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "自动检测"
        case .notch: return "传统刘海"
        case .dynamicIsland: return "灵动岛副岛"
        }
    }
}

enum DynamicIslandConflictPolicy: String, CaseIterable, Identifiable {
    case shiftRight = "compactCircle" // Keep the existing preference value.
    case hide

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shiftRight: return "保持原样向右移"
        case .hide: return "自动隐藏退让"
        }
    }
}

enum SimulatedSystemIslandState: String, CaseIterable, Identifiable {
    case live
    case idle
    case compactActivity
    case expanded

    var id: String { rawValue }

    var title: String {
        switch self {
        case .live: return "实时检测"
        case .idle: return "模拟：空闲"
        case .compactActivity: return "模拟：系统活动"
        case .expanded: return "模拟：系统展开"
        }
    }
}

enum SystemIslandState: Equatable {
    case idle
    case compactActivity(rightEdge: CGFloat)
    case expanded

    func reservingVolumeHUD(center: CGFloat, width: CGFloat) -> Self {
        // The compact speaker HUD is about 145 pt wide on a 70 pt cutout.
        let edge = center + max(80, width / 2 + 45)
        switch self {
        case .expanded: return self
        case .compactActivity(let right): return .compactActivity(rightEdge: max(right, edge))
        case .idle: return .compactActivity(rightEdge: edge)
        }
    }
}

// The built-in volume HUD can be drawn inside the menu bar itself. In that
// case the window list contains no separate rectangle for the compact island.
@MainActor
final class IslandOutputMonitor {
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var device = AudioDeviceID(kAudioObjectUnknown)
    private var observed: [AudioObjectPropertyAddress] = []
    private var output = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private var onChange: (() -> Void)?
    private lazy var deviceChanged: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        Task { @MainActor in self?.bindOutput() }
    }
    private lazy var levelChanged: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        Task { @MainActor in self?.onChange?() }
    }

    func start(_ handler: @escaping () -> Void) {
        stop()
        onChange = handler
        AudioObjectAddPropertyListenerBlock(system, &output, .main, deviceChanged)
        bindOutput()
    }

    private func bindOutput() {
        guard onChange != nil else { return }
        unbind()
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &output, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return }
        for selector in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
            for channel: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
                var address = AudioObjectPropertyAddress(mSelector: selector,
                    mScope: kAudioDevicePropertyScopeOutput, mElement: channel)
                if AudioObjectHasProperty(device, &address),
                   AudioObjectAddPropertyListenerBlock(device, &address, .main, levelChanged) == noErr {
                    observed.append(address)
                }
            }
        }
    }

    private func unbind() {
        for var address in observed {
            AudioObjectRemovePropertyListenerBlock(device, &address, .main, levelChanged)
        }
        observed.removeAll()
    }

    func stop() {
        guard onChange != nil else { return }
        onChange = nil
        AudioObjectRemovePropertyListenerBlock(system, &output, .main, deviceChanged)
        unbind()
    }
}

@MainActor
final class DynamicIslandCoordinator: ObservableObject {
    static let shared = DynamicIslandCoordinator()

    private static let cutoutModeKey = "shelf.topCutoutMode"
    private static let conflictPolicyKey = "shelf.dynamicIslandConflictPolicy"

    @Published var cutoutMode: TopCutoutMode {
        didSet {
            guard cutoutMode != oldValue else { return }
            UserDefaults.standard.set(cutoutMode.rawValue, forKey: Self.cutoutModeKey)
            onConfigurationChanged?()
        }
    }

    @Published var conflictPolicy: DynamicIslandConflictPolicy {
        didSet {
            guard conflictPolicy != oldValue else { return }
            UserDefaults.standard.set(conflictPolicy.rawValue, forKey: Self.conflictPolicyKey)
            onStateChanged?()
        }
    }

    @Published var simulatedState: SimulatedSystemIslandState = .live {
        didSet {
            guard simulatedState != oldValue else { return }
            updateMockOverlay()
            onStateChanged?()
        }
    }

    @Published var injectDemoQuota: Bool = false {
        didSet {
            guard injectDemoQuota != oldValue else { return }
            onStateChanged?()
        }
    }

    @Published var pillHeight: CGFloat = 38 {
        didSet {
            guard pillHeight != oldValue else { return }
            onConfigurationChanged?()
        }
    }

    @Published var pillTopGap: CGFloat = 9 {
        didSet {
            guard pillTopGap != oldValue else { return }
            onConfigurationChanged?()
        }
    }

    @Published var pillHorizontalGap: CGFloat = 8 {
        didSet {
            guard pillHorizontalGap != oldValue else { return }
            onStateChanged?()
        }
    }

    @Published private(set) var lastDetectedState: SystemIslandState = .idle
    @Published private(set) var lastDetectedSummary: String = "空闲（未检测到顶部系统活动）"
    @Published private(set) var axTrusted: Bool = AXIsProcessTrusted()
    @Published private(set) var lastProbeLog: String = ""

    var onConfigurationChanged: (() -> Void)?
    var onStateChanged: (() -> Void)?

    private var mockOverlayWindow: MockSystemIslandWindow?
    private var hudWindow: NSWindow?

    private init() {
        let savedMode = UserDefaults.standard.string(forKey: Self.cutoutModeKey)
            .flatMap(TopCutoutMode.init(rawValue:)) ?? .auto
        let savedPolicy = UserDefaults.standard.string(forKey: Self.conflictPolicyKey)
            .flatMap(DynamicIslandConflictPolicy.init(rawValue:)) ?? .shiftRight
        self.cutoutMode = savedMode
        self.conflictPolicy = savedPolicy
    }

    // Detects OLED MacBook Pro hardware with a native Dynamic Island cutout.
    static let isHardwareDynamicIslandMac: Bool = {
        func property(_ path: String, _ key: String) -> String? {
            let entry = IORegistryEntryFromPath(kIOMainPortDefault, path)
            guard entry != 0 else { return nil }
            defer { IOObjectRelease(entry) }
            let value = IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
            if let data = value as? Data {
                return String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
            }
            return value as? String
        }
        let product = property("IODeviceTree:/product", "product-name") ?? ""
        let model = property("IODeviceTree:/", "model") ?? ""
        // Future/current OLED MacBook Pro identifiers can be added here as Apple ships them.
        if product.localizedCaseInsensitiveContains("OLED") { return true }
        let oledModels: Set<String> = ["Mac17,5", "Mac17,6", "Mac17,7", "Mac17,8", "Mac17,12", "Mac17,13", "Mac17,14", "Mac18,1", "Mac18,2"]
        return oledModels.contains(model)
    }()

    func resolvedIsDynamicIsland(for screen: NSScreen, hasHardwareCutout: Bool, cutoutWidth: CGFloat = 0) -> Bool {
        switch cutoutMode {
        case .notch:
            return false
        case .dynamicIsland:
            if hasHardwareCutout { return true }
            return screen === NSScreen.screens.first
        case .auto:
            guard hasHardwareCutout else { return false }
            // OLED Dynamic Island cutouts are compact pills (~70pt wide, ~47.5pt top inset),
            // whereas traditional MacBook notches are ~160-200pt wide.
            return Self.isHardwareDynamicIslandMac || (cutoutWidth > 0 && cutoutWidth <= 120)
        }
    }

    func detectSystemState(
        for screen: NSScreen,
        idleCenterX: CGFloat,
        idleWidth: CGFloat,
        cutoutHeight: CGFloat
    ) -> SystemIslandState {
        let state: SystemIslandState
        switch simulatedState {
        case .idle:
            state = .idle
            lastDetectedSummary = "模拟空闲（主灵动岛归系统，右侧显示副岛胶囊）"
        case .compactActivity:
            let rightEdge = (idleCenterX + idleWidth / 2 + 86).rounded()
            state = .compactActivity(rightEdge: rightEdge)
            lastDetectedSummary = "模拟系统紧凑活动（听歌/计时，右边界 \(Int(rightEdge))）"
        case .expanded:
            state = .expanded
            lastDetectedSummary = "模拟系统展开大卡片（副岛自动隐退让位）"
        case .live:
            return lastDetectedState
        }
        if lastDetectedState != state {
            lastDetectedState = state
        }
        updateMockOverlay(screen: screen, idleCenterX: idleCenterX, idleWidth: idleWidth, cutoutHeight: cutoutHeight)
        return state
    }

    func recordLive(_ state: SystemIslandState) {
        if mockOverlayWindow?.isVisible == true { mockOverlayWindow?.orderOut(nil) }
        if lastDetectedState != state { lastDetectedState = state }
        let summary: String
        switch state {
        case .idle: summary = "实时检测：空闲"
        case .expanded: summary = "实时检测：系统展开，副岛隐藏"
        case .compactActivity(let edge): summary = "实时检测：系统活动，右边界 \(Int(edge))"
        }
        if lastDetectedSummary != summary { lastDetectedSummary = summary }
    }

    nonisolated static func liveState(screenTop: CGFloat, screenWidth: CGFloat, center: CGFloat,
                                      width: CGFloat, height: CGFloat) -> SystemIslandState {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var right = center + width / 2
        let idleRight = right
        var menuPID: pid_t?
        var companions: [CGRect] = []
        for row in rows {
            guard let layer = row[kCGWindowLayer as String] as? Int, layer >= 20,
                  let owner = row[kCGWindowOwnerName as String] as? String,
                  let info = row[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: info),
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            // MenuBarAgent can host the island inside a screen-sized window.
            // Keep its PID even though the window itself is too wide to classify.
            if owner == "MenuBarAgent" {
                if rect.contains(CGPoint(x: center, y: screenTop + height / 2)) {
                    menuPID = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
                } else if layer != Int(CGWindowLevelForKey(.cursorWindow)), rect.minX >= idleRight {
                    companions.append(rect)
                }
            }
            guard let state = classifyWindow(owner: owner, layer: layer, bounds: rect, screenTop: screenTop,
                      screenWidth: screenWidth, idleCenterX: center, idleWidth: width, cutoutHeight: height)
            else { continue }
            switch state {
            case .expanded: return .expanded
            case .compactActivity(let edge): right = max(right, edge)
            case .idle: break
            }
        }
        if let menuPID, let item = menuBarIsland(pid: menuPID, screenTop: screenTop,
                                                screenWidth: screenWidth, center: center, width: width, height: height,
                                                companions: &companions) {
            switch item {
            case .expanded: return .expanded
            case .compactActivity(let edge): right = max(right, edge)
            case .idle: break
            }
        }
        return compactState(idleRight: idleRight, primaryRight: right, screenTop: screenTop,
                            height: height, companions: companions, microphone: isMicrophoneActive())
    }

    // With a live microphone, macOS can detach the other activity into a
    // round item to the right. Use screen coordinates, never our badge frame.
    nonisolated static func compactState(idleRight: CGFloat, primaryRight: CGFloat, screenTop: CGFloat,
                                         height: CGFloat, companions: [CGRect], microphone: Bool) -> SystemIslandState {
        let micRight = idleRight + 44
        let primary = microphone ? max(primaryRight, micRight) : primaryRight
        var edge = primary
        for item in companions {
            let gap = item.minX - primary
            guard (-2...16).contains(gap), item.minY >= screenTop - 2,
                  item.minY <= screenTop + 16, item.maxY <= screenTop + height + 6,
                  item.height >= height * 0.6, item.height <= height + 4,
                  abs(item.width - item.height) <= 10 else { continue }
            edge = max(edge, item.maxX)
        }
        // Some versions expose only the microphone in accessibility. Reserve
        // one slot, anchored to the camera, without counting a reported slot twice.
        if microphone && edge == primary {
            edge = max(edge, micRight + 8 + ceil(height * 0.88))
        }
        return edge > idleRight ? .compactActivity(rightEdge: edge.rounded(.up)) : .idle
    }

    nonisolated static func classifyWindow(
        owner: String, layer: Int, bounds: CGRect, screenTop: CGFloat,
        screenWidth: CGFloat, idleCenterX: CGFloat, idleWidth: CGFloat, cutoutHeight: CGFloat
    ) -> SystemIslandState? {
        // WindowServer exposes the pointer as a window. Its right edge moves
        // with the user, so it must never feed back into the satellite position.
        guard layer != Int(CGWindowLevelForKey(.cursorWindow)),
              layer >= 20, bounds.width >= 16, bounds.width < screenWidth * 0.70,
              bounds.height >= 16, bounds.minY >= screenTop - 4,
              bounds.minY <= screenTop + 26 else { return nil }
        let normalized = owner.lowercased().replacingOccurrences(of: " ", with: "")
        let idleLeft = idleCenterX - idleWidth / 2
        let idleRight = idleCenterX + idleWidth / 2
        let isWindowServer = normalized == "windowserver"
        // WindowServer also owns many unrelated windows. Only recognize the
        // observed high-layer, small, near-island indicator.
        let hudOwner = isWindowServer || normalized.contains("osdui") || normalized == "osd"
        if hudOwner && layer >= 25, abs(bounds.midX - idleCenterX) < 8,
           bounds.width > idleWidth + 8, bounds.width < 340, bounds.height <= cutoutHeight + 8 {
            return .compactActivity(rightEdge: bounds.maxX.rounded(.up))
        }
        if isWindowServer {
            guard layer >= 1000, bounds.width <= 64, bounds.height <= 64,
                  bounds.minX >= idleLeft - 24, bounds.minX <= idleRight + 150,
                  bounds.maxX > idleRight + 2 else { return nil }
            return .compactActivity(rightEdge: bounds.maxX.rounded())
        }
        let owners: Set<String> = ["controlcenter", "systemuiserver", "notificationcenter",
                                  "menubaragent", "dock", "siri", "spotlight", "usernotificationcenter"]
        guard owners.contains(normalized) || normalized.contains("island") || normalized.contains("liveactivit") else { return nil }
        guard abs(bounds.midX - idleCenterX) <= 160,
              bounds.maxX > idleLeft, bounds.minX < idleRight else { return nil }
        if bounds.height > max(46, cutoutHeight + 14),
           bounds.minX < idleRight, bounds.maxX > idleLeft {
            return .expanded
        }
        guard bounds.maxX > idleRight + 2 else { return nil }
        return .compactActivity(rightEdge: bounds.maxX.rounded(.up))
    }

    // Called on the existing background probe. Inspect only the direct items
    // of the full-screen host, without reading labels or walking other menus.
    nonisolated private static func menuBarIsland(pid: pid_t, screenTop: CGFloat, screenWidth: CGFloat,
                                                  center: CGFloat, width: CGFloat, height: CGFloat,
                                                  companions: inout [CGRect]) -> SystemIslandState? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &children) == .success,
              let windows = children as? [AXUIElement] else { return nil }

        func read(_ element: AXUIElement, extra: String) -> (CGRect, Any)? {
            var result: CFArray?
            let keys = [kAXPositionAttribute, kAXSizeAttribute, extra] as CFArray
            guard AXUIElementCopyMultipleAttributeValues(element, keys, [], &result) == .success,
                  let values = result as? [AnyObject], values.count == 3,
                  CFGetTypeID(values[0]) == AXValueGetTypeID(),
                  CFGetTypeID(values[1]) == AXValueGetTypeID() else { return nil }
            var point = CGPoint.zero
            var size = CGSize.zero
            guard AXValueGetValue(values[0] as! AXValue, .cgPoint, &point),
                  AXValueGetValue(values[1] as! AXValue, .cgSize, &size) else { return nil }
            return (CGRect(origin: point, size: size), values[2])
        }

        let camera = CGPoint(x: center, y: screenTop + height / 2)
        var edge = center + width / 2
        for window in windows.prefix(12) {
            guard let (host, children) = read(window, extra: kAXChildrenAttribute),
                  host.contains(camera), host.width >= screenWidth * 0.7, host.height > height + 14,
                  let items = children as? [AXUIElement] else { continue }
            for item in items.prefix(12) {
                guard let (frame, role) = read(item, extra: kAXRoleAttribute),
                      role as? String == kAXMenuBarItemRole else { continue }
                if !frame.contains(camera) {
                    if frame.minX >= center + width / 2 { companions.append(frame) }
                    continue
                }
                guard let state = classifyWindow(owner: "MenuBarAgent", layer: 26, bounds: frame,
                                                 screenTop: screenTop, screenWidth: screenWidth,
                                                 idleCenterX: center, idleWidth: width, cutoutHeight: height)
                else { continue }
                switch state {
                case .expanded: return .expanded
                case .compactActivity(let right): edge = max(edge, right)
                case .idle: break
                }
            }
        }
        return edge > center + width / 2 ? .compactActivity(rightEdge: edge) : nil
    }

    func dumpMenuBarAgentDiagnostic() {
        var lines: [String] = []
        let trusted = AXIsProcessTrusted()
        axTrusted = trusted
        let micActive = Self.isMicrophoneActive()
        lines.append("AXTrusted=\(trusted), MicActive=\(micActive)")
        if let agent = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == "com.apple.MenuBarAgent" || $0.localizedName == "MenuBarAgent"
        }) {
            lines.append("MenuBarAgent PID=\(agent.processIdentifier)")
            if trusted {
                let root = AXUIElementCreateApplication(agent.processIdentifier)
                var count = 0
                func dumpNode(_ el: AXUIElement, depth: Int) {
                    guard depth <= 4, count < 50 else { return }
                    count += 1
                    var roleRef: CFTypeRef?; var titleRef: CFTypeRef?; var posRef: CFTypeRef?; var sizeRef: CFTypeRef?
                    AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleRef)
                    AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &titleRef)
                    AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef)
                    AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef)
                    var pt = CGPoint.zero; var sz = CGSize.zero
                    if let p = posRef { AXValueGetValue(p as! AXValue, .cgPoint, &pt) }
                    if let s = sizeRef { AXValueGetValue(s as! AXValue, .cgSize, &sz) }
                    let pad = String(repeating: "  ", count: depth)
                    lines.append("\(pad)\(roleRef as? String ?? "?") \"\(titleRef as? String ?? "")\" (\(Int(pt.x)),\(Int(pt.y)),\(Int(sz.width)),\(Int(sz.height)))")
                    var kidsRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &kidsRef) == .success,
                       let kids = kidsRef as? [AXUIElement] {
                        for k in kids.prefix(16) { dumpNode(k, depth: depth + 1) }
                    }
                }
                dumpNode(root, depth: 0)
            } else {
                lines.append("未获得辅助功能权限，无法读取 MenuBarAgent AX 树")
            }
        } else {
            lines.append("未找到 MenuBarAgent 进程")
        }
        let report = lines.joined(separator: "\n")
        lastProbeLog = report
        try? report.write(toFile: "/tmp/mactoolkit-island-probe.log", atomically: true, encoding: .utf8)
    }

    nonisolated static func isMicrophoneActive() -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return false }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &devices) == noErr else {
            return false
        }
        for device in devices {
            var inputStreamsAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &inputStreamsAddr, 0, nil, &streamSize) == noErr,
                  streamSize > 0 else { continue }

            var runningAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var isRunning: UInt32 = 0
            var runSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(device, &runningAddr, 0, nil, &runSize, &isRunning) == noErr,
               isRunning != 0 {
                return true
            }
        }
        return false
    }

    static func demoQuotaSnapshots() -> [AIQuotaSnapshot] {
        let now = Date()
        return [
            AIQuotaSnapshot(
                provider: .codex,
                state: .connected,
                planName: "Pro",
                primaryWindow: AIQuotaWindow(
                    label: "5 小时",
                    remainingFraction: 0.72,
                    resetDate: now.addingTimeInterval(3600 * 3),
                    period: .fiveHour
                ),
                secondaryWindow: AIQuotaWindow(
                    label: "本周",
                    remainingFraction: 0.58,
                    resetDate: now.addingTimeInterval(86400 * 4),
                    period: .weekly
                ),
                updatedAt: now,
                statusDetail: "模拟数据"
            ),
            AIQuotaSnapshot(
                provider: .claude,
                state: .connected,
                planName: "Max",
                primaryWindow: AIQuotaWindow(
                    label: "5 小时",
                    remainingFraction: 0.36,
                    resetDate: now.addingTimeInterval(3600 * 2),
                    period: .fiveHour
                ),
                secondaryWindow: AIQuotaWindow(
                    label: "本周",
                    remainingFraction: 0.82,
                    resetDate: now.addingTimeInterval(86400 * 5),
                    period: .weekly
                ),
                updatedAt: now,
                statusDetail: "模拟数据"
            )
        ]
    }

    private func updateMockOverlay(
        screen: NSScreen? = nil,
        idleCenterX: CGFloat? = nil,
        idleWidth: CGFloat? = nil,
        cutoutHeight: CGFloat? = nil
    ) {
        guard simulatedState == .compactActivity || simulatedState == .expanded else {
            mockOverlayWindow?.orderOut(nil)
            return
        }
        guard let targetScreen = screen ?? NSScreen.screens.first else { return }
        let left = targetScreen.auxiliaryTopLeftArea
        let right = targetScreen.auxiliaryTopRightArea
        let rawWidth = (right?.minX ?? 0) - (left?.maxX ?? 0)
        let hasCutout = left != nil && right != nil && rawWidth > 0 && rawWidth < 400 && targetScreen.safeAreaInsets.top > 0
        let cx = idleCenterX ?? (hasCutout ? ((left?.maxX ?? 0) + rawWidth / 2).rounded() : targetScreen.frame.midX.rounded())
        let baseW = idleWidth ?? (hasCutout ? rawWidth : 164)
        let barH = cutoutHeight ?? (hasCutout ? ceil(targetScreen.safeAreaInsets.top) : 34)
        let pillH = min(34, max(26, (barH - 13).rounded()))
        let topGap = max(4, ((barH - pillH) / 2).rounded())

        let frame: NSRect
        if simulatedState == .compactActivity {
            let totalW = baseW + 86 * 2
            frame = NSRect(
                x: (cx - totalW / 2).rounded(),
                y: targetScreen.frame.maxY - topGap - pillH,
                width: totalW,
                height: pillH
            )
        } else {
            let totalW = max(340, baseW + 170)
            let totalH: CGFloat = 112
            frame = NSRect(
                x: (cx - totalW / 2).rounded(),
                y: targetScreen.frame.maxY - topGap - totalH,
                width: totalW,
                height: totalH
            )
        }

        if mockOverlayWindow == nil {
            mockOverlayWindow = MockSystemIslandWindow()
        }
        mockOverlayWindow?.present(frame: frame, expanded: simulatedState == .expanded)
    }

    func showSimulationHUD(onTriggerOpen: @escaping () -> Void) {
        if let hudWindow {
            hudWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = DynamicIslandSimulationHUDView(coordinator: self, onTriggerOpen: onTriggerOpen)
        let host = NSHostingController(rootView: view)
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 380),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        window.title = "灵动岛副岛 · 实时模拟台"
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentViewController = host
        window.center()
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let origin = NSPoint(
                x: screen.visibleFrame.midX - 220,
                y: screen.visibleFrame.maxY - 500
            )
            window.setFrameOrigin(origin)
        }
        hudWindow = window
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func selfTest() -> Bool {
        let stateA = SystemIslandState.idle
        let stateB = SystemIslandState.compactActivity(rightEdge: 820)
        let stateC = SystemIslandState.expanded
        func classify(_ owner: String, _ layer: Int, _ rect: CGRect) -> SystemIslandState? {
            classifyWindow(owner: owner, layer: layer, bounds: rect, screenTop: 0,
                           screenWidth: 1800, idleCenterX: 900, idleWidth: 70, cutoutHeight: 48)
        }
        let hud = classify("OSDUIHelper", 1000, CGRect(x: 827, y: 8, width: 146, height: 39))
        guard hud == .compactActivity(rightEdge: 973),
              stateA.reservingVolumeHUD(center: 900, width: 70) == .compactActivity(rightEdge: 980),
              stateC.reservingVolumeHUD(center: 900, width: 70) == .expanded else { return false }
        let cursor = Int(CGWindowLevelForKey(.cursorWindow))
        for x: CGFloat in [938, 968, 995, 1022] {
            guard classify("Window Server", cursor, CGRect(x: x, y: 21, width: 28, height: 40)) == nil,
                  classify("Window Server", cursor, CGRect(x: x, y: 13, width: 29, height: 29)) == nil else { return false }
        }
        let indicator = classify("Window Server", 1000, CGRect(x: 930, y: 13, width: 29, height: 29))
        let shifted = classify("Window Server", 1000, CGRect(x: 990, y: 13, width: 29, height: 29))
        let expanded = classify("MenuBarAgent", 25, CGRect(x: 780, y: 4, width: 240, height: 110))
        let timer = classify("MenuBarAgent", 25, CGRect(x: 800, y: 8, width: 200, height: 38))
        let embedded = classify("MenuBarAgent", 26, CGRect(x: 832.14, y: 7.14, width: 136.31, height: 40.47))
        let host = classify("MenuBarAgent", 26, CGRect(x: 0, y: 0, width: 1800, height: 1182))
        let camera = classify("MenuBarAgent", 26, CGRect(x: 865, y: 7, width: 70, height: 40))
        let adjacent = classify("Control Center", 25, CGRect(x: 944, y: 8, width: 38, height: 38))
        let side = CGRect(x: 987, y: 7, width: 42, height: 40)
        func compact(_ right: CGFloat, _ items: [CGRect], mic: Bool) -> SystemIslandState {
            compactState(idleRight: 935, primaryRight: right, screenTop: 0, height: 48,
                         companions: items, microphone: mic)
        }
        guard compact(979, [side], mic: true) == .compactActivity(rightEdge: 1029),
              compact(969, [], mic: true) == .compactActivity(rightEdge: 1030),
              compact(1030, [], mic: true) == .compactActivity(rightEdge: 1030),
              compact(979, [side, side.offsetBy(dx: 50, dy: 0)], mic: false) == .compactActivity(rightEdge: 1029),
              compact(969, [side, CGRect(x: 977, y: 10, width: 22, height: 22)], mic: false) == embedded,
              compact(935, [], mic: false) == .idle else { return false }
        let unrelated = classify("Window Server", 1000, CGRect(x: 1640, y: 13, width: 29, height: 29))
        return stateA != stateB && stateB != stateC && demoQuotaSnapshots().count == 2
            && embedded == .compactActivity(rightEdge: 969) && host == nil && camera == nil
            && indicator == .compactActivity(rightEdge: 959)
            && shifted == .compactActivity(rightEdge: 1019)
            && expanded == .expanded && unrelated == nil
            && timer == .compactActivity(rightEdge: 1000) && adjacent == nil
    }
}

@MainActor
private final class MockSystemIslandWindow: NSPanel {
    private let hostView = NSHostingView(rootView: MockSystemIslandContent(expanded: false))

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        contentView = hostView
    }

    func present(frame: NSRect, expanded: Bool) {
        hostView.rootView = MockSystemIslandContent(expanded: expanded)
        if !isVisible {
            setFrame(frame, display: true)
            alphaValue = 0
            orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = 1
            }
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.26
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                animator().setFrame(frame, display: true)
            }
        }
    }
}

private struct MockSystemIslandContent: View {
    let expanded: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: expanded ? 28 : 16, style: .continuous)
                .fill(Color.black)
                .overlay(
                    RoundedRectangle(cornerRadius: expanded ? 28 : 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                )

            if expanded {
                VStack(spacing: 10) {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(LinearGradient(colors: [.pink, .purple, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 44, height: 44)
                            .overlay(Image(systemName: "music.note").foregroundStyle(.white).font(.system(size: 18, weight: .semibold)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("模拟系统灵动岛 · 正在播放")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                            Text("系统展开大卡片时，右侧副岛自动隐退让位")
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.68))
                        }
                        Spacer()
                        Image(systemName: "waveform")
                            .foregroundStyle(.pink)
                            .font(.system(size: 16, weight: .semibold))
                    }
                    HStack(spacing: 28) {
                        Image(systemName: "backward.fill")
                        Image(systemName: "pause.fill")
                        Image(systemName: "forward.fill")
                    }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            } else {
                HStack {
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(LinearGradient(colors: [.pink, .orange], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 16, height: 16)
                            .overlay(Image(systemName: "music.note").font(.system(size: 9, weight: .bold)).foregroundStyle(.white))
                        Text("系统活动")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.86))
                    }
                    .padding(.leading, 10)
                    Spacer()
                    HStack(spacing: 4) {
                        Image(systemName: "waveform")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.pink)
                        Text("02:14")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.82))
                    }
                    .padding(.trailing, 10)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DynamicIslandSimulationHUDView: View {
    @ObservedObject var coordinator: DynamicIslandCoordinator
    let onTriggerOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "rectangle.topthird.inset.filled")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("OLED 灵动岛副岛 · 模拟验证")
                        .font(.system(size: 14, weight: .semibold))
                    Text(coordinator.lastDetectedSummary)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("1. 顶部形态")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Picker("", selection: $coordinator.cutoutMode) {
                    ForEach(TopCutoutMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("2. 模拟系统灵动岛状态（观察屏幕顶部变化）")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Picker("", selection: $coordinator.simulatedState) {
                    ForEach(SimulatedSystemIslandState.allCases) { state in
                        Text(state.title).tag(state)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("3. 系统有活动占用时的退让策略")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Picker("", selection: $coordinator.conflictPolicy) {
                    ForEach(DynamicIslandConflictPolicy.allCases) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Toggle("注入 2 个演示 AI 额度圈（无登录时也能看双圈胶囊）", isOn: $coordinator.injectDemoQuota)
                .font(.system(size: 12))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("高度 \(Int(coordinator.pillHeight)) pt").font(.system(size: 11, design: .monospaced)).frame(width: 78, alignment: .leading)
                    Slider(value: $coordinator.pillHeight, in: 18...44, step: 1)
                }
                HStack {
                    Text("距顶 \(Int(coordinator.pillTopGap)) pt").font(.system(size: 11, design: .monospaced)).frame(width: 78, alignment: .leading)
                    Slider(value: $coordinator.pillTopGap, in: 0...24, step: 1)
                }
                HStack {
                    Text("间距 \(Int(coordinator.pillHorizontalGap)) pt").font(.system(size: 11, design: .monospaced)).frame(width: 78, alignment: .leading)
                    Slider(value: $coordinator.pillHorizontalGap, in: 2...20, step: 1)
                }
            }

            HStack {
                Button("展开剪贴板") {
                    onTriggerOpen()
                }
                .buttonStyle(.borderedProminent)
                Button("抓包 MenuBarAgent") {
                    coordinator.dumpMenuBarAgentDiagnostic()
                }
                Spacer()
                Button("实时检测") {
                    coordinator.simulatedState = .live
                }
            }

            if !coordinator.lastProbeLog.isEmpty {
                ScrollView {
                    Text(coordinator.lastProbeLog)
                        .font(.system(size: 10, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 84)
                .padding(6)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(16)
        .frame(width: 440)
    }
}

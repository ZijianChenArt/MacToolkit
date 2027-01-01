import CoreGraphics

/// Use online displays, not just NSScreen (which can omit a mirrored sink).
/// Neither a lingering audio device nor a cached DDC reply proves a screen is attached.
enum DisplayConnection: Equatable {
    case none, other, ambiguous, target(CGDirectDisplayID)

    var isTarget: Bool {
        if case .target = self { return true }
        return false
    }
    var summary: String {
        switch self {
        case .none: return "未连接外接显示器"
        case .other: return "未检测到支持的 32X3A"
        case .ambiguous: return "检测到多台 32X3A，已暂停控制以免误调"
        case .target: return "TCL 32X3A"
        }
    }

    struct Screen {
        let id: CGDirectDisplayID
        let builtIn: Bool
        let vendor, model: UInt32
    }
    static func classify(_ screens: [Screen]) -> Self {
        let external = screens.filter { !$0.builtIn }
        let matches = external.filter { $0.vendor == 0x506C && $0.model == 0x2004 }
        if matches.count > 1 { return .ambiguous }
        if let screen = matches.first { return .target(screen.id) }
        return external.isEmpty ? .none : .other
    }

    static func detect() -> Self? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
        if count == 0 { return Self.none }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return nil }
        return classify(ids.prefix(Int(count)).map {
            Screen(id: $0, builtIn: CGDisplayIsBuiltin($0) != 0,
                   vendor: CGDisplayVendorNumber($0), model: CGDisplayModelNumber($0))
        })
    }

    static func selfTest() -> Bool {
        let laptop = Screen(id: 1, builtIn: true, vendor: 0x506C, model: 0x2004)
        let tcl = Screen(id: 2, builtIn: false, vendor: 0x506C, model: 0x2004)
        let second = Screen(id: 3, builtIn: false, vendor: 0x506C, model: 0x2004)
        let other = Screen(id: 4, builtIn: false, vendor: 0x506C, model: 0x2010)
        return classify([]) == .none && classify([laptop]) == .none &&
            classify([laptop, other]) == .other && classify([tcl]) == .target(2) &&
            classify([laptop, tcl, other]) == .target(2) &&
            classify([tcl, second]) == .ambiguous && !classify([other]).isTarget
    }
}

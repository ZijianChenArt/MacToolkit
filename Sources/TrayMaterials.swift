import SwiftUI

// Keys describe a control's role, never the contents of a clipboard item or file.
struct TrayPart: Hashable, Identifiable {
    let id: String
    let name: String
    private init(_ id: String, _ name: String) { self.id = id; self.name = name }

    static let badge = Self("badge", "收起时的副岛")
    static let drop = Self("drop", "空暂存盘提示")
    static let plate = Self("plate", "面板底板")
    static let tooltip = Self("tooltip", "悬停提示")
    static let drag = Self("drag", "拖入提示")
    static let files = Self("files", "暂存盘标签")
    static let clipboard = Self("clipboard", "剪贴板标签")
    static let back = Self("back", "返回")
    static let collect = Self("collect", "收集贴图")
    static let capture = Self("capture", "截图")
    static let clear = Self("clear", "清空")
    static let close = Self("close", "收起")
    static let search = Self("search", "搜索框")
    static func filter(_ tab: ClipboardFilterTab) -> Self { Self("filter.\(tab.rawValue)", tab.rawValue) }
    static let row = Self("row", "信息卡")
    static let empty = Self("empty", "空列表提示")
    static let pinImage = Self("pinImage", "悬浮贴图")
    static let add = Self("add", "放入暂存盘")
    static let pin = Self("pin", "置顶")
    static let delete = Self("delete", "删除")
    static let shortcuts = Self("shortcuts", "快捷键提示")
    static let quotaEmpty = Self("quotaEmpty", "未连接提示")
    static let quota = Self("quota", "额度摘要")
    static func provider(_ provider: AIProviderID) -> Self { Self("quota.\(provider.rawValue)", provider.displayName) }
    static let refresh = Self("refresh", "刷新")
    static let settings = Self("settings", "额度设置")
    static let timestamp = Self("timestamp", "更新时间")
    static let file = Self("file", "文件卡片")
    static let removeFile = Self("removeFile", "移出暂存盘")
    static let pinFile = Self("pinFile", "素材组贴图")
    static let page = Self("page", "翻页")
    static let more = Self("more", "更多操作")
    static let feedback = Self("feedback", "处理结果")
    static func action(_ action: FileProcessAction) -> Self { Self("action.\(action.rawValue)", action.title) }
    static let option = Self("option", "选项")
    static let toggle = Self("toggle", "开关")
    static let primary = Self("primary", "确认执行")
    static let warning = Self("warning", "依赖提示")

    static let filters = ClipboardFilterTab.allCases.map(filter)
    static let headerTools: [Self] = [.back, .collect, .capture, .clear, .close]
    static let drawer: [Self] = [.option, .toggle, .primary, .warning]
    static let sections: [(name: String, parts: [Self])] = [
        ("面板", [.plate, .badge, .tooltip, .drag, .drop]),
        ("顶部", [.files, .clipboard] + headerTools),
        ("搜索与筛选", [.search] + filters),
        ("剪贴板", [.row, .empty, .pinImage, .add, .pin, .delete, .shortcuts]),
        ("AI 额度", [.quota, .refresh, .settings, .timestamp, .quotaEmpty] + AIProviderID.allCases.map(provider)),
        ("暂存盘", [.file, .removeFile, .pinFile, .page, .more, .feedback]),
        ("文件操作", FileProcessAction.allCases.map(action)),
        ("处理选项", drawer)
    ]
    static let quotaIDs = Set(([quota] + AIProviderID.allCases.map(provider)).map(\.id))
    static let allIDs = Set(sections.flatMap { $0.parts.map(\.id) })
}

struct TrayMaterialTests: View {
    @ObservedObject private var glass = GlassAppearance.shared
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 12) {
                Text(opaque ? "系统已开启「减少透明度」，玻璃效果暂不显示。" : "玻璃随托盘展开逐渐显现，停稳时完成。关闭时，按钮使用半透明底色和渐变描边。更改自动保存。")
                    .foregroundStyle(.secondary).font(.callout)
                HStack {
                    Button("仅 AI 额度") { glass.setTrayMaterials(TrayPart.quotaIDs) }
                    Button("底板和 AI 额度") { glass.setTrayMaterials(TrayPart.quotaIDs.union([TrayPart.plate.id])) }
                }
                .buttonStyle(.bordered)
                HStack {
                    Button("仅底板") { glass.setTrayMaterials([TrayPart.plate.id]) }
                    Button("全部普通") { glass.setTrayMaterials([]) }
                    Button("全部玻璃") { glass.setTrayMaterials(TrayPart.allIDs) }
                }
                .buttonStyle(.bordered)
                Text("切换预设会关闭滚动边缘模糊，可单独重新开启。")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(TrayPart.sections, id: \.name) { section in
                    Divider()
                    Text(section.name).font(.headline)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 146), spacing: 14)], spacing: 9) {
                        ForEach(section.parts) { part in
                            Toggle(part.name, isOn: Binding(
                                get: { glass.trayMaterials.contains(part.id) },
                                set: { glass.setGlass($0, for: part) }
                            )).toggleStyle(.switch).controlSize(.small)
                                .accessibilityIdentifier("tray.material." + part.id)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }.padding(.vertical, 10)
        } label: {
            HStack {
                Text("托盘材质测试")
                Spacer()
                Text("玻璃 \(glass.trayMaterials.count) / \(TrayPart.allIDs.count)")
                    .foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

// Only optical backings observe this window's progress. The animation is
// sampled from the tray clock, including reversals and skipped display ticks.
@MainActor @Observable
final class TrayMaterialMotion {
    var amount: Double = 0
    var clipboardDrawerExtra: CGFloat?
    var reserveClipboardDrawer = false
    // A newly inserted drawer can start at zero without resetting the tray.
    let drawer: TrayMaterialMotion?

    init(drawer: TrayMaterialMotion? = nil) {
        self.drawer = drawer
    }

    static let duration: TimeInterval = 0.5

    static func reveal(phase: Double, interval: TimeInterval) -> Double {
        guard interval > 0, phase < 1 else { return 1 }
        let t = max(0, 1 - (1 - phase) * interval / min(duration, interval))
        return t * t * (3 - 2 * t)
    }
}

private struct TrayMotionKey: EnvironmentKey {
    static let defaultValue: TrayMaterialMotion? = nil
}

extension EnvironmentValues {
    var trayMotion: TrayMaterialMotion? {
        get { self[TrayMotionKey.self] }
        set { self[TrayMotionKey.self] = newValue }
    }
}

struct TrayMaterialScope: ViewModifier {
    let motion: TrayMaterialMotion
    func body(content: Content) -> some View {
        content.environment(\.trayMotion, motion)
    }
}

struct TraySurface<Plain: View, GlassSurface: View>: View {
    let enabled: Bool
    @ViewBuilder let plain: () -> Plain
    @ViewBuilder let optical: () -> GlassSurface
    @Environment(\.trayMotion) private var motion

    var body: some View {
        if enabled {
            let amount = motion?.amount ?? 1
            ZStack {
                if amount < 1 { plain().opacity(1 - amount).transition(.identity) }
                if amount > 0 { optical().opacity(amount).transition(.identity) }
            }
            .animation(nil, value: amount)
            .allowsHitTesting(false)
        } else {
            plain().allowsHitTesting(false)
        }
    }
}

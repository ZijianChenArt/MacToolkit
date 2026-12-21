import AppKit
import SwiftUI
import ServiceManagement

extension View {
    func systemSwitch() -> some View {
        labelsHidden().toggleStyle(.switch).controlSize(.small).fixedSize()
    }

    func systemGroup() -> some View {
        frame(maxWidth:.infinity, alignment:.leading)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.35), in:.rect(cornerRadius:11))
    }

    func toolkitGlass(radius: CGFloat) -> some View {
        modifier(ToolkitGlass(radius: radius))
    }
}

// A single, full-strength material per window. Only the reading surface
// provides contrast. No additional sidebar blur or faded window opacity.
private struct ToolkitGlass: ViewModifier {
    let radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let opacity = reduceTransparency ? 1.0 : (contrast == .increased ? 0.75 : 0)
        content
            .background(Color(nsColor: .windowBackgroundColor).opacity(opacity), in: shape)
            .glassEffect(reduceTransparency ? .identity : .clear, in: shape)
    }
}

private struct Tile: View {
    var pane: Pane
    var size: CGFloat = 22
    var body: some View {
        let hue = pane == .home ? Color.gray : pane.hue
        Image(systemName:pane == .home ? "gearshape" : pane.symbol)
            .font(.system(size:size * (pane == .home ? 0.72 : 0.58),weight:.medium))
            .foregroundStyle(.white)
            .frame(width:size,height:size)
            .background(LinearGradient(colors:[hue.mix(with:.white,by:0.20),hue.mix(with:.black,by:0.1)],startPoint:.top,endPoint:.bottom),in:.rect(cornerRadius:size*0.25))
            .overlay { RoundedRectangle(cornerRadius:size*0.25).strokeBorder(.white.opacity(0.27)) }
            .shadow(color:.black.opacity(0.12),radius:1,y:1).accessibilityHidden(true)
    }
}
private struct IconMark: View {
    var size: CGFloat
    var body: some View {
        Image(nsImage:Bundle.main.image(forResource:"AppIcon") ?? NSApp.applicationIconImage).resizable().interpolation(.high)
            .frame(width:size,height:size).accessibilityHidden(true)
    }
}
struct QuickPanel: View {
    static let panelSize = NSSize(width:314,height:286)
    @ObservedObject var m: IsletModel
    var body: some View {
        VStack(spacing:10) {
            HStack(spacing:6) {
                IconMark(size:28)
                Text("Mac 工具集").font(.headline)
                Spacer()
                if m.modules.contains(.shelf) {
                    Button("展开暂存区") { m.previewAction() }.buttonStyle(.glass(.clear)).controlSize(.small)
                }
            }
            Divider()
            ModuleRows(m:m, compact:true)
            Divider()
            HStack {
                Button("设置…") { m.showSettings(.home) }.keyboardShortcut(",",modifiers:.command)
                Spacer()
                if m.updates.availableVersion != nil {
                    Button("有新版本") { m.showSettings(.home) }
                        .foregroundStyle(Color.accentColor)
                    Spacer()
                }
                Button("退出") { NSApp.terminate(nil) }.keyboardShortcut("q",modifiers:.command)
            }.buttonStyle(.glass(.clear)).controlSize(.small)
        }.padding(14)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .toolkitGlass(radius: 24)
    }
}

private struct ModuleRows: View {
    @ObservedObject var m: IsletModel
    var compact: Bool
    var body: some View {
        VStack(spacing:0) {
            ForEach(Pane.modules) { pane in
                if pane != .scroll && !compact { Divider() }
                HStack(spacing:12) {
                    Button {
                        if compact { m.showSettings(pane) } else { m.navigate(pane) }
                    } label: {
                        HStack(spacing:10) {
                            if compact {
                                Image(systemName:pane.symbol).font(.system(size:16,weight:.medium))
                                    .frame(width:22,height:22).accessibilityHidden(true)
                            } else { Tile(pane:pane,size:23) }
                            VStack(alignment:.leading,spacing:2) {
                                Text(pane.title)
                                if compact { info(pane) }
                            }
                            Spacer(minLength:1)
                            if !compact { info(pane) }
                            Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold)).foregroundStyle(.tertiary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help("打开"+pane.title+"设置")
                    Toggle(pane.title,isOn:m.toggle(pane)).systemSwitch()
                }.frame(height:compact ? 47 : 48)
            }
        }.padding(.leading,compact ? 1 : 12).padding(.trailing,compact ? 1 : 10)
    }
    func info(_ pane: Pane) -> some View {
        Text(m.status(pane,short:true)).font(.system(size:compact ? 11 : 12))
            .foregroundStyle(m.modules.contains(pane) && !m.running(pane)
                ? Color.orange.mix(with: .primary, by: compact ? 0.56 : 0.30)
                : Color.secondary)
            .lineLimit(1).truncationMode(.tail)
    }
}

private struct SidebarSearch: View {
    @Binding var value: String
    @FocusState private var focused: Bool
    @Environment(\.appearsActive) var active
    var body: some View {
        HStack(spacing:4) {
            Image(systemName:"magnifyingglass").font(.system(size:13,weight:.medium)).foregroundStyle(.secondary)
            TextField("搜索", text:$value).textFieldStyle(.plain).focused($focused)
                .onExitCommand { value = ""; focused = false }
            if !value.isEmpty {
                Button { value = ""; focused = true } label: {
                    Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal,8).frame(height:28).contentShape(Capsule())
        .background(Color.primary.opacity(active ? 0.037 : 0.04),in:.capsule)
        .glassEffect(.clear.interactive(),in:.capsule)
        .overlay { Capsule().strokeBorder(focused && active ? Color.accentColor.opacity(0.68) : Color.clear,lineWidth:2) }
        .onTapGesture { focused = true }
        .onAppear { DispatchQueue.main.async { focused = false } }
        .background { Button("搜索") { focused = true }.keyboardShortcut("f").hidden() }
    }
}

struct ToolbarNavigation: View {
    @ObservedObject var m: IsletModel
    @Environment(\.appearsActive) private var active
    var body: some View {
        HStack(spacing:12) {
            HStack(spacing:0) {
                Button { m.goBack() } label: { Image(systemName:"chevron.left").frame(width:36,height:36).contentShape(Rectangle()) }
                    .disabled(m.past.isEmpty).foregroundStyle(Color.primary.opacity(m.past.isEmpty ? 0.63 : active ? 1 : 0.40)).help("后退").accessibilityLabel("后退").keyboardShortcut("[")
                Color.clear.frame(width:1,height:20)
                Button { m.goForward() } label: { Image(systemName:"chevron.right").frame(width:36,height:36).contentShape(Rectangle()) }
                    .disabled(m.future.isEmpty).foregroundStyle(Color.primary.opacity(m.future.isEmpty ? 0.63 : active ? 1 : 0.40)).help("前进").accessibilityLabel("前进").keyboardShortcut("]")
            }.buttonStyle(.plain).font(.system(size:15,weight:.medium))
                .glassEffect(.clear.interactive(),in:.capsule)
                .overlay { Rectangle().fill(Color.primary.opacity(0.255)).frame(width:1,height:20).allowsHitTesting(false) }
            if m.pane != .home { Text(m.pane.title).font(.system(size:15,weight:.semibold)).foregroundStyle(active ? Color.primary : Color.primary.opacity(0.30)) }
            Spacer(minLength:0)
        }.frame(width:205,height:44)
    }
}

struct SettingsRoot: View {
    @ObservedObject var m: IsletModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appearsActive) private var active
    @State private var query = ""
    var filtered:[Pane] {
        let terms = ["登录 启动 后台 权限 自动 更新 版本 通用 菜单栏", "鼠标 滚轮 自然 传统 反转 滑动 触控板 方向",
                     "刘海 灵动岛 暂存 文件 外接 屏幕 扩展 拖放 预览", "快捷键 映射 语音 转发 外设 Option 按住 单击 键盘"]
        let needle = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return Pane.allCases.filter { needle.isEmpty || ($0.title + " " + terms[$0.rawValue]).localizedCaseInsensitiveContains(needle) }
    }
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:0) {
                SidebarSearch(value:$query).frame(height:28).padding(.top,61).padding(.bottom,9)
                if query.isEmpty {
                    HStack(spacing:6) {
                        IconMark(size:46)
                        VStack(alignment:.leading,spacing:3) {
                            Text("Mac 工具集").font(.system(size:14,weight:.semibold)).foregroundStyle(active ? Color.primary : Color.secondary)
                            Text("版本 " + (Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "1.3.0")).font(.system(size:11)).foregroundStyle(.secondary)
                        }
                    }.padding(.bottom,13)
                }
                ForEach(filtered) { item in
                    Button { m.navigate(item) } label: {
                        HStack(spacing:8) {
                            Tile(pane:item,size:20)
                            Text(item.title).lineLimit(1)
                            Spacer()
                        }.padding(.horizontal,9).frame(height:32)
                        .foregroundStyle(active ? (item == m.pane ? Color.white : Color.primary) : Color.primary.opacity(0.50))
                        .background(item == m.pane ? (active ? Color.accentColor.mix(with:Color(nsColor:.selectedContentBackgroundColor),by:0.43) : Color.primary.opacity(scheme == .dark ? 0.10 : 0.055)) : Color.clear,in:.rect(cornerRadius:7))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(m.pane == item ? .isSelected : [])
                    .padding(.bottom,item == .home && query.isEmpty ? 11 : 0)
                }
                if filtered.isEmpty {
                    Text("没有匹配的设置").foregroundStyle(.secondary).padding(10)
                }
                Spacer()
                Button { NSApp.terminate(nil) } label: {
                    Label("退出 Mac 工具集",systemImage:"power").foregroundStyle(.secondary).padding(10)
                }.buttonStyle(.plain).keyboardShortcut("q",modifiers:.command)
            }.padding(.horizontal,10).padding(.bottom,10)
             .frame(width:232).background(Color(nsColor:.underPageBackgroundColor).opacity(active ? 0.16 : 0.25))
            .overlay(alignment:.trailing) { Divider() }
            VStack(alignment:.leading,spacing:0) {
                Color.clear.frame(height:52.5)
                    .overlay(alignment:.bottom) { Divider().opacity(active ? 0 : 1) }
                ScrollView {
                    VStack(alignment:.leading,spacing:10) {
                        switch m.pane {
                        case .home: home
                        case .scroll: scrolling
                        case .shelf: shelf
                        case .keys: mapping
                        }
                    }
                    .padding(.horizontal,20).padding(.bottom,24).padding(.top,11.5)
                    .frame(maxWidth:700,alignment:.leading).frame(maxWidth:.infinity)
                }.id(m.pane)
            }
        }.ignoresSafeArea().frame(minWidth:709,minHeight:475)
            .toolkitGlass(radius: 26)
    }
    @ViewBuilder var home: some View {
        VStack(spacing:4) {
            Tile(pane:.home,size:49).padding(.bottom,5)
            Text("通用").font(.system(size:20,weight:.semibold))
            Text("管理滚动、文件暂存、快捷键和登录启动设置。")
                .font(.system(size:12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.frame(maxWidth:.infinity).padding(.top,25).padding(.bottom,21).systemGroup()
        ModuleRows(m:m, compact:false).systemGroup()
        setting("登录时启动", m.loginHint.isEmpty ? "在菜单栏运行，保留上次的开关状态。" : m.loginHint) {
            if m.approval {
                Button("登录项设置…") { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(.glass(.clear))
            } else {
                Toggle("登录时启动",isOn:Binding(get:{m.login},set:m.changeLogin)).systemSwitch()
            }
        }.systemGroup()
        setting("自动检查更新", updateMessage) {
            HStack(spacing: 12) {
                Button(m.updates.availableVersion == nil ? "检查更新…" : "查看更新…") { m.updates.check() }
                    .buttonStyle(.glass(.clear))
                    .disabled(!m.updates.canCheck || m.busyForUpdate)
                Toggle("自动检查更新", isOn: Binding(get: { m.updates.automatic }, set: m.updates.setAutomatic))
                    .systemSwitch()
            }
        }.systemGroup()
        access
        HStack {
            Text("关闭窗口后，已开启的功能会继续运行。").font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("检查状态") { m.refresh() }.buttonStyle(.glass(.clear))
        }.padding(.top,5)
    }
    private var updateMessage: String {
        if m.shelf.count > 0 { return "更新需要重新启动，请先取出暂存的文件。" }
        if m.keys.busyForUpdate { return "完成按键操作后即可检查更新。" }
        if let version = m.updates.availableVersion { return "新版本 " + version + " 已可用。" }
        return m.updates.automatic ? "每天在后台检查，发现新版本时在菜单中提醒。" : "已关闭自动检查，仍可手动检查更新。"
    }
    @ViewBuilder var access: some View {
        if m.needsPost || m.needsListen {
            let listen = !m.needsPost
            setting(listen ? "允许输入监控" : "允许控制滚动与按键",
                    m.guidance.isEmpty ? "在「隐私与安全性 → \(listen ? "输入监控" : m.accessName)」中允许 Mac 工具集。" : m.guidance) {
                Button("去授权…") { m.authorize(input:listen) }.buttonStyle(.glass(.clear))
            }.systemGroup()
        }
    }
    func setting<C:View>(_ name:String,_ detail:String = "", @ViewBuilder control:()->C) -> some View {
        HStack(spacing:15) {
            VStack(alignment:.leading,spacing:3) {
                Text(name)
                if !detail.isEmpty {
                    Text(detail).font(.system(size:11.5)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
            }
            Spacer(minLength:2)
            control().fixedSize()
        }.frame(minHeight:27).padding(.vertical,10).padding(.horizontal,10)
    }
    func master(_ pane:Pane) -> some View {
        setting("启用"+pane.title, m.status(pane)) {
            Toggle("启用"+pane.title,isOn:m.toggle(pane)).systemSwitch()
        }.systemGroup()
    }
    @ViewBuilder var scrolling: some View {
        master(.scroll)
        VStack(spacing:0) {
            direction(mouse:true)
            Divider().padding(.horizontal,11)
            direction(mouse:false)
        }.systemGroup()
        foot("只调整上下滚动。横向滚动、网页翻页和切换桌面沿用系统设置。")
        if m.modules.contains(.scroll) { access }
    }
    func direction(mouse: Bool) -> some View {
        let natural = mouse ? m.mouseNatural : m.padNatural
        let title = mouse ? "鼠标滚轮" : "触控板"
        let effect = mouse ? (natural ? "向前推滚轮" : "向自己这边滚动") : (natural ? "双指向上滑" : "双指向下滑")
        return setting(title, "阅读下文时，"+effect+"。") {
            Picker(title,selection:m.direction(mouse:mouse)) {
                Text("传统滚动").tag(false)
                Text("自然滚动").tag(true)
            }.labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).controlSize(.regular)
        }
    }
    func foot(_ text:String) -> some View {
        Text(text).font(.system(size:12)).foregroundStyle(.secondary)
            .fixedSize(horizontal:false,vertical:true).padding(.horizontal,4)
    }
    @ViewBuilder var shelf: some View {
        master(.shelf)
        VStack(spacing:0) {
            setting("内建显示屏","拖到刘海处，暂存区从刘海向两侧和下方展开。收起时，刘海右侧的圆圈显示暂存数量。悬停即可展开。") { }
            Divider().padding(.horizontal,11)
            setting("外接显示屏","拖动文件时，屏幕顶部中央出现悬浮胶囊。靠近即可展开。") { }
        }.systemGroup()
        VStack(spacing:0) {
            setting("靠近展开","有文件时，指针朝刘海或数量提示移动即可展开。移出后自动收起。") { }
            Divider().padding(.horizontal,11)
            setting("拖出后移除","目标接收后自动移除该项。取消拖动则保留。") { }
        }.systemGroup()
        foot("暂存区只记住文件位置。拖出时按访达规则移动或复制，手动移除不删除原件。退出 Mac 工具集后清空列表。")
        HStack {
            Spacer()
            Button("预览暂存区") { m.previewAction() }.buttonStyle(.glass(.clear))
        }.padding(.top,5)
    }
    @ViewBuilder var mapping: some View {
        master(.keys)
        KeyRulesView(engine:m.keys, edit:m.editRule)
        if m.modules.contains(.keys) { access }
    }
}

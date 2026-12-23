import AppKit
import SwiftUI
import ServiceManagement

extension Color {
    // Keep small labels readable even when the window isn't key.
    static var detailLabel: Color { .secondary.mix(with: .primary, by: 0.5) }
}

extension View {
    func systemSwitch() -> some View {
        labelsHidden().toggleStyle(.switch).controlSize(.small).fixedSize()
    }

    func systemGroup() -> some View {
        let shape = RoundedRectangle(cornerRadius: 11)
        return frame(maxWidth:.infinity, alignment:.leading)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.55), in: shape)
            .background(shape.strokeBorder(.primary.opacity(0.10), lineWidth: 1))
    }

    func toolkitGlass(radius: CGFloat, fillOpacity: Double = 0.76) -> some View {
        modifier(ToolkitGlass(radius: radius, fillOpacity: fillOpacity))
    }
}

// Use one glass surface per window. The fill above it softens the backdrop
// without reducing the opacity of text and controls.
private struct ToolkitGlass: ViewModifier {
    let radius: CGFloat
    let fillOpacity: Double
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    private var opacity: Double {
        if reduceTransparency { return 1 }
        return contrast == .increased ? 0.92 : fillOpacity
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .background(Color(nsColor: .windowBackgroundColor).opacity(opacity), in: shape)
            .glassEffect(reduceTransparency ? .identity : .regular, in: shape)
            .clipShape(shape)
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
private struct ModuleRows: View {
    @ObservedObject var m: IsletModel
    var body: some View {
        VStack(spacing:0) {
            ForEach(Pane.modules) { pane in
                if pane != Pane.modules.first { Divider() }
                HStack(spacing:12) {
                    Button {
                        m.navigate(pane)
                    } label: {
                        HStack(spacing:10) {
                            Tile(pane:pane,size:23)
                            Text(pane.title)
                            Spacer(minLength:1)
                            info(pane)
                            Image(systemName:"chevron.right").font(.system(size:10,weight:.semibold)).foregroundStyle(Color.detailLabel)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help("打开"+pane.title+"设置")
                    Toggle(pane.title,isOn:m.toggle(pane)).systemSwitch()
                }.frame(height:48)
            }
        }.padding(.leading,12).padding(.trailing,10)
    }
    func info(_ pane: Pane) -> some View {
        Text(m.status(pane,short:true)).font(.system(size:12))
            .foregroundStyle(m.modules.contains(pane) && !m.running(pane)
                ? Color.orange.mix(with: .primary, by: 0.55)
                : Color.detailLabel)
            .lineLimit(1).truncationMode(.tail)
    }
}

private struct SidebarSearch: View {
    @Binding var value: String
    @FocusState private var focused: Bool
    @Environment(\.appearsActive) var active
    var body: some View {
        HStack(spacing:4) {
            Image(systemName:"magnifyingglass").font(.system(size:13,weight:.medium)).foregroundStyle(Color.detailLabel)
            TextField("搜索", text:$value).textFieldStyle(.plain).focused($focused)
                .onExitCommand { value = ""; focused = false }
            if !value.isEmpty {
                Button { value = ""; focused = true } label: {
                    Image(systemName:"xmark.circle.fill").foregroundStyle(Color.detailLabel)
                }.buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal,8).frame(height:28).contentShape(Capsule())
        .background(.quaternary, in: .capsule)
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
                .background(.quaternary, in: .capsule)
                .overlay { Rectangle().fill(Color.primary.opacity(0.255)).frame(width:1,height:20).allowsHitTesting(false) }
            if m.pane != .home { Text(m.pane.title).font(.system(size:15,weight:.semibold)).foregroundStyle(active ? Color.primary : Color.detailLabel) }
            Spacer(minLength:0)
        }.frame(width:205,height:44)
    }
}

struct SettingsRoot: View {
    @ObservedObject var m: IsletModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appearsActive) private var active
    @State private var query = ""
    @AppStorage("shelf.dockPreviews") private var dockPreviews = false
    @AppStorage("shelf.mediaPreviews") private var mediaPreviews = true
    var filtered:[Pane] {
        let terms = ["登录 启动 后台 权限 自动 更新 版本 通用 菜单栏", "鼠标 滚轮 自然 传统 反转 滑动 触控板 方向",
                     "刘海 灵动岛 暂存 文件 外接 屏幕 扩展 拖放 预览", "快捷键 映射 语音 转发 外设 Option 按住 单击 键盘"]
        let needle = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return (Pane.modules + [.home]).filter { needle.isEmpty || ($0.title + " " + terms[$0.rawValue]).localizedCaseInsensitiveContains(needle) }
    }
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:0) {
                SidebarSearch(value:$query).frame(height:28).padding(.top,61).padding(.bottom,9)
                if query.isEmpty {
                    HStack(spacing:6) {
                        IconMark(size:46)
                        VStack(alignment:.leading,spacing:3) {
                            Text("Mac 工具集").font(.system(size:14,weight:.semibold)).foregroundStyle(active ? Color.primary : Color.detailLabel)
                            Text("版本 " + (Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "1.3.0")).font(.system(size:12)).foregroundStyle(Color.detailLabel)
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
                        .foregroundStyle(active ? (item == m.pane ? Color.white : Color.primary) : Color.detailLabel)
                        .background(item == m.pane ? (active ? Color.accentColor.mix(with:Color(nsColor:.selectedContentBackgroundColor),by:0.43) : Color.primary.opacity(scheme == .dark ? 0.10 : 0.055)) : Color.clear,in:.rect(cornerRadius:7))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(m.pane == item ? .isSelected : [])
                    .padding(.top,item == .home && query.isEmpty ? 11 : 0)
                }
                if filtered.isEmpty {
                    Text("没有匹配的设置").foregroundStyle(Color.detailLabel).padding(10)
                }
                Spacer()
                Button { NSApp.terminate(nil) } label: {
                    Label("退出 Mac 工具集",systemImage:"power").foregroundStyle(Color.detailLabel).padding(10)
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
                .font(.system(size:12)).foregroundStyle(Color.detailLabel).multilineTextAlignment(.center)
        }.frame(maxWidth:.infinity).padding(.top,18).padding(.bottom,14).systemGroup()
        ModuleRows(m:m).systemGroup()
        setting("登录时启动", m.loginHint.isEmpty ? "在菜单栏运行，保留上次的开关状态。" : m.loginHint) {
            if m.approval {
                Button("登录项设置…") { SMAppService.openSystemSettingsLoginItems() }
            } else {
                Toggle("登录时启动",isOn:Binding(get:{m.login},set:m.changeLogin)).systemSwitch()
            }
        }.systemGroup()
        setting("自动检查更新", updateMessage) {
            HStack(spacing: 12) {
                Button(m.updates.availableVersion == nil ? "检查更新…" : "查看更新…") { m.updates.check() }
                    .disabled(!m.updates.canCheck || m.busyForUpdate)
                Toggle("自动检查更新", isOn: Binding(get: { m.updates.automatic }, set: m.updates.setAutomatic))
                    .systemSwitch()
            }
        }.systemGroup()
        access
        HStack {
            Text("关闭窗口后，已开启的功能会继续运行。").font(.callout).foregroundStyle(Color.detailLabel)
            Spacer()
            Button("检查状态") { m.refresh() }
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
                Button("去授权…") { m.authorize(input:listen) }
            }.systemGroup()
        }
    }
    func setting<C:View>(_ name:String,_ detail:String = "", @ViewBuilder control:()->C) -> some View {
        HStack(spacing:15) {
            VStack(alignment:.leading,spacing:3) {
                Text(name)
                if !detail.isEmpty {
                    Text(detail).font(.system(size:12)).foregroundStyle(Color.detailLabel).fixedSize(horizontal:false,vertical:true)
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
        Text(text).font(.system(size:12)).foregroundStyle(Color.detailLabel)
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
            setting("图片和视频预览","只从拖入的图片或视频生成缩略图。关闭后显示类型图标。") {
                Toggle("图片和视频预览", isOn: $mediaPreviews).systemSwitch()
            }
            Divider().padding(.horizontal,11)
            setting("读取 Dock 原件","关闭时仅用现有预览。开启后会读取拖入的图片或视频，可能需要文件夹授权。") {
                Toggle("读取 Dock 原件", isOn: $dockPreviews).systemSwitch().disabled(!mediaPreviews)
            }
            Divider().padding(.horizontal,11)
            setting("靠近展开","有文件时，指针朝刘海或数量提示移动即可展开。移出后自动收起。") { }
            Divider().padding(.horizontal,11)
            setting("拖出后移除","目标接收后自动移除该项。取消拖动则保留。") { }
        }.systemGroup()
        foot("暂存区只记住文件位置。拖出时按访达规则移动或复制，手动移除不删除原件。退出 Mac 工具集后清空列表。")
        HStack {
            Spacer()
            Button("预览暂存区") { m.previewAction() }
        }.padding(.top,5)
    }
    @ViewBuilder var mapping: some View {
        master(.keys)
        KeyRulesView(engine:m.keys, edit:m.editRule)
        if m.modules.contains(.keys) { access }
    }
}

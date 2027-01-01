import SwiftUI
import AppKit

struct SetupView: View {
    let model: IsletModel
    let first: Bool
    let finish: (SetupPlan?) -> Void
    @State private var plan: SetupPlan
    @State private var step: SetupStep = .welcome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: IsletModel, first: Bool, finish: @escaping (SetupPlan?) -> Void) {
        self.model = model
        self.first = first
        self.finish = finish
        _plan = State(initialValue: SetupPlan(model))
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if step == .welcome { welcome } else { options }
            }
            .id(step)
            .transition(.opacity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 6) {
                ForEach(SetupStep.allCases, id: \.rawValue) { page in
                    Circle().fill(step == page ? Color.accentColor : Color.secondary.opacity(0.28))
                        .frame(width: 6, height: 6)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("第 \(step.rawValue + 1) 页，共 \(SetupStep.allCases.count) 页")
            .padding(.vertical, 14)
            Divider()
            HStack(spacing: 10) {
                Button("跳过") { finish(nil) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .help("不保存本次选择，可在通用设置重新打开")
                Spacer()
                if step != .welcome {
                    Button("上一步") { move(-1) }.buttonStyle(.bordered)
                }
                Button {
                    if step == .review { finish(plan) } else { move(1) }
                } label: {
                    Text(step == .review ? "完成" : "继续").frame(minWidth: 58)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(plan.issue(step) != nil)
            }
            .controlSize(.large)
            .padding(.horizontal, 26)
            .padding(.vertical, 17)
        }
        .frame(width: 608, height: 512)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func move(_ direction: Int) {
        guard let next = SetupStep(rawValue: step.rawValue + direction) else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { step = next }
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            ZStack {
                RadialGradient(colors: [Color.accentColor.opacity(0.15), .clear],
                               center: .center, startRadius: 12, endRadius: 130)
                    .frame(width: 310, height: 195)
                let positions: [(Pane, CGFloat, CGFloat, Double)] = [
                    (.shelf, -134, 18, -12), (.pin, -92, -39, 9),
                    (.clipboard, 94, 36, -8), (.aiQuota, 134, -26, 12)
                ]
                ForEach(positions, id: \.0) { item, x, y, angle in
                    ToolkitIconView(pane: item, size: abs(x) < 100 ? 42 : 34)
                        .rotationEffect(.degrees(angle))
                        .offset(x: x, y: y)
                        .shadow(color: .black.opacity(0.09), radius: 5, y: 3)
                }
                Image(nsImage: Bundle.main.image(forResource: "AppIcon") ?? NSApp.applicationIconImage)
                    .resizable().interpolation(.high).frame(width: 122, height: 122)
                    .shadow(color: .black.opacity(0.08), radius: 12, y: 6)
            }.frame(height: 158)
            Text(first ? "欢迎使用 Mac 工具集" : "设置 Mac 工具集")
                .font(.system(size: 28, weight: .bold))
            Text("点击菜单栏的工具箱，打开常用工具。\n\(first ? "所有功能默认关闭，点「完成」后才会开启。" : "已载入当前设置，完成后才会应用更改。")")
                .font(.system(size: 15)).foregroundStyle(.secondary).lineSpacing(5)
                .multilineTextAlignment(.center)
            Text("跳过后可在「设置 → 通用」重新开始。")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 12)
        }
    }

    private var options: some View {
        VStack(spacing: 13) {
            Image(systemName: step.symbol)
                .font(.system(size: 35, weight: .medium))
                .foregroundStyle(Color.accentColor).frame(height: 43)
                .accessibilityHidden(true)
            Text(step.title).font(.system(size: 23, weight: .bold))
            if step == .review {
                review
            } else {
                VStack(spacing: 0) {
                    ForEach(step.panes) { pane in
                        if pane != step.panes.first { Divider() }
                        module(pane)
                    }
                    if step == .background {
                        Divider()
                        service("登录时启动", detail: "登录 Mac 后自动在菜单栏显示工具箱。", symbol: "power", isOn: $plan.login)
                        Divider()
                        service("自动检查更新", detail: "定期检查是否有新版本，可在「通用」中查看。", symbol: "arrow.triangle.2.circlepath", isOn: $plan.automatic)
                    }
                }
                .toggleStyle(.switch)
                .padding(.horizontal, 16)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 15))
                Text(plan.issue(step) ?? hint)
                    .foregroundStyle(plan.issue(step) == nil ? Color.secondary : Color.orange)
                    .font(.callout).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 42)
        .padding(.top, 14)
    }

    private func service(_ title: String, detail: String, symbol: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 32, height: 32).background(Color.gray.gradient, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .accessibilityLabel(title)
        .padding(.vertical, 11)
    }

    private var hint: String {
        switch step {
        case .tools: return "开启截图或剪贴板后，点快捷键即可更改。"
        case .input: return "启用后可能需要在系统设置中允许发送按键。"
        case .devices: return "未连接兼容的外接屏时，显示器控制会自动暂停。"
        case .background: return "可随时在「设置」中调整这些选项。"
        default: return ""
        }
    }

    private func module(_ pane: Pane) -> some View {
        let selected = plan.modules.contains(pane)
        return VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { plan.modules.contains(pane) }, set: { on in
                if on { plan.modules.insert(pane) } else { plan.modules.remove(pane) }
            })) {
                HStack(spacing: 12) {
                    ToolkitIconView(pane: pane, size: 32)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(pane.title).font(.headline)
                        Text(pane.introduction).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                }
            }.accessibilityLabel(pane.title)
            if selected {
                Group {
                    switch pane {
                    case .voiceOrb: VoiceShortcutEditor(orb: model.voiceOrb, keys: model.keys, config: $plan.voice, inSetup: true)
                    case .pin:
                        HStack { Text("截图快捷键"); Spacer(); HotkeyRecorderButton(spec: $plan.screenshot, defaultSpec: .defaultScreenshot) }
                    case .clipboard:
                        HStack { Text("呼出快捷键"); Spacer(); HotkeyRecorderButton(spec: $plan.clipboard, defaultSpec: .defaultClipboard) }
                    case .keys:
                        let rules = model.keys.rules.filter(\.enabled)
                        if let rule = rules.first {
                            Text("\(rule.trigger.display)  →  \(rule.command.display)" + (rules.count > 1 ? " 等 \(rules.count) 条规则" : ""))
                                .lineLimit(1)
                        } else {
                            Text("完成后可在「按键映射」中添加规则。")
                        }
                    case .aiQuota:
                        HStack(spacing: 12) {
                            ForEach(AIProviderID.allCases) { provider in
                                Toggle(provider.displayName, isOn: Binding(get: { plan.providers.contains(provider) }, set: { on in
                                    if on { plan.providers.insert(provider) } else { plan.providers.remove(provider) }
                                }))
                                .toggleStyle(.checkbox)
                            }
                        }.font(.callout)
                    default: EmptyView()
                    }
                }.padding(.leading, 44)
            }
        }.padding(.vertical, 11)
    }

    private var review: some View {
        let selected = Pane.modules.filter { plan.modules.contains($0) }
        return VStack(spacing: 16) {
            Text(selected.isEmpty ? "工具功能全部关闭" : "将启用 \(selected.count) 项功能")
                .font(.headline)
            if !selected.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), alignment: .leading, spacing: 14) {
                    ForEach(selected) { pane in
                        HStack(spacing: 7) {
                            ToolkitIconView(pane: pane, size: 24)
                            Text(pane.title).lineLimit(1)
                        }
                    }
                }
                .padding(18)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
            }
            Text("登录时启动\(plan.login ? "已开启" : "已关闭")　·　自动检查更新\(plan.automatic ? "已开启" : "已关闭")")
                .foregroundStyle(.secondary)
            Text(model.display.playback != nil && !plan.modules.contains(.display)
                 ? "关闭显示器控制会恢复机身音量，建议先暂停播放。"
                 : "点「完成」应用设置。如需授权，会列出相应权限。")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(.top, 8)
    }
}

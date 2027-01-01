import AppKit
import SwiftUI

/// Keep the action row in the same position as displays come and go.
struct ToolboxPanel: View {
    @ObservedObject var model: IsletModel
    let open: (Pane) -> Void
    @State private var confirmQuit = false
    @State private var hovered: Pane?
    @AppStorage("toolbox.hiddenShortcuts") private var hiddenShortcuts = 0

    private func shortcut(_ item: Pane) -> some View {
        Button { open(item) } label: {
            VStack(spacing: 5) {
                ToolkitIconView(pane: item, size: 25)
                Text(item == .clipboard ? "剪贴板" : item.title)
                    .font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 62)
            .background(Color.primary.opacity(hovered == item ? 0.11 : 0.045), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .help(item.title + " · " + model.status(item))
        .onHover { inside in
            if inside { hovered = item } else if hovered == item { hovered = nil }
        }
        .disabled(item == .pin && model.screenPin.isCapturing)
    }

    var body: some View {
        VStack(spacing: 13) {
            let tools = Pane.visibleShortcuts(model.modules, hidden: hiddenShortcuts)
            let screen = model.modules.contains(.display) && model.display.connected
            if !tools.isEmpty {
                HStack(spacing: 7) {
                    ForEach(tools) { item in shortcut(item) }
                }
                Divider()
            } else if !screen {
                Button { model.showSetup() } label: {
                    Label("选择要启用的功能", systemImage: "plus.circle")
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.bordered)
                Divider()
            }
            if screen {
                Button { open(.display) } label: {
                    HStack(spacing: 5) {
                        Text("TCL 32X3A").font(.headline)
                        Spacer()
                        Text("显示器设置").font(.callout).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                DisplayControls(controller: model.display, compact: true)
                Divider()
            }
            HStack {
                Button { open(.home) } label: {
                    Label("设置", systemImage: "gearshape").frame(minHeight: 22)
                }
                .keyboardShortcut(",")
                Spacer()
                Button {
                    if model.busyForUpdate { confirmQuit = true }
                    else { NSApp.terminate(nil) }
                } label: {
                    Label("退出", systemImage: "power").frame(minHeight: 22)
                }
                .keyboardShortcut("q")
                .accessibilityLabel("退出 Mac 工具集")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)
        }
        .alert("退出 Mac 工具集？", isPresented: $confirmQuit) {
            Button("取消", role: .cancel) {}
            Button("退出", role: .destructive) { NSApp.terminate(nil) }
        } message: {
            Text("未保存的暂存项和贴图将关闭。软件音量会停止，声音可能变响。")
        }
        .environment(\.controlActiveState, .active)
        .padding(16)
        .frame(width: 330)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct DisplaySettings: View {
    @ObservedObject var m: IsletModel
    var body: some View {
        if !m.display.connected {
            Section {
                LabeledContent {
                    Button("重新检测") { m.display.refresh() }
                } label: {
                    Text(m.display.summary)
                    Text("连接兼容的显示器后自动恢复")
                }
            }
        } else {
            Section {
                DisplayControls(controller: m.display)
                    .padding(.vertical, 4)
                    .onAppear { m.display.refresh() }
            }
            DisplayColorSettings(controller: m.display)
            Section {
                DisclosureGroup("音量与隐私") {
                    Text("软件音量的 100% 对应机身当前音量。音频只在本机实时处理。")
                    Text("断开、退出或切换输出后需重新启用软件音量。")
                    Button("打开系统音频录制权限…") { DisplayControls.privacy() }
                }
            }
        }
    }
}

private struct DisplayColorSettings: View {
    @ObservedObject var controller: DisplayController

    var body: some View {
        Section("机身色彩") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("显示器色温")
                    Spacer()
                    if controller.changingTemperature { ProgressView().controlSize(.small) }
                    else if controller.temperature == nil {
                        Text(controller.reading ? "读取中…" : "暂时无法读取").font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 7) {
                    ForEach(DisplayTemperature.allCases, id: \.rawValue) { item in
                        preset(item)
                    }
                }
                .disabled(controller.temperature == nil || controller.changingTemperature)
                .padding(.bottom, 2)
            }
            .padding(.vertical, 3)
            if controller.temperature != nil && (controller.levels.keys.contains(where: { $0.isGain }) || controller.temperature == .user) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text("RGB 增益")
                        Spacer()
                        if controller.temperature != .user {
                            Text("选择「自定义」后可调节").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if controller.temperature == .user {
                        gain(.red, "红", .red)
                        gain(.green, "绿", .green)
                        gain(.blue, "蓝", .blue)
                    } else {
                        HStack(spacing: 12) {
                            readout(.red, "红", .red)
                            readout(.green, "绿", .green)
                            readout(.blue, "蓝", .blue)
                        }
                    }
                }.padding(.vertical, 3)
            }
            if !controller.colorError.isEmpty {
                Text(controller.colorError).font(.callout).foregroundStyle(.orange)
            }
        }
    }

    private func readout(_ channel: DisplayController.Feature, _ title: String, _ tint: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(tint).frame(width: 8, height: 8)
            Text(title).foregroundStyle(.secondary)
            Text(controller.levels[channel].map(String.init) ?? "—").monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func gain(_ channel: DisplayController.Feature, _ title: String, _ tint: Color) -> some View {
        let value = controller.levels[channel]
        return HStack(spacing: 9) {
            Circle().fill(tint).frame(width: 8, height: 8)
            Text(title)
            Slider(value: Binding(get: { Double(controller.levels[channel] ?? 0) }, set: {
                controller.adjust(channel, to: Int($0.rounded()))
            }), in: 0...100)
            .labelsHidden().accessibilityLabel(title + "色增益").tint(tint)
            .disabled(value == nil || controller.changingTemperature || controller.reading)
            Text(value.map(String.init) ?? "—").monospacedDigit().frame(width: 30, alignment: .trailing)
        }
    }

    private func preset(_ item: DisplayTemperature) -> some View {
        let selected = item == controller.temperature
        return Button { controller.selectTemperature(item) } label: {
            VStack(spacing: 5) {
                HStack(spacing: 4) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                    } else if item == .user {
                        Image(systemName: "slider.horizontal.3").foregroundStyle(.secondary)
                    } else {
                        Circle().fill(item == .warm ? Color.orange : item == .cool ? Color.cyan : Color.gray.opacity(0.7))
                            .frame(width: 10, height: 10)
                    }
                    Text(item.name).fontWeight(selected ? .semibold : .regular)
                }
                Text(item.detail).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(item == .user ? "使用机身保存的自定义白平衡" : "按显示器协议标称值选择色温")
    }
}

private struct DisplayControls: View {
    @ObservedObject var controller: DisplayController
    var compact = false
    @State private var confirmStop = false

    static func privacy() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if !compact {
                HStack(spacing: 10) {
                    Image(systemName: "display")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(LinearGradient(colors: [.cyan, .blue], startPoint: .top, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("TCL 32X3A").font(.system(size: 14, weight: .semibold))
                        Text(controller.connected ? "声音输出 · " + (controller.routes.current?.name ?? "未选择") :
                                (controller.reading ? "正在读取…" : "未检测到显示器"))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button { controller.refresh() } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.borderless)
                    .disabled(controller.reading)
                    .help("重新读取显示器参数")
                    .accessibilityLabel("重新读取显示器参数")
                }
                Divider()
            }
            if !compact || controller.levels[.brightness] != nil {
                hardware(.brightness, "亮度", "sun.max.fill")
            } else if controller.reading {
                HStack { ProgressView().controlSize(.small); Text("正在读取亮度").foregroundStyle(.secondary) }
            }
            if !compact { hardware(.contrast, "对比度", "circle.lefthalf.filled") }
            if !controller.hardwareError.isEmpty { note(controller.hardwareError) }
            if !compact { Divider() }
            if controller.levels[.volume] != nil && controller.playback == nil && !controller.starting {
                hardware(.volume, "硬件音量", "speaker.wave.2.fill")
                routeButton
            } else {
                softwareAudio
            }
        }
        .alert("停止调节软件音量？", isPresented: $confirmStop) {
            Button("取消", role: .cancel) {}
            Button("停止调节", role: .destructive) { controller.stopAudio() }
        } message: {
            Text("声音会恢复到显示器设定的音量，可能突然变响。建议先暂停播放。")
        }
    }
    @ViewBuilder private var routeButton: some View {
        if !controller.routes.onMonitor, controller.routes.monitor != nil {
            Button("将声音切到 32X3A") { controller.selectDisplay() }
                .controlSize(.small)
                .disabled(controller.routes.current == nil)
        }
    }
    @ViewBuilder private var softwareAudio: some View {
        let active = controller.playback != nil
        if active || !compact {
            slider(title: "软件音量",
                   symbol: controller.muted || controller.level == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                   value: controller.level, enabled: active, mute: active) { controller.changeLevel($0) }
        }
        if active && !compact {
            HStack {
                Button(controller.muted ? "取消静音" : "静音") { controller.toggleMute() }
                Spacer()
                Button("停止调节…") { confirmStop = true }
            }.controlSize(.small)
        } else if active {
            EmptyView()
        } else if controller.routes.monitor == nil {
            note("没有找到 32X3A 的双声道音频输出。")
        } else if !controller.routes.onMonitor {
            note("切换后按显示器原音量播放，请先调低机身音量。")
            routeButton
        } else {
            Button {
                controller.startAudio()
            } label: {
                Text(controller.starting ? "正在启用…" : "启用软件音量")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(controller.starting)
            if !compact { note("预设 " + String(controller.level) + "%，首次启用请允许系统音频录制。") }
        }
        if !controller.audioError.isEmpty {
            note(controller.audioError)
            Button("检查系统音频录制权限…") { Self.privacy() }.buttonStyle(.link)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
    private func hardware(_ feature: DisplayController.Feature, _ title: String, _ symbol: String) -> some View {
        let number = controller.levels[feature]
        return slider(title: title, symbol: symbol, value: number, enabled: number != nil, mute: false) {
            controller.adjust(feature, to: $0)
        }
    }
    private func slider(title: String, symbol: String, value: Int?, enabled: Bool, mute: Bool,
                        change: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 8) {
            if mute {
                Button { controller.toggleMute() } label: {
                    Image(systemName: symbol).frame(width: 20)
                }.buttonStyle(.plain).accessibilityLabel(controller.muted ? "取消静音" : "静音").help(controller.muted ? "取消静音" : "静音")
            } else {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 20)
            }
            Text(title).font(.system(size: 12, weight: .medium)).frame(width: 50, alignment: .leading)
            Slider(value: Binding(get: { Double(value ?? 0) }, set: { change(Int($0.rounded())) }), in: 0...100)
                .labelsHidden().accessibilityLabel(title).disabled(!enabled)
            Text(mute && controller.muted ? "静音" : value.map { "\($0)%" } ?? "—")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(enabled ? .primary : .secondary)
                .frame(width: 37, alignment: .trailing)
        }
    }
}

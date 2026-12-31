import AppKit
import Carbon
import SwiftUI

struct VoiceOrbSettingsView: View {
    @ObservedObject var m: IsletModel
    @ObservedObject var orb: VoiceOrbManager

    @State private var sampleText = ""
    @State private var recording = false
    @State private var draftShortcut: RelayShortcut?
    @State private var recorder = ShortcutRecording()
    @State private var keyMonitor: Any?

    init(m: IsletModel) {
        self.m = m
        self.orb = m.voiceOrb
    }

    var body: some View {
        Section {
            VStack(spacing: 6) {
                ToolkitIconView(pane: .voiceOrb, size: 46)
                    .padding(.bottom, 2)
                Text("语音小球")
                    .font(.system(size: 20, weight: .bold))
                Text("当任意应用的文字输入框获得焦点时，在上方或旁边悬浮一枚液态玻璃语音球，点击即可触发你绑定的语音转文字快捷键。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)

            Toggle("启用悬浮语音小球", isOn: m.toggle(.voiceOrb))
        }

        if orb.config == nil {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.orange)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("尚未绑定语音转文字快捷键")
                            .font(.system(size: 13, weight: .semibold))
                        Text("不同的语音输入法或系统听写使用的快捷键不同（例如双击 Fn、右 Option、⌥+空格、F5 等）。请先在下方录入你当前使用的快捷键，之后点击语音小球即可直接触发。")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        }

        Section("快捷键绑定") {
            LabeledContent {
                HStack(spacing: 8) {
                    if recording {
                        Text(draftShortcut?.display ?? "请按下快捷键…")
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.pink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.pink.opacity(0.12), in: Capsule())
                        Button("完成") { finishRecording(commit: true) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(draftShortcut == nil)
                        Button("取消") { finishRecording(commit: false) }
                            .controlSize(.small)
                    } else {
                        if let config = orb.config {
                            Text(config.displayText)
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(0.08), in: Capsule())
                            Button("重新录入") { startRecording() }
                                .controlSize(.small)
                            Button("清除") { orb.config = nil }
                                .controlSize(.small)
                        } else {
                            Button("开始录入快捷键") { startRecording() }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                        }
                    }
                }
            } label: {
                Text("语音转文字快捷键")
                Text("支持组合键（如 ⌥+空格、⌃⌘S、F5）以及单修饰键（如 Fn、右 ⌥、右 ⌘）")
            }

            if let config = orb.config {
                Picker("触发方式", selection: Binding(
                    get: { config.triggerStyle },
                    set: { next in
                        orb.config = VoiceOrbShortcutConfig(shortcut: config.shortcut, triggerStyle: next)
                    }
                )) {
                    ForEach(VoiceOrbTriggerStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
            }

            LabeledContent {
                HStack(spacing: 6) {
                    presetButton("双击 Fn", shortcut: RelayShortcut(modifiers: [.fn]), style: .doubleTap)
                    presetButton("单击右 ⌥", shortcut: RelayShortcut(modifiers: [.rightOption]), style: .tap)
                    presetButton("按住右 ⌥", shortcut: RelayShortcut(modifiers: [.rightOption]), style: .hold)
                    presetButton("⌥ + 空格", shortcut: RelayShortcut(key: CGKeyCode(kVK_Space), modifiers: [.leftOption], genericOnly: true, keyLabel: "空格"), style: .tap)
                    presetButton("F5", shortcut: RelayShortcut(key: CGKeyCode(kVK_F5), modifiers: [], keyLabel: "F5"), style: .tap)
                }
            } label: {
                Text("常用预设")
                Text("一键填入常见语音转文字快捷键")
            }
        }

        Section("显示与位置") {
            Picker("悬浮位置", selection: $orb.placement) {
                ForEach(VoiceOrbPlacement.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            if orb.offset != .zero {
                Button("恢复默认位置") { orb.resetOffset() }
            }
            LabeledContent("当前状态") {
                Text(orb.statusText)
                    .font(.system(size: 12))
                    .foregroundStyle(orb.config == nil || !m.canPost ? .orange : .secondary)
            }
        }

        Section("现场测试") {
            TextField("点进这个输入框，观察旁边出现的液态玻璃语音小球…", text: $sampleText)
                .textFieldStyle(.roundedBorder)
            Text("直接拖动小球可调整它与输入框的相对位置。右键选择悬浮位置可重置。使用按住说话时，按下后立即拖动即可移动小球。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }

        if !m.canPost {
            Section {
                LabeledContent {
                    Button("前往授权…") { m.authorize(input: false) }
                } label: {
                    Text("需要「\(m.accessName)」权限")
                    Text("用于识别当前聚焦的文字输入框位置，以及在点击语音小球时发送快捷键。")
                }
            }
        }
    }

    private func presetButton(_ title: String, shortcut: RelayShortcut, style: VoiceOrbTriggerStyle) -> some View {
        Button(title) {
            finishRecording(commit: false)
            orb.config = VoiceOrbShortcutConfig(shortcut: shortcut, triggerStyle: style)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func startRecording() {
        stopKeyMonitor()
        recorder = ShortcutRecording()
        draftShortcut = nil
        recording = true
        orb.isRecordingShortcut = true

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            if event.type == .keyDown && event.keyCode == UInt16(kVK_Escape) {
                finishRecording(commit: false)
                return nil
            }
            guard let cgEvent = event.cgEvent else { return nil }
            let input = RelayInput(cgEvent)
            let label = event.type == .keyDown ? ShortcutRecording.keyLabel(event) : nil
            recorder.read(input, label: label)
            if let candidate = recorder.candidate {
                draftShortcut = candidate
                if candidate.key != nil {
                    // Non-modifier chord recorded; auto-commit cleanly.
                    finishRecording(commit: true)
                }
            }
            return nil
        }
    }

    private func finishRecording(commit: Bool) {
        stopKeyMonitor()
        recording = false
        orb.isRecordingShortcut = false
        if commit, let draftShortcut {
            let existingStyle = orb.config?.triggerStyle ?? (draftShortcut.key == nil && draftShortcut.modifiers == [.fn] ? .doubleTap : .tap)
            orb.config = VoiceOrbShortcutConfig(shortcut: draftShortcut, triggerStyle: existingStyle)
        }
        draftShortcut = nil
    }

    private func stopKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}

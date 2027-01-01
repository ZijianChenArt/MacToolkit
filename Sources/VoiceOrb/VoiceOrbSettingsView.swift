import AppKit
import Carbon
import SwiftUI

struct VoiceOrbSettingsView: View {
    @ObservedObject var m: IsletModel
    @ObservedObject var orb: VoiceOrbManager
    @State private var sample = ""

    init(m: IsletModel) { self.m = m; orb = m.voiceOrb }

    var body: some View {
        Section {
            VoiceShortcutEditor(orb: orb, keys: m.keys, config: $orb.config)
            Picker("悬浮位置", selection: $orb.placement) {
                ForEach(VoiceOrbPlacement.allCases) { mode in Text(mode.title).tag(mode) }
            }
            if orb.offset != .zero { Button("恢复默认位置") { orb.resetOffset() } }
        }
        if !m.canPost {
            Section { Button("允许识别输入框和发送快捷键") { m.authorize(input: false) } }
        } else if orb.config != nil {
            Section {
                TextField("点这里测试语音小球", text: $sample).textFieldStyle(.roundedBorder)
            } header: { Text("试一试") } footer: {
                Text("拖动小球可调整位置，右键可重置。")
            }
        }
    }
}

/// For setup this binding is the draft. In Settings it is the saved configuration.
struct VoiceShortcutEditor: View {
    @ObservedObject var orb: VoiceOrbManager
    let keys: KeyEngine
    @Binding var config: VoiceOrbShortcutConfig?
    var inSetup = false
    @State private var recording = false
    @State private var draftShortcut: RelayShortcut?
    @State private var recorder = ShortcutRecording()
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("听写快捷键")
                Spacer()
                if recording {
                    Text(draftShortcut?.display ?? "请按键").foregroundStyle(.secondary)
                    Button("完成") { finishRecording(commit: true) }.disabled(draftShortcut == nil)
                    Button("取消") { finishRecording(commit: false) }
                } else {
                    Menu(config?.displayText ?? "选择预设") {
                        presetButton("双击 Fn", shortcut: RelayShortcut(modifiers: [.fn]), style: .doubleTap)
                        presetButton("单击右 ⌥", shortcut: RelayShortcut(modifiers: [.rightOption]), style: .tap)
                        presetButton("按住右 ⌥", shortcut: RelayShortcut(modifiers: [.rightOption]), style: .hold)
                        presetButton("⌥ + 空格", shortcut: RelayShortcut(key: CGKeyCode(kVK_Space), modifiers: [.leftOption], genericOnly: true, keyLabel: "空格"), style: .tap)
                        presetButton("F5", shortcut: RelayShortcut(key: CGKeyCode(kVK_F5), modifiers: [], keyLabel: "F5"), style: .tap)
                        if config != nil {
                            Divider()
                            Button("清除") { config = nil }
                        }
                    }
                    .fixedSize()
                    Button("录入") { startRecording() }
                }
            }
            if let current = config, !recording {
                HStack {
                    Text("触发方式")
                    Spacer()
                    Picker("触发方式", selection: Binding(get: { current.triggerStyle }, set: {
                        config = VoiceOrbShortcutConfig(shortcut: current.shortcut, triggerStyle: $0)
                    })) {
                        ForEach(VoiceOrbTriggerStyle.allCases) { Text($0.shortTitle).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 174)
                }
            }
            if (config == nil && !inSetup) || recording {
                Text(recording ? "按 Esc 取消。单独使用修饰键时，按下后点「完成」。" : "请选择与系统听写或输入法一致的快捷键。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.bordered)
        .onDisappear { finishRecording(commit: false) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if recording { finishRecording(commit: false) }
        }
    }

    private func presetButton(_ title: String, shortcut: RelayShortcut, style: VoiceOrbTriggerStyle) -> some View {
        Button(title) {
            finishRecording(commit: false)
            config = VoiceOrbShortcutConfig(shortcut: shortcut, triggerStyle: style)
        }
    }

    private func startRecording() {
        finishRecording(commit: false)
        GlobalHotkeyCenter.shared.suspendAll()
        recorder = ShortcutRecording()
        draftShortcut = nil
        recording = true
        keys.setRecording(true)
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
        if keyMonitor == nil { finishRecording(commit: false) }
    }

    private func finishRecording(commit: Bool) {
        guard recording else { return }
        stopKeyMonitor()
        GlobalHotkeyCenter.shared.resumeAll()
        recording = false
        keys.setRecording(false)
        orb.isRecordingShortcut = false
        if commit, let draftShortcut {
            let existingStyle = config?.triggerStyle ?? (draftShortcut.key == nil && draftShortcut.modifiers == [.fn] ? .doubleTap : .tap)
            config = VoiceOrbShortcutConfig(shortcut: draftShortcut, triggerStyle: existingStyle)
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

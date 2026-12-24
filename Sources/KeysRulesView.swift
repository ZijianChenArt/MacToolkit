import AppKit
import SwiftUI

private enum KeySlot: String, Identifiable {
    case trigger = "触发键"
    case command = "发送键"
    var id: Self { self }
}

private struct KeyDraft: Identifiable {
    let id: UUID
    let existing: Bool
    let enabled: Bool
    var trigger: RelayShortcut?
    var command: RelayShortcut?
    var mode: KeyMode

    init(_ rule: KeyRule? = nil) {
        id = rule?.id ?? UUID()
        existing = rule != nil
        enabled = rule?.enabled ?? true
        trigger = rule?.trigger
        command = rule?.command
        mode = rule?.mode ?? .click
    }

    var rule: KeyRule? {
        guard let trigger, let command else { return nil }
        return KeyRule(id: id, trigger: trigger, command: command, mode: mode, enabled: enabled)
    }
}

struct KeyRulesView: View {
    @ObservedObject var engine: KeyEngine
    let edit: (KeyRule?) -> Void
    var showFooterHelp: Bool = true
    @State private var deleting: KeyRule?

    // A SwiftUI sheet on macOS always supplies an opaque background. Host
    // the editor in an AppKit sheet to keep document-modal input handling.
    static func presentEditor(for rule: KeyRule?, engine: KeyEngine, in parent: NSWindow) {
        guard parent.attachedSheet == nil else { return }
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 452, height: 320),
                             styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        sheet.title = rule == nil ? "添加映射规则" : "编辑映射规则"
        sheet.titlebarAppearsTransparent = true
        sheet.titleVisibility = .hidden
        sheet.isOpaque = true
        sheet.backgroundColor = .windowBackgroundColor
        sheet.isReleasedWhenClosed = false
        let recorder = KeyRecorder()
        recorder.sheet = sheet
        let editor = KeyEditor(engine: engine, draft: KeyDraft(rule), recorder: recorder) { [weak sheet] in
            guard let sheet else { return }
            sheet.sheetParent?.endSheet(sheet)
        }
        let host = NSHostingController(rootView: editor)
        host.safeAreaRegions = []
        sheet.contentViewController = host
        sheet.setContentSize(host.view.fittingSize)
        engine.setRecording(true)
        parent.beginSheet(sheet) { _ in
            recorder.cancel()
            engine.setRecording(false)
        }
    }

    var body: some View {
        Section {
            if engine.rules.isEmpty {
                Text("暂无映射规则")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(engine.rules) { rule in
                    row(rule)
                }
            }
        } header: {
            HStack {
                Text("映射规则")
                Spacer()
                Button("添加规则…") { edit(nil) }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("add-key-rule")
            }
        } footer: {
            if showFooterHelp {
                HStack(spacing: 8) {
                    Spacer()
                    SettingsHelpButton(
                        title: "按键映射说明",
                        items: [
                            "实体键盘区分左右修饰键；外设未提供左右信息时按组合键匹配。",
                            "若要触发不同动作，请给外设分配不同的快捷键。",
                            "添加或编辑规则期间会暂时暂停转发，方便直接录入外设按键。"
                        ]
                    )
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 6)
            }
        }
        .alert("删除这条映射规则？", isPresented: Binding(
            get: { deleting != nil },
            set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { rule in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { engine.remove(rule.id) }
        } message: { rule in
            Text("\(rule.trigger.display) → \(rule.command.display)")
        }
    }

    private func row(_ rule: KeyRule) -> some View {
        HStack(spacing: 10) {
            Button { edit(rule) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(rule.trigger.display)  →  \(rule.command.display)")
                        .font(.body)
                        .foregroundStyle(rule.enabled ? Color.primary : Color.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(rule.mode == .click ? "单击，松开时发送一次" : "按住，松开时同步释放")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("编辑映射规则")
            Button("编辑…") { edit(rule) }
                .accessibilityLabel("编辑 \(rule.trigger.display) 的映射")
                .accessibilityIdentifier("edit-key-rule")
            Toggle("启用 \(rule.trigger.display)", isOn: Binding(get: { rule.enabled }, set: { enabled in
                var next = rule
                next.enabled = enabled
                engine.save(next)
            }))
            .labelsHidden()
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("编辑规则…") { edit(rule) }
            Divider()
            Button("删除规则…", role: .destructive) { deleting = rule }
        }
    }
}

// This local recorder is installed only while the sheet is active. We retain
// one shortcut and its duration. No characters are observed in the global tap.
@MainActor
private final class KeyRecorder: ObservableObject {
    weak var sheet: NSWindow?
    @Published var target: KeySlot?
    @Published var preview: RelayShortcut?
    @Published var measured: TimeInterval?
    private var recorder = ShortcutRecording()
    private var monitor: Any?
    private var start: TimeInterval?
    private var suspendedHotkeys = false

    isolated deinit {
        cancel()
    }

    var activeDuration: TimeInterval? {
        guard target == .trigger, let start else { return nil }
        return max(0, ProcessInfo.processInfo.systemUptime - start)
    }

    func begin(_ slot: KeySlot, confirm: @escaping (RelayShortcut) -> Void) {
        cancel()
        target = slot
        if slot == .trigger { measured = nil }
        if !suspendedHotkeys {
            GlobalHotkeyCenter.shared.suspendAll()
            suspendedHotkeys = true
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) {
            [weak self] event in
            guard let self, let cg = event.cgEvent, self.target == slot else { return event }
            guard self.sheet?.isKeyWindow == true else {
                self.cancel()
                return event
            }
            let input = RelayInput(cg)
            let label = event.type == .keyDown ? ShortcutRecording.keyLabel(event) : nil
            self.recorder.read(input, label: label)
            if let value = self.recorder.candidate, self.preview != value {
                self.preview = value
                // Software shortcuts can carry a timestamp from another clock.
                self.start = ProcessInfo.processInfo.systemUptime
            }
            guard let shortcut = self.preview else { return nil }
            let keyUp = input.type == .keyUp && input.key == (shortcut.key ?? UInt16.max)
            let modifiersUp = shortcut.key == nil && input.type == .flagsChanged &&
                !shortcut.stillHeld(input)
            if keyUp || modifiersUp {
                if slot == .trigger { self.measured = self.activeDuration }
                self.cancel()
                confirm(shortcut)
            }
            return nil
        }
    }

    func cancel() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if suspendedHotkeys {
            suspendedHotkeys = false
            GlobalHotkeyCenter.shared.resumeAll()
        }
        target = nil
        preview = nil
        start = nil
        recorder = ShortcutRecording()
    }
}

private struct KeyEditor: View {
    @ObservedObject var engine: KeyEngine
    @State private var draft: KeyDraft
    @ObservedObject private var recorder: KeyRecorder
    private let dismiss: () -> Void

    init(engine: KeyEngine, draft: KeyDraft, recorder: KeyRecorder, dismiss: @escaping () -> Void) {
        self.engine = engine
        _draft = State(initialValue: draft)
        self.recorder = recorder
        self.dismiss = dismiss
    }

    private var issue: String? {
        guard let trigger = draft.trigger else { return nil }
        if engine.rules.contains(where: { $0.id != draft.id && $0.trigger.overlaps(trigger) }) {
            return "已有规则使用这个触发键。请编辑原规则，或换一个组合。"
        }
        if let command = draft.command, trigger.genericOnly == command.genericOnly, trigger.overlaps(command) {
            return "触发键和发送键相同，请换一个按键。"
        }
        return nil
    }

    @State private var confirmDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(draft.existing ? "编辑映射规则" : "添加映射规则")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 6)
            Form {
                Section {
                    field(.trigger, value: draft.trigger)
                    field(.command, value: draft.command)
                    Picker("触发方式", selection: $draft.mode) {
                        ForEach(KeyMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(recorder.target != nil)
                    .accessibilityIdentifier("key-mode")
                } footer: {
                    help
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            HStack(spacing: 8) {
                if draft.existing {
                    Button("删除规则…", role: .destructive) { confirmDelete = true }
                        .foregroundStyle(.red)
                        .disabled(recorder.target != nil)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    guard let rule = draft.rule, issue == nil else { return }
                    engine.save(rule)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.rule == nil || issue != nil || recorder.target != nil)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .frame(width: 452)
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("删除这条映射规则？", isPresented: $confirmDelete) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                engine.remove(draft.id)
                dismiss()
            }
        } message: {
            if let rule = engine.rules.first(where: { $0.id == draft.id }) {
                Text("\(rule.trigger.display) → \(rule.command.display)")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            recorder.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: recorder.sheet)) { _ in
            recorder.cancel()
        }
    }

    @ViewBuilder private var help: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let target = recorder.target {
                if draft.mode == .hold && target == .trigger && recorder.preview != nil {
                    TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                        Text("已按住 \((recorder.activeDuration ?? 0).formatted(.number.precision(.fractionLength(1)))) 秒，松开即可完成录入。")
                            .monospacedDigit().foregroundStyle(Color.accentColor)
                    }
                } else {
                    Text("按下并松开要录入的\(target.rawValue)。录入期间暂停转发。")
                        .foregroundStyle(Color.accentColor)
                }
            } else if let issue {
                Text(issue).foregroundStyle(.red)
            } else {
                if draft.mode == .click {
                    Text("松开触发键时，短按一次发送键。")
                    Text("编辑期间暂停转发，可直接用外设录入。")
                } else {
                    Text("按住触发键时，发送键也会保持按下，最长 5 分钟。")
                    if let seconds = recorder.measured {
                        Text("检测到按住 \(seconds.formatted(.number.precision(.fractionLength(2)))) 秒。" +
                             (seconds < 0.2 ? "若实际按得更久，请换键或改用单击。" : "可再次录入，核对时长。"))
                            .foregroundStyle(seconds < 0.2 ? Color.orange : Color.detailLabel)
                    } else {
                        Text("录入触发键时，可分别按住 1 秒和 3 秒，核对外设是否同步松开。")
                    }
                }
                if let trigger = draft.trigger, trigger.modifiers.isEmpty, trigger.keyLabel?.count == 1 {
                    Text("单个字符会在打字时触发，建议加上修饰键。").foregroundStyle(.orange)
                }
            }
        }
    }

    private func field(_ slot: KeySlot, value: RelayShortcut?) -> some View {
        let active = recorder.target == slot
        let shown = active ? recorder.preview : value
        return HStack(spacing: 10) {
            Text(slot.rawValue).fixedSize()
            Spacer(minLength: 0)
            Text(shown?.display ?? (active ? "请按键…" : "未设置"))
                .foregroundStyle(active ? Color.accentColor : (shown == nil ? Color.detailLabel : Color.primary))
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
            Button(active ? "取消录入" : "录入…") {
                if active {
                    recorder.cancel()
                } else {
                    recorder.begin(slot) { shortcut in
                        if slot == .trigger { draft.trigger = shortcut }
                        else { draft.command = shortcut }
                    }
                }
            }
            .fixedSize()
            .accessibilityLabel((active ? "取消录入" : "录入") + slot.rawValue)
            .accessibilityIdentifier(slot == .trigger ? "record-trigger" : "record-command")
        }
    }
}

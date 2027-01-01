import AppKit
import SwiftUI
import ServiceManagement

struct PermissionCheck {
    let title: String
    let detail: String
    let status: String
    let missing: Bool
    let allowed: Bool
    var actionTitle = "前往设置"
    let open: () -> Void
}

extension IsletModel {
    private func openPrivacy(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    func openCaptureAccess() {
        if !canCapture { _ = CGRequestScreenCaptureAccess() }
        openPrivacy("Privacy_ScreenCapture")
        checkAccess()
    }

    var permissionChecks: [PermissionCheck] {
        let needsCapture = !canCapture && (modules.contains(.pin) || modules.contains(.duo))
        let pasteStatus: String
        switch pasteAccess {
        case .alwaysAllow: pasteStatus = "始终允许"
        case .alwaysDeny: pasteStatus = "已拒绝"
        case .ask: pasteStatus = "询问"
        default: pasteStatus = "系统默认"
        }
        return [
            PermissionCheck(title: "录屏与系统录音", detail: "用于截图和开合动效。动效画面不保存。", status: canCapture ? "已允许" : "未允许", missing: needsCapture, allowed: canCapture) { [weak self] in
                self?.openCaptureAccess()
            },
            PermissionCheck(title: accessName, detail: "用于滚动方向、按键映射、语音小球和自动粘贴。", status: canPost ? "已允许" : "未允许", missing: needsPost, allowed: canPost) { [weak self] in
                guard let self else { return }
                if canPost { openPrivacy("Privacy_Accessibility") } else { authorize(input: false) }
            },
            PermissionCheck(title: "输入监控", detail: "按键映射无法直接监听时才需要。", status: canListen ? "已允许" : "未允许", missing: needsListen, allowed: canListen) { [weak self] in
                guard let self else { return }
                if canListen { openPrivacy("Privacy_ListenEvent") } else { authorize(input: true) }
            },
            PermissionCheck(title: "剪贴板", detail: "读取复制内容并保留历史记录。", status: pasteStatus, missing: modules.contains(.clipboard) && pasteAccess == .alwaysDeny, allowed: pasteAccess == .alwaysAllow) { [weak self] in
                self?.openPrivacy("Privacy_Pasteboard")
            },
            PermissionCheck(title: "登录时启动",
                            detail: loginHint.isEmpty ? "登录后在菜单栏运行，可在通用设置中关闭。" : loginHint,
                            status: approval ? "待批准" : (login ? "已开启" : "已关闭"),
                            missing: approval, allowed: login,
                            actionTitle: login || approval ? "前往设置" : "开启") { [weak self] in
                guard let self else { return }
                if login || approval { SMAppService.openSystemSettingsLoginItems() }
                else { changeLogin(true) }
            }
        ]
    }

    var missingPermissions: Int { permissionChecks.filter(\.missing).count }

    var optionalPermissions: [PermissionCheck] {
        [
            ("局域网", "扫码传输暂存盘中的文件。", "Privacy_LocalNetwork"),
            ("文件与文件夹", "读取拖入的文件和 Dock 原件。", "Privacy_FilesAndFolders"),
            ("自动化", "从 AI 额度设置打开终端执行登录命令。", "Privacy_Automation")
        ].map { title, detail, anchor in
            PermissionCheck(title: title, detail: detail, status: "按需授权", missing: false, allowed: false) { [weak self] in
                self?.openPrivacy(anchor)
            }
        }
    }
}

struct PermissionSettings: View {
    @ObservedObject var m: IsletModel

    var body: some View {
        let checks = m.permissionChecks
        let missing = checks.filter(\.missing)
        Section {
            HStack(spacing: 10) {
                Image(systemName: missing.isEmpty ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .font(.title).foregroundStyle(missing.isEmpty ? Color.green : .orange)
                Text(missing.isEmpty ? "没有待处理的权限" : "有 \(missing.count) 项权限待处理")
                    .font(.headline)
                Spacer()
                Button("重新检测") { m.refresh() }
            }
            .padding(.vertical, 3)
        }
        Section {
            ForEach(missing, id: \.title) { row($0) }
            DisclosureGroup("其他权限与登录项") {
                ForEach(checks.filter { !$0.missing } + m.optionalPermissions, id: \.title) { row($0) }
            }
            DisclosureGroup("已授权但未生效？") {
                Text("在系统设置中移除旧条目，重新添加当前应用并重启 Mac 工具集。")
                    .font(.callout).foregroundStyle(.secondary)
                Button("在访达中显示当前应用") {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }
            }
        }
    }

    private func row(_ item: PermissionCheck) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                Text(item.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Text(item.status).font(.callout)
                .foregroundStyle(item.missing ? Color.orange : (item.allowed ? Color.green : Color.secondary))
            Button(item.actionTitle, action: item.open)
                .accessibilityLabel("\(item.title)，\(item.actionTitle)")
        }
        .padding(.vertical, 2)
    }
}

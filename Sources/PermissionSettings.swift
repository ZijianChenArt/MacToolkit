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
        let usesPanel = !modules.isDisjoint(with: [.shelf, .clipboard, .aiQuota])
        let needsCapture = !canCapture && (modules.contains(.pin) ||
            (usesPanel && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency))
        let pasteStatus: String
        switch pasteAccess {
        case .alwaysAllow: pasteStatus = "始终允许"
        case .alwaysDeny: pasteStatus = "已拒绝"
        case .ask: pasteStatus = "询问"
        default: pasteStatus = "系统默认"
        }
        return [
            PermissionCheck(title: "录屏与系统录音", detail: "用于截图和面板背景取色。取色时不保存图像。", status: canCapture ? "已允许" : "未允许", missing: needsCapture, allowed: canCapture) { [weak self] in
                self?.openCaptureAccess()
            },
            PermissionCheck(title: accessName, detail: "调整滚动方向、发送映射按键和自动粘贴。", status: canPost ? "已允许" : "未允许", missing: needsPost, allowed: canPost) { [weak self] in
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
                VStack(alignment: .leading, spacing: 3) {
                    Text(missing.isEmpty ? "已启用的功能没有待处理权限" : "有 \(missing.count) 项权限待处理")
                        .font(.headline)
                    Text("从系统设置返回时会自动重新检测。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("重新检测") { m.refresh() }
            }
            .padding(.vertical, 3)
        }
        Section("权限状态") {
            ForEach(missing + checks.filter { !$0.missing }, id: \.title) { row($0) }
        }
        Section {
            ForEach(m.optionalPermissions, id: \.title) { row($0) }
        } header: {
            Text("按需授权")
        } footer: {
            Text("这些权限在使用对应功能时由系统询问，请在系统设置中查看实际状态。")
        }
        Section {
            Button("在访达中显示当前应用") {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            }
            Text("如果已勾选仍未生效，请在系统设置中移除旧条目，重新添加上方定位的 Mac 工具集，然后重启应用。")
                .font(.callout).foregroundStyle(.secondary)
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

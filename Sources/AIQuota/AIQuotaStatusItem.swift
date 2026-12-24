import AppKit
import SwiftUI
import Combine

@MainActor
final class AIQuotaStatusItem: NSObject {
    private let manager: AIQuotaManager
    var onOpenInNotch: (() -> Void)?
    private var statusItem: NSStatusItem?
    private var hostingView: NSHostingView<AIQuotaCapsuleBarView>?
    private var popover: NSPopover?
    private var sub: AnyCancellable?

    init(manager: AIQuotaManager) {
        self.manager = manager
        super.init()
        sub = manager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.sync()
            }
        manager.onVisibilityChange = { [weak self] in
            self?.sync()
        }
    }

    func start() {
        sync()
    }

    func stop() {
        popover?.performClose(nil)
        popover = nil
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            hostingView = nil
        }
    }

    func sync() {
        let items = manager.visibleSnapshots
        if items.isEmpty {
            popover?.performClose(nil)
            if let item = statusItem {
                item.isVisible = false
            }
            return
        }

        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            statusItem = item
            if let button = item.button {
                button.title = ""
                button.target = self
                button.action = #selector(togglePopover(_:))
                button.setAccessibilityLabel("AI 额度")

                let host = NSHostingView(rootView: AIQuotaCapsuleBarView(snapshots: items, lowThreshold: manager.lowThresholdPercent))
                host.translatesAutoresizingMaskIntoConstraints = false
                button.addSubview(host)
                NSLayoutConstraint.activate([
                    host.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                    host.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 2),
                    host.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -2)
                ])
                hostingView = host
            }
        }

        guard let item = statusItem, let button = item.button, let host = hostingView else { return }
        host.rootView = AIQuotaCapsuleBarView(snapshots: items, lowThreshold: manager.lowThresholdPercent)
        let width = host.fittingSize.width + 4
        item.length = width
        button.frame.size = NSSize(width: width, height: NSStatusBar.system.thickness)
        button.toolTip = items.map { snap in
            "\(snap.provider.displayName)：\(snap.summaryLine)"
        }.joined(separator: "\n")
        item.isVisible = true
    }

    @objc private func togglePopover(_ sender: Any?) {
        if let onOpenInNotch {
            popover?.performClose(sender)
            onOpenInNotch()
            return
        }
        guard let button = statusItem?.button else { return }
        if let pop = popover, pop.isShown {
            pop.performClose(sender)
            return
        }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = NSHostingController(
            rootView: AIQuotaPopoverView(
                manager: manager,
                onOpenSettings: { [weak self, weak pop] in
                    pop?.performClose(nil)
                    self?.manager.onOpenSettings?()
                }
            )
        )
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover = pop
    }
}

private struct AIQuotaCapsuleBarView: View {
    let snapshots: [AIQuotaSnapshot]
    let lowThreshold: Int
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        HStack(spacing: 7) {
            ForEach(snapshots) { snap in
                let fraction = snap.displayFraction ?? 0
                let level = AIQuotaLevel.classify(fraction: fraction, lowThresholdPercent: lowThreshold)
                HStack(spacing: 4) {
                    Text(snap.provider.shortCode)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(level == .low ? Color(red: 1.0, green: 0.42, blue: 0.38) : (dark ? Color.white.opacity(0.88) : Color.black.opacity(0.80)))
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(dark ? Color.white.opacity(0.22) : Color.black.opacity(0.14))
                            Capsule()
                                .fill(level.barColor(darkBar: dark))
                                .frame(width: max(2.5, geo.size.width * min(1.0, max(0.0, fraction))))
                        }
                    }
                    .frame(width: 18, height: 4)
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 7)
        .frame(height: 19)
        .background(
            Capsule()
                .fill(dark ? Color.white.opacity(0.12) : Color.black.opacity(0.06))
        )
        .overlay(
            Capsule()
                .strokeBorder(dark ? Color.white.opacity(0.18) : Color.black.opacity(0.10), lineWidth: 0.5)
        )
    }
}

struct AIQuotaPopoverView: View {
    @ObservedObject var manager: AIQuotaManager
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                ToolkitIconView(pane: .aiQuota, size: 18)
                Text("AI 额度")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Text(manager.lastUpdatedLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            let rows = manager.visibleSnapshots
            if rows.isEmpty {
                Text("暂无已连接的平台")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 14)
            } else {
                VStack(spacing: 7) {
                    ForEach(rows) { snap in
                        AIQuotaPopoverRow(snap: snap, lowThreshold: manager.lowThresholdPercent)
                    }
                }
            }

            Divider()

            HStack(spacing: 8) {
                Button {
                    manager.refreshNow()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                        Text(manager.isRefreshing ? "刷新中…" : "刷新")
                    }
                }
                .disabled(manager.isRefreshing)

                Spacer()

                Button("设置…") {
                    onOpenSettings()
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
        }
        .padding(14)
        .frame(width: 276)
    }
}

private struct AIQuotaPopoverRow: View {
    let snap: AIQuotaSnapshot
    let lowThreshold: Int
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let cardShape = RoundedRectangle(cornerRadius: 9, style: .continuous)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                AIProviderIconView(provider: snap.provider, size: 12.5, color: .white)
                    .frame(width: 20, height: 20)
                    .background(snap.provider.badgeColor.gradient, in: RoundedRectangle(cornerRadius: 5.5, style: .continuous))

                Text(snap.provider.displayName)
                    .font(.system(size: 12.5, weight: .semibold))

                if let plan = snap.planName, !plan.isEmpty {
                    Text(plan)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }

                Spacer(minLength: 4)

                if let pct = snap.displayPercent {
                    let level = AIQuotaLevel.classify(fraction: snap.displayFraction ?? 0, lowThresholdPercent: lowThreshold)
                    Text("\(pct)%")
                        .font(.system(size: 12, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(level == .low ? Color(red: 1.0, green: 0.38, blue: 0.34) : .primary)
                } else {
                    Text(snap.summaryLine)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if let f = snap.displayFraction {
                let level = AIQuotaLevel.classify(fraction: f, lowThresholdPercent: lowThreshold)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.09))
                        Capsule()
                            .fill(level == .low ? Color(red: 1.0, green: 0.38, blue: 0.34) : snap.provider.barTint(darkSurface: dark))
                            .frame(width: max(3, geo.size.width * min(1.0, max(0.0, f))))
                    }
                }
                .frame(height: 5)
            }

            if let secondary = snap.secondaryWindow {
                let secLevel = AIQuotaLevel.classify(fraction: secondary.remainingFraction, lowThresholdPercent: lowThreshold)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(secondary.label)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(secondary.remainingPercent)%")
                            .font(.system(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(secLevel == .low ? Color(red: 1.0, green: 0.38, blue: 0.34) : .secondary)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08))
                            Capsule()
                                .fill(secLevel == .low ? Color(red: 1.0, green: 0.38, blue: 0.34) : snap.provider.barTint(darkSurface: dark).opacity(0.75))
                                .frame(width: max(3, geo.size.width * min(1.0, max(0.0, secondary.remainingFraction))))
                        }
                    }
                    .frame(height: 3.5)
                }
                .padding(.top, 1)
            }

            if let cd = snap.primaryWindow?.formattedCountdown ?? snap.secondaryWindow?.formattedCountdown ?? snap.statusDetail {
                Text(cd)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(dark ? 0.06 : 0.038), in: cardShape)
        .overlay(cardShape.strokeBorder(Color.primary.opacity(dark ? 0.10 : 0.07), lineWidth: 0.5))
    }
}

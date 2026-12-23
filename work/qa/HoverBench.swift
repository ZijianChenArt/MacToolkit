import QuartzCore

private extension ShelfCanvas {
    var benchOpacity: CGFloat { content.alphaValue }
}

private enum HoverPath: String, CaseIterable { case approach, direct, sweep, slowStop }

private struct HoverRecord {
    var panel: Double?
    var content: Double?
    var fired = false
}

private extension ShelfController {
    // A fresh controller per trial prevents the preceding animation or delayed dismissal
    // from changing the next result. No real event monitors are installed.
    func measure(notch: Bool, path: HoverPath, files: [URL]) async -> HoverRecord? {
        defer { stop() }
        pointerLocation = { ShelfTestInput.mouseLocation }
        enabled = true
        configureDisplays()
        guard let d = displays.first(where: { $0.anchor.hasNotch == notch }) else { return nil }
        let a = d.anchor, frame = d.screen.frame
        // These are the fixed 1.2.1 reference lines even if the new hit area changes.
        let referenceY = frame.maxY - (notch ? 78 : 44)
        let center = NSPoint(x: a.center, y: frame.midY)
        let wing = a.center + a.neck / 2
        let badge = NSPoint(x: notch ? (wing + a.badge.maxX) / 2 : a.badge.midX, y: a.badge.midY)
        let span = min(430, frame.width * 0.4)
        let startPoint = path == .slowStop ? NSPoint(x: a.center, y: a.badge.minY - 80) : path == .sweep ? NSPoint(x: a.center - span, y: frame.maxY - 15) : center
        ShelfTestInput.mouseLocation = startPoint
        list.add(files)
        refreshBadges()
        hoverMoved(startPoint)
        try? await Task.sleep(nanoseconds: 45_000_000)
        guard count == files.count, d.badge.isVisible, active == nil else { return nil }

        let started = CACurrentMediaTime()
        var crossed: Double?, visible: Double?, half: Double?
        var previous = startPoint
        let duration: Double = path == .direct ? 0 : path == .slowStop ? 0.65 : 0.22
        while true {
            let now = CACurrentMediaTime()
            let elapsed = now - started
            let t = CGFloat(min(1, elapsed / max(0.001, duration)))
            let point: NSPoint
            switch path {
            case .slowStop:
                point = NSPoint(x: a.center, y: startPoint.y + 68 * t)
            case .approach:
                point = NSPoint(x: a.center, y: center.y + (a.top - 4 - center.y) * t)
            case .direct:
                point = badge
            case .sweep:
                point = NSPoint(x: startPoint.x + span * 2 * t, y: startPoint.y)
            }
            if path != .sweep && crossed == nil && point.y >= referenceY { crossed = now }
            if point != previous {
                ShelfTestInput.mouseLocation = point
                hoverMoved(point)
                previous = point
            }
            let sampled = CACurrentMediaTime()
            if d.panel.isVisible {
                if visible == nil { visible = sampled }
                if half == nil && d.canvas.benchOpacity >= 0.5 { half = sampled }
            }
            if path == .sweep || path == .slowStop {
                // Continue sampling after exit to count a timer firing on stale coordinates.
                if elapsed >= duration + 0.4 { break }
            } else if (crossed != nil && half != nil && elapsed >= duration) || elapsed > duration + 1.4 {
                break
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        if path == .sweep || path == .slowStop { return HoverRecord(fired: visible != nil) }
        guard let reference = crossed else { return nil }
        return HoverRecord(panel: visible.map { ($0 - reference) * 1000 },
                           content: half.map { ($0 - reference) * 1000 }, fired: visible != nil)
    }
}

@main private enum HoverBench {
    private static func summary(_ samples: [Double]) -> String {
        guard !samples.isEmpty else { return "missing" }
        let ordered = samples.sorted()
        let median = (ordered[(ordered.count - 1) / 2] + ordered[ordered.count / 2]) / 2
        return "\(Int(median.rounded()))ms[" + samples.map { String(Int($0.rounded())) }.joined(separator: ",") + "]"
    }

    @MainActor private static func run() async throws -> Bool {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let urls = (1...5).map { root.appendingPathComponent("Hover-\($0).txt") }
        for file in urls { try Data(file.lastPathComponent.utf8).write(to: file, options: .withoutOverwriting) }
        print("files=[1,3,5] sample=5ms reference=notch78/external44pt path=220ms median_ms[rounds] reduceMotion=\(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)")
        var ok = true
        for notch in [true, false] {
            let screen = notch ? "notch" : "external"
            for path in HoverPath.allCases {
                var results: [HoverRecord] = []
                for count in [1, 3, 5] {
                    let controller = ShelfController()
                    guard let record = await controller.measure(notch: notch, path: path, files: Array(urls.prefix(count))) else {
                        print("FAIL \(screen) \(path.rawValue) setup or reference unavailable")
                        return false
                    }
                    results.append(record)
                }
                if path == .sweep || path == .slowStop {
                    let hits = results.filter(\.fired).count
                    print(screen, path.rawValue, "false_opens=\(hits)/\(results.count)")
                    if hits != 0 { ok = false }
                } else {
                    let panels = results.compactMap(\.panel), contents = results.compactMap(\.content)
                    print(screen, path.rawValue, "panel=\(summary(panels)) alpha50=\(summary(contents)) success=\(contents.count)/\(results.count)")
                    if contents.count != results.count { ok = false }
                }
                fflush(stdout)
            }
        }
        return ok
    }

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do { let ok = try await run(); exit(ok ? 0 : 1) }
            catch { print("FAIL", error); exit(1) }
        }
        app.run()
    }
}

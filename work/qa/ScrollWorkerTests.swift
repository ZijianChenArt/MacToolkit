
// Appended to ScrollEngine.swift for this test only. Use an inert source
// and in-memory events so the tests cannot change system scrolling.
private extension WheelWorker {
    func submit(_ action: @escaping @Sendable () -> Void) -> Bool {
        guard let current = lock.withLock({ loop }) else { return false }
        CFRunLoopPerformBlock(current, CFRunLoopMode.defaultMode.rawValue, action)
        CFRunLoopWakeUp(current)
        return true
    }
}

@main
private enum ScrollWorkerTests {
    static func waitUntil(_ check: () -> Bool) {
        let deadline = CACurrentMediaTime() + 2
        while !check() {
            precondition(CACurrentMediaTime() < deadline, "wheel worker failed to start or stop")
            Thread.sleep(forTimeInterval: 0.001)
        }
    }

    static func source() -> CFRunLoopSource {
        var context = CFRunLoopSourceContext()
        context.perform = { _ in }
        return CFRunLoopSourceCreate(nil, 0, &context)
    }

    @MainActor static func main() {
        precondition(ScrollEngine.selfTest())
        let initial = WheelWorker.Settings(mouse: true, trackpad: false, system: false, logitechPIDs: [42])
        var worker: WheelWorker? = WheelWorker(settings: initial) { _, _ in preconditionFailure() }
        let inert = source()
        worker!.start(inert)
        waitUntil { worker!.submit({}) }
        func check(_ worker: WheelWorker, expected: [Int64]) {
            let completed = DispatchSemaphore(value: 0)
            precondition(worker.submit {
                precondition(!Thread.isMainThread)
                for _ in 0..<256 {
                    for (index, pid) in [Int64(0), 42, 44, 0].enumerated() {
                        let event = CGEvent(scrollWheelEvent2Source: nil, units: .line,
                                            wheelCount: 2, wheel1: 3, wheel2: -2, wheel3: 0)!
                        event.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
                        if index == 3 { event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 1) }
                        worker.filter(.scrollWheel, event)
                        precondition(VerticalMotion(event).line == expected[index])
                        precondition(event.getIntegerValueField(.scrollWheelEventDeltaAxis2) == -2)
                    }
                }
                completed.signal()
            })
            // The main thread is deliberately unavailable to service callbacks.
            precondition(completed.wait(timeout: .now() + 2) == .success)
        }
        check(worker!, expected: [-3, -3, 3, 3])
        worker!.configure(.init(mouse: true, trackpad: false, system: true, logitechPIDs: [44]))
        check(worker!, expected: [3, 3, -3, -3])
        let released = { [weak worker] in worker == nil }
        worker!.stop()
        worker = nil
        waitUntil(released)
        for _ in 0..<48 {
            var transient: WheelWorker? = WheelWorker(settings: initial) { _, _ in preconditionFailure() }
            let stopped = { [weak transient] in transient == nil }
            let idle = source()
            transient!.start(idle)
            CFRunLoopSourceInvalidate(idle)
            transient!.stop()
            transient = nil
            waitUntil(stopped)
        }
        print("PASS 2048 wheel events during main-thread wait, settings, momentum, driver changes, shutdown and 48 restarts")
    }
}

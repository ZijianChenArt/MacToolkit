import AppKit
import Combine
import CoreAudio
import Synchronization

private final class PendingChange: Sendable { let cancelled = Atomic<Bool>(false) }

@MainActor
final class DisplayController: NSObject, ObservableObject {
    typealias Feature = TCLHardware.Feature
    @Published private(set) var levels: [Feature: Int] = [:]
    @Published private(set) var reading = false
    @Published private(set) var hardwareError = ""
    @Published private(set) var routes = DisplayAudio.Routes()
    @Published private(set) var playback: DisplayPlayback?
    @Published private(set) var starting = false
    @Published private(set) var audioError = ""
    @Published private(set) var level = min(100, max(0, UserDefaults.standard.object(forKey: "display.softwareLevel") as? Int ?? 40))
    @Published private(set) var muted = false
    private var enabled = false
    @Published private(set) var temperature: DisplayTemperature?
    @Published private(set) var changingTemperature = false
    @Published private(set) var colorError = ""
    private var presetJob: DispatchWorkItem?
    private let hardwareQueue = DispatchQueue(label: "local.chen.display.ddc", qos: .userInitiated)
    private var generation = 0
    private var pending: [Feature: Task<Void,Never>] = [:]
    private var routeListener: AudioObjectPropertyListenerBlock?
    private var observer: Any?
    private var health: Timer?
    @Published private(set) var connection: DisplayConnection = .none
    private var wakeObserver: Any?
    private var settleTask: Task<Void,Never>?
    private var readJob: DispatchWorkItem?
    var connected: Bool { enabled && connection.isTarget }
    var summary: String { connection.summary }

    // Preference and attachment are independent. When disconnected only
    // the screen/wake observers remain; there is no DDC or audio polling.
    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        if !on { stop(); return }
        enabled = true
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                           object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screensChanged() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                          object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.screensChanged() }
        }
        screensChanged()
    }

    private func screensChanged() {
        guard enabled else { return }
        settleTask?.cancel()
        refresh()
        // After a hot plug, EDID and the audio endpoint can arrive later than the display list.
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1250))
            guard !Task.isCancelled, let self, self.enabled else { return }
            self.refresh(onlyIfMissing: true)
        }
    }

    private func observeAudio() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _,_ in
            Task { @MainActor in self?.updateRoutes() }
        }
        routeListener = listener
        for property in [kAudioHardwarePropertyDevices,kAudioHardwarePropertyDefaultOutputDevice] {
            var key = DisplayAudio.address(property)
            AudioObjectAddPropertyListenerBlock(DisplayAudio.system, &key, .main, listener)
        }
    }

    func stop() {
        enabled = false
        settleTask?.cancel()
        settleTask = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        disconnect()
        connection = .none
    }

    private func disconnect() {
        generation += 1
        readJob?.cancel()
        readJob = nil
        for task in pending.values { task.cancel() }
        pending.removeAll()
        levels.removeAll()
        reading = false
        hardwareError = ""
        if let listener = routeListener {
            for property in [kAudioHardwarePropertyDevices,kAudioHardwarePropertyDefaultOutputDevice] {
                var key = DisplayAudio.address(property)
                AudioObjectRemovePropertyListenerBlock(DisplayAudio.system, &key, .main, listener)
            }
        }
        routeListener = nil
        stopAudio()
        routes = .init()
        presetJob?.cancel()
        presetJob = nil
        temperature = nil
        changingTemperature = false
        colorError = ""
    }

    func selectTemperature(_ choice: DisplayTemperature) {
        guard connected, !changingTemperature, temperature != nil, temperature != choice else { return }
        for feature in Feature.allCases where feature.isGain {
            pending.removeValue(forKey: feature)?.cancel()
            levels[feature] = nil
        }
        colorError = ""
        changingTemperature = true
        let ticket = generation
        let job = DispatchWorkItem { [weak self] in
            let response = TCLHardware.select(choice)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == ticket else { return }
                self.presetJob = nil
                self.changingTemperature = false
                self.temperature = response
                if response != choice { self.colorError = "显示器未确认该预设，请检查机身图像模式后刷新。" }
                self.refresh()
            }
        }
        presetJob = job
        hardwareQueue.async(execute: job)
    }

    func refresh(onlyIfMissing: Bool = false) {
        guard enabled, let detected = DisplayConnection.detect() else { return }
        if connection != detected {
            if connection.isTarget { disconnect() }
            connection = detected
            if detected.isTarget { observeAudio() }
        }
        guard connected else { return }
        updateRoutes()
        if onlyIfMissing, levels[.brightness] != nil { return }
        guard !reading, !changingTemperature, pending.isEmpty else { return }
        reading = true
        hardwareError = ""
        let ticket = generation
        let job = DispatchWorkItem { [weak self] in
            let values = TCLHardware.read()
            DispatchQueue.main.async { [weak self] in
                guard let self, ticket == self.generation else { return }
                self.readJob = nil
                self.reading = false
                if !self.changingTemperature { self.temperature = values.temperature }
                for feature in Feature.allCases where self.pending[feature] == nil {
                    if feature.isGain && self.changingTemperature { continue }
                    self.levels[feature] = values.levels[feature]
                }
                if values.levels[.brightness] == nil {
                    self.hardwareError = "未读到亮度，请检查连接和显示器的 DDC/CI 开关。"
                }
            }
        }
        readJob = job
        hardwareQueue.async(execute: job)
    }

    // Coalesce drag events. A stale reply must never snap a moving thumb back.
    func adjust(_ feature: Feature, to value: Int) {
        guard connected, levels[feature] != nil, (0...100).contains(value),
              !feature.isGain || (temperature == .user && !changingTemperature && !reading) else { return }
        let ticket = generation
        if feature.isGain { colorError = "" }
        levels[feature] = value
        hardwareError = ""
        pending[feature]?.cancel()
        pending[feature] = Task { [weak self, hardwareQueue] in
            try? await Task.sleep(for: .milliseconds(115))
            guard !Task.isCancelled else { return }
            let change = PendingChange()
            let actual: Int? = await withTaskCancellationHandler {
                await withCheckedContinuation { reply in
                    hardwareQueue.async {
                        reply.resume(returning: change.cancelled.load(ordering: .relaxed) ? nil : TCLHardware.set(feature, percent: value))
                    }
                }
            } onCancel: { change.cancelled.store(true, ordering: .relaxed) }
            guard !Task.isCancelled, let self, self.generation == ticket else { return }
            self.pending[feature] = nil
            self.levels[feature] = actual
            if actual != value {
                if feature.isGain {
                    self.colorError = "机身未确认增益，正在核对自定义模式和实际读数。"
                    self.refresh()
                } else {
                    self.hardwareError = actual == nil ? "未能确认更改，请刷新读数。" : "显示器返回了不同的数值，已显示实际读数。"
                }
            }
        }
    }

    private func updateRoutes() {
        guard connected else { return }
        let next = DisplayAudio.routes()
        if let playback, next.current != playback.target || next.monitor != playback.target {
            stopAudio()
        }
        if routes != next { routes = next }
    }
    func selectDisplay() {
        guard connected, let monitor = routes.monitor, let current = routes.current, !routes.onMonitor else { return }
        audioError = DisplayAudio.select(monitor, replacing: current) ? "" : "切换失败，请在「系统设置 → 声音」选择 32X3A。"
        updateRoutes()
    }
    func changeLevel(_ value: Int) {
        level = max(0,min(100,value))
        muted = false
        UserDefaults.standard.set(level,forKey: "display.softwareLevel")
        playback?.gain.percent.store(level, ordering: .relaxed)
    }
    func toggleMute() {
        guard let playback else { return }
        muted.toggle()
        playback.gain.percent.store(muted ? 0 : level, ordering: .relaxed)
    }
    func startAudio() {
        updateRoutes()
        guard connected, !starting, playback == nil, routes.onMonitor, let monitor = routes.monitor else { return }
        starting = true
        audioError = ""
        let ticket = generation
        let volume = level
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let session = DisplayPlayback(target: monitor, level: volume)
            var failure = ""
            do { try session.start() }
            catch DisplayPlayback.Failure.format { failure = "需要双声道立体声，请检查「音频 MIDI 设置」。" }
            catch { failure = "未能启用，请检查系统音频录制权限后重试。" }
            let message = failure
            DispatchQueue.main.async { [weak self] in
                guard let self, self.enabled, ticket == self.generation else { session.stop(); return }
                self.starting = false
                self.updateRoutes()
                guard message.isEmpty, self.routes.current == monitor, self.routes.monitor == monitor else {
                    session.stop()
                    self.audioError = message.isEmpty ? "输出设备已变化，请重试。" : message
                    return
                }
                self.playback = session
                self.health = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, let session = self.playback else { return }
                        if session.gain.invalid.load(ordering: .relaxed) {
                            self.stopAudio()
                            self.audioError = "音频格式已变化，请检查双声道设置后重新启用。"
                        }
                    }
                }
            }
        }
    }
    func stopAudio() {
        health?.invalidate()
        health = nil
        playback?.stop()
        playback = nil
        muted = false
        starting = false
        audioError = ""
    }
}

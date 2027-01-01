import AppKit
import Combine
import Sparkle

/// The updater starts only for the running menu bar app. A scheduled check
/// advertises itself in the existing menu without changing keyboard focus.
@MainActor
final class ToolkitUpdates: NSObject, ObservableObject, SPUUpdaterDelegate, @MainActor SPUStandardUserDriverDelegate {
    @Published private(set) var availableVersion: String?
    @Published private(set) var automatic = false
    @Published private(set) var canCheck = false
    @Published private(set) var automaticInstall = false
    @Published private(set) var allowsAutomaticInstall = false
    private var controller: SPUStandardUpdaterController?
    private var observations: Set<AnyCancellable> = []
    private var postponedHandler: (() -> Void)?
    private var postponeTimer: Timer?
    private weak var model: IsletModel?

    func start(_ model: IsletModel) {
        guard controller == nil else { return }
        self.model = model
        let driver = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        controller = driver
        automatic = driver.updater.automaticallyChecksForUpdates
        driver.updater.publisher(for: \.automaticallyDownloadsUpdates)
            .receive(on: RunLoop.main).sink { [weak self] in self?.automaticInstall = $0 }
            .store(in: &observations)
        driver.updater.publisher(for: \.allowsAutomaticUpdates)
            .receive(on: RunLoop.main).sink { [weak self] in self?.allowsAutomaticInstall = $0 }
            .store(in: &observations)
        driver.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main).sink { [weak self] in self?.canCheck = $0 }
            .store(in: &observations)
        driver.updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: RunLoop.main).sink { [weak self] in self?.automatic = $0 }
            .store(in: &observations)
    }

    func setAutomatic(_ enabled: Bool) {
        guard let updater = controller?.updater else { return }
        updater.automaticallyChecksForUpdates = enabled
        automatic = updater.automaticallyChecksForUpdates
    }

    func setAutomaticInstall(_ enabled: Bool) {
        guard let updater = controller?.updater, updater.allowsAutomaticUpdates else { return }
        updater.automaticallyDownloadsUpdates = enabled
        automaticInstall = updater.automaticallyDownloadsUpdates
    }

    func check() {
        guard let controller, controller.updater.canCheckForUpdates, model?.busyForUpdate == false else { return }
        controller.checkForUpdates(nil)
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                              andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                  state: SPUUserUpdateState) {
        if !handleShowingUpdate { availableVersion = update.displayVersionString }
    }

    func standardUserDriverWillFinishUpdateSession() {
        availableVersion = nil
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        let isBusy = (model?.busyForUpdate == true) || NSEvent.pressedMouseButtons != 0
        guard isBusy else { return false }
        postponedHandler = installHandler
        postponeTimer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { t.invalidate(); return }
                let stillBusy = (self.model?.busyForUpdate == true) || NSEvent.pressedMouseButtons != 0
                if !stillBusy {
                    t.invalidate()
                    self.postponeTimer = nil
                    let handler = self.postponedHandler
                    self.postponedHandler = nil
                    handler?()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        postponeTimer = timer
        return true
    }
}

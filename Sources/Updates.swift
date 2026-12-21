import AppKit
import Combine
import Sparkle

/// The updater starts only for the running menu bar app. A scheduled check
/// advertises itself in the existing menu without changing keyboard focus.
@MainActor
final class ToolkitUpdates: NSObject, ObservableObject, SPUUpdaterDelegate, @MainActor SPUStandardUserDriverDelegate {
    @Published private(set) var availableVersion: String?
    @Published private(set) var automatic = true
    @Published private(set) var canCheck = false
    private var controller: SPUStandardUpdaterController?
    private var observation: AnyCancellable?
    private weak var model: IsletModel?

    func start(_ model: IsletModel) {
        guard controller == nil else { return }
        self.model = model
        let driver = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        controller = driver
        automatic = driver.updater.automaticallyChecksForUpdates
        observation = driver.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main).sink { [weak self] in self?.canCheck = $0 }
    }

    func setAutomatic(_ enabled: Bool) {
        guard let updater = controller?.updater else { return }
        updater.automaticallyChecksForUpdates = enabled
        automatic = updater.automaticallyChecksForUpdates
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

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        model?.busyForUpdate == false && NSEvent.pressedMouseButtons == 0
    }
}

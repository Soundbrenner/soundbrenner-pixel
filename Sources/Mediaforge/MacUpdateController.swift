#if os(macOS) && canImport(Sparkle)
import AppKit
import Sparkle

@MainActor final class MacUpdateController {
    let updater: SPUUpdater

    init(updaterDelegate: SPUUpdaterDelegate?, userDriverDelegate: SPUStandardUserDriverDelegate?) {
        let bundle = Bundle.main
        let driver = MacUpdateUserDriver(hostBundle: bundle, delegate: userDriverDelegate)
        updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: driver,
                             delegate: updaterDelegate)

        // Earlier builds could persist a skip for the current release.
        for key in ["SUSkippedVersion", "SUSkippedMajorVersion", "SUSkippedMajorSubreleaseVersion"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        do {
            try updater.start()
        } catch {
            NSLog("Couldn’t start the updater: %@", error.localizedDescription)
        }
    }

    func checkForUpdates(_ sender: Any?) {
        updater.checkForUpdates()
    }
}

@MainActor private final class MacUpdateUserDriver: SPUStandardUserDriver {
    private var usesInstallAndCancel = false

    override init(hostBundle: Bundle, delegate: SPUStandardUserDriverDelegate?) {
        super.init(hostBundle: hostBundle, delegate: delegate)
        NotificationCenter.default.addObserver(self, selector: #selector(updateWindowBecameKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
    }

    override func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        // Once Sparkle has staged an automatic installation, dismissing
        // installs on quit. Keep its explicit labels in that state.
        usesInstallAndCancel = state.stage != .installing && !item.isInformationOnlyUpdate
        super.showUpdateFound(with: item, state: state) { choice in
            reply(choice == .skip ? .dismiss : choice)
        }
        for window in NSApp.windows { configureUpdateWindow(window) }
    }

    @objc private func updateWindowBecameKey(_ notification: Notification) {
        if let window = notification.object as? NSWindow { configureUpdateWindow(window) }
    }

    private func configureUpdateWindow(_ window: NSWindow) {
        // Sparkle does not expose a skip-button preference. Its standard alert
        // uses this window identifier and action in the bundled nib.
        guard window.identifier?.rawValue == "SUUpdateAlert", let content = window.contentView else { return }
        configureUpdateButtons(in: content)
    }

    private func configureUpdateButtons(in view: NSView) {
        if let button = view as? NSButton {
            switch button.action {
            case NSSelectorFromString("skipThisVersion:"):
                button.isHidden = true
                button.isEnabled = false
            case NSSelectorFromString("remindMeLater:") where usesInstallAndCancel:
                button.title = "Cancel"
                button.isHidden = false
            case NSSelectorFromString("installUpdate:") where usesInstallAndCancel:
                button.title = "Install"
            default:
                break
            }
        }
        for child in view.subviews { configureUpdateButtons(in: child) }
    }
}
#endif

#if os(macOS) && canImport(Sparkle)
import AppKit
import Sparkle
import SoundbrennerAppUI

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
            updater.automaticallyChecksForUpdates = true
            updater.automaticallyDownloadsUpdates = false
            try updater.start()
            updater.checkForUpdatesInBackground()
        } catch {
            NSLog("Couldn’t start the updater: %@", error.localizedDescription)
        }
    }

    func checkForUpdates(_ sender: Any?) {
        if updater.canCheckForUpdates { updater.checkForUpdates() }
    }
}

@MainActor private final class MacUpdateUserDriver: SPUStandardUserDriver {
    private weak var notesDelegate: SPUStandardUserDriverDelegate?

    override init(hostBundle: Bundle, delegate: SPUStandardUserDriverDelegate?) {
        super.init(hostBundle: hostBundle, delegate: delegate)
        notesDelegate = delegate
    }

    override func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard state.stage != .installing, !item.isInformationOnlyUpdate else {
            super.showUpdateFound(with: item, state: state, reply: reply)
            return
        }

        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? ProcessInfo.processInfo.processName
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let notes = notesDelegate?.standardUserDriverWillShowReleaseNotesText?(
            NSAttributedString(string: ""), forUpdate: item,
            withBundleDisplayVersion: version, bundleVersion: build
        )?.string
        var instructions = "Install \(appName) \(item.displayVersionString) to continue."
        if let notes, !notes.isEmpty { instructions += "\n\n" + notes }
        let confirmed = MacRequiredUpdate.present(appName: appName, version: item.displayVersionString,
                                                  instructions: instructions)
        reply(confirmed ? .install : .dismiss)
    }
}
#endif

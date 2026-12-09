#if os(macOS)
import AppKit

/// Shared launch-time prompt for a newer, installable production release.
@MainActor
public enum MacRequiredUpdate {
    public static func present(appName: String, version: String, instructions: String? = nil) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Update available"
        alert.informativeText = instructions
            ?? "Install \(appName) \(version) to continue."
        alert.icon = NSApp.applicationIconImage
        alert.addButton(withTitle: "Update")
        alert.window.styleMask.remove(.closable)
        // An app-modal alert keeps the rest of the app unavailable until the update starts.
        return alert.runModal() == .alertFirstButtonReturn
    }
}
#endif

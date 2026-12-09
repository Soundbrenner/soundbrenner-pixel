#if os(macOS)
import AppKit
import OSLog
import SwiftUI

/// Shared full-window layout for apps that use Soundbrenner Google sign-in.
public struct MacGoogleSignInLayout: View {
    private let appName: String
    private let isEnabled: Bool
    private let showsError: Bool
    private let signIn: @MainActor () async throws -> Void
    @State private var errorMessage: String?
    @State private var attempt: Task<Void, Never>?

    private var isWaitingForBrowser: Bool { attempt != nil }

    public init(
        appName: String, isEnabled: Bool = true, showsError: Bool = false,
        signIn: @escaping @MainActor () async throws -> Void
    ) {
        self.appName = appName
        self.isEnabled = isEnabled
        self.showsError = showsError
        self.signIn = signIn
    }

    public var body: some View {
        VStack(spacing: 16) {
            // Balance the icon's transparent inset and the extra room above the button.
            MacLoginHeader.appIcon
                .padding(.bottom, -4)
            MacLoginHeader.titleLabel("Log in to \(appName)")
            Text(isWaitingForBrowser
                 ? "Finish signing in to Google."
                 : "Use your Soundbrenner Google account.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 5)
            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            action
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 360)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .macNeutralInitialFocus()
        .onDisappear { attempt?.cancel() }
    }

    private var action: some View {
        let button = Button(isWaitingForBrowser ? "Cancel" : "Continue with Google", action: performAction)
        return Group {
            if #available(macOS 26.0, *) {
                if isWaitingForBrowser { button.buttonStyle(.glass) }
                else { button.buttonStyle(.glassProminent) }
            } else {
                if isWaitingForBrowser { button.buttonStyle(.bordered) }
                else { button.buttonStyle(.borderedProminent) }
            }
        }
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .macHoverHighlight(Capsule(), color: isWaitingForBrowser ? .primary : .white)
        .keyboardShortcut(isWaitingForBrowser ? .cancelAction : .defaultAction)
        .disabled(!isWaitingForBrowser && !isEnabled)
    }

    private func performAction() {
        if let attempt {
            attempt.cancel()
            return
        }
        guard isEnabled else { return }
        errorMessage = nil
        attempt = Task {
            defer { attempt = nil }
            do {
                try await signIn()
            } catch where Task.isCancelled {
                return
            } catch is CancellationError {
                return
            } catch {
                if showsError { errorMessage = error.localizedDescription }
                let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "SoundbrennerAppUI", category: "Sign-in")
                log.error("Google sign-in did not complete: \(error.localizedDescription, privacy: .private)")
            }
        }
    }
}

/// Runs the same browser handoff for apps whose servers broker Google Workspace sign-in.
@MainActor
public enum MacGoogleSignIn {
    public struct Attempt: Decodable, Sendable {
        public let url: URL
        public let proof: String
    }

    public static func run<Session>(
        start: () async throws -> Attempt,
        finish: (String) async throws -> Session?
    ) async throws -> Session {
        let attempt = try await start()
        try Task.checkCancellation()
        let deadline = ContinuousClock.now + .seconds(300)
        try openInBrowser(attempt.url)
        try await Task.sleep(for: .seconds(3))
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let session = try await finish(attempt.proof) {
                try Task.checkCancellation()
                return session
            }
            try await Task.sleep(for: .seconds(3))
        }
        throw Failure(message: "Google sign-in expired. Try again.")
    }

    /// Opens a verified Google authorization URL in the user's default browser.
    public static func openInBrowser(_ url: URL) throws {
        try Task.checkCancellation()
        guard url.scheme == "https", url.host == "accounts.google.com",
              url.path == "/o/oauth2/v2/auth", url.port == nil,
              url.user == nil, url.password == nil else {
            throw Failure(message: "Couldn’t open Google sign-in.")
        }
        guard NSWorkspace.shared.open(url) else { throw Failure(message: "Couldn’t open your browser.") }
    }

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}
#endif

#if os(macOS)
import AppKit
import SwiftUI

public extension View {
    /// Opens a new window or sheet without pre-focusing one of its controls.
    /// Apply once at the root of a surface that has no intended text-entry target.
    /// Also clears restored toolbar focus when the window becomes active.
    @MainActor
    func macNeutralInitialFocus() -> some View {
        background {
            MacInitialFocusAnchor()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct MacInitialFocusAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> NeutralResponder {
        let view = NeutralResponder()
        view.focusRingType = .none
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: NeutralResponder, context: Context) {}

    final class NeutralResponder: NSView {
        private weak var initializedWindow: NSWindow?

        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== initializedWindow else { return }
            NotificationCenter.default.removeObserver(self)
            initializedWindow = window
            guard let window else { return }
            window.initialFirstResponder = self
            NotificationCenter.default.addObserver(
                self, selector: #selector(activationChanged),
                name: NSWindow.didBecomeKeyNotification, object: window
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(activationChanged),
                name: NSApplication.didBecomeActiveNotification, object: NSApp
            )
            // SwiftUI installs its native key-view loop as the surface attaches.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window,
                      window.initialFirstResponder === self,
                      !(window.firstResponder is NSTextView) else { return }
                window.makeFirstResponder(self)
            }
        }

        @objc private func activationChanged(_ notification: Notification) {
            // AppKit can restore its key view during activation, after the
            // notification. Leave focus in the window content and in editors.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window,
                      window.isKeyWindow, window.attachedSheet == nil,
                      window.toolbar?.isVisible == true,
                      let focusedView = window.firstResponder as? NSView,
                      !(focusedView is NSText), !(focusedView is NSTextField),
                      let content = window.contentView,
                      !focusedView.isDescendant(of: content),
                      focusedView.convert(focusedView.bounds, to: nil).midY >= window.contentLayoutRect.maxY else { return }
                window.makeFirstResponder(self)
            }
        }
    }
}
#endif

#if os(macOS)
import AppKit
import SwiftUI

public extension View {
    /// Opens a new window or sheet without pre-focusing one of its controls.
    /// Apply once at the root of a surface that has no intended text-entry target.
    /// Also clears restored toolbar or auto-assigned control focus when the window becomes active.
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

@MainActor
public extension NSWindow {
    /// Restores focus to the window's neutral responder (when installed) instead of nil,
    /// preventing AppKit from auto-focusing the first key view on activation.
    func restoreNeutralFocus() {
        if let initial = initialFirstResponder, initial !== self {
            makeFirstResponder(initial)
        } else {
            makeFirstResponder(nil)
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
        private weak var resignedResponder: NSResponder?
        private var hasResignedKey = false

        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== initializedWindow else { return }
            NotificationCenter.default.removeObserver(self)
            initializedWindow = window
            resignedResponder = nil
            hasResignedKey = false
            guard let window else { return }
            window.initialFirstResponder = self
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowDidResignKey),
                name: NSWindow.didResignKeyNotification, object: window
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(activationChanged),
                name: NSWindow.didBecomeKeyNotification, object: window
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(activationChanged),
                name: NSApplication.didBecomeActiveNotification, object: NSApp
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(sheetDidEnd),
                name: NSWindow.didEndSheetNotification, object: window
            )
            // SwiftUI installs its native key-view loop as the surface attaches.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window,
                      window.initialFirstResponder === self,
                      !(window.firstResponder is NSTextView) else { return }
                window.makeFirstResponder(self)
            }
        }

        private static func isPointerActivationEvent(_ event: NSEvent?) -> Bool {
            guard let type = event?.type else { return false }
            switch type {
            case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                return true
            default:
                return false
            }
        }

        @objc private func windowDidResignKey(_ notification: Notification) {
            guard let window, self.window === window else { return }
            hasResignedKey = true
            resignedResponder = window.firstResponder
            if window.firstResponder === window {
                window.makeFirstResponder(self)
            }
        }

        @objc private func sheetDidEnd(_ notification: Notification) {
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window,
                      window.isKeyWindow, window.attachedSheet == nil else { return }
                if window.firstResponder === window {
                    window.makeFirstResponder(self)
                    return
                }
                guard let focusedView = window.firstResponder as? NSView,
                      focusedView !== self,
                      !(focusedView is NSText), !(focusedView is NSTextField) else { return }
                let inToolbar = window.toolbar?.isVisible == true &&
                    window.contentView.map { !focusedView.isDescendant(of: $0) } == true &&
                    focusedView.convert(focusedView.bounds, to: nil).midY >= window.contentLayoutRect.maxY
                if inToolbar || focusedView is NSButton || focusedView is NSSegmentedControl {
                    window.makeFirstResponder(self)
                }
            }
        }

        @objc private func activationChanged(_ notification: Notification) {
            let activatedByPointer = Self.isPointerActivationEvent(NSApp.currentEvent)
            // AppKit can restore its key view during activation, after the
            // notification. Leave intentional focus in editors and clicked views.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window,
                      window.isKeyWindow, window.attachedSheet == nil else { return }
                if window.firstResponder === window {
                    window.makeFirstResponder(self)
                    return
                }
                guard let focusedView = window.firstResponder as? NSView,
                      focusedView !== self,
                      !(focusedView is NSText), !(focusedView is NSTextField) else { return }
                if window.toolbar?.isVisible == true,
                   let content = window.contentView,
                   !focusedView.isDescendant(of: content),
                   focusedView.convert(focusedView.bounds, to: nil).midY >= window.contentLayoutRect.maxY {
                    window.makeFirstResponder(self)
                    return
                }
                guard !activatedByPointer else { return }
                let resignedWasNeutral = hasResignedKey && (resignedResponder == nil ||
                    resignedResponder === self || resignedResponder === window)
                if resignedWasNeutral && focusedView !== resignedResponder {
                    window.makeFirstResponder(self)
                }
            }
        }
    }
}
#endif

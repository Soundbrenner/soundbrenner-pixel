#if os(macOS)
import AppKit
import SwiftUI

public extension View {
    /// Place on the sidebar content so the nearest native split view owns restoration.
    func macAutosaveSidebarWidth(_ name: String = "MainSidebar") -> some View {
        background {
            MacSidebarWidthAnchor(name: name)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

@MainActor
public enum MacSidebarWidth {
    /// Used by sidebars that are created by the system, such as a TabView sidebar.
    public static func configure(containing sidebar: NSView, name: String = "MainSidebar") {
        var current = sidebar.superview
        while let view = current {
            if let split = view as? NSSplitView, split.isVertical {
                if split.autosaveName != name { split.autosaveName = name }
                return
            }
            current = view.superview
        }
    }
}

private struct MacSidebarWidthAnchor: NSViewRepresentable {
    let name: String

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.name = name
        view.scheduleConfiguration()
    }

    final class Anchor: NSView {
        var name = ""
        private var configurationPending = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleConfiguration()
        }

        override func layout() {
            super.layout()
            scheduleConfiguration()
        }

        func scheduleConfiguration() {
            guard !configurationPending, window != nil else { return }
            configurationPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                configurationPending = false
                guard window != nil, !name.isEmpty else { return }
                MacSidebarWidth.configure(containing: self, name: name)
            }
        }
    }
}
#endif

#if os(macOS)
import AppKit
import SwiftUI

/// Keeps native source-list selection neutral while preserving keyboard focus.
public final class NeutralSidebarRowView: NSTableRowView {
    public override var isEmphasized: Bool {
        get { false }
        set { super.isEmphasized = false }
    }
}

public extension View {
    /// Adds pointer feedback to a custom control without changing its hit area.
    func macHoverHighlight<S: Shape>(
        _ shape: S,
        color: Color = .primary,
        selected: Bool = false,
        hoverOpacity: Double = 1
    ) -> some View {
        modifier(MacHoverHighlight(shape: shape, color: color, selected: selected, hoverOpacity: hoverOpacity))
    }

    /// Standard bordered actions inline with content.
    func macBorderedContentAction(accent: Color = .accentColor) -> some View {
        let radius: CGFloat = 6
        return buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: radius))
            .macHoverHighlight(RoundedRectangle(cornerRadius: radius), color: accent)
    }
}

private struct MacHoverHighlight<S: Shape>: ViewModifier {
    let shape: S
    let color: Color
    let selected: Bool
    let hoverOpacity: Double

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var showsHighlight: Bool { isHovered && isEnabled && !selected }

    func body(content: Content) -> some View {
        content
            .opacity(showsHighlight ? hoverOpacity : 1)
            .overlay {
                shape.fill(color.opacity(showsHighlight && hoverOpacity == 1 ? 0.07 : 0))
                    .allowsHitTesting(false)
            }
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: showsHighlight)
    }
}

/// Common credential fields. The host owns submission, validation and account policy.
public struct MacLoginFields: View {
    private let emailTitle: String
    private let usesSoundbrennerAccount: Bool
    @Binding private var email: String
    @Binding private var password: String

    public init(
        emailTitle: String = "Soundbrenner email",
        usesSoundbrennerAccount: Bool = true,
        email: Binding<String>,
        password: Binding<String>
    ) {
        self.emailTitle = emailTitle
        self.usesSoundbrennerAccount = usesSoundbrennerAccount
        _email = email
        _password = password
    }

    public var body: some View {
        Form {
            TextField("", text: $email, prompt: Text(emailTitle))
                .accessibilityLabel(emailTitle)
                .textContentType(usesSoundbrennerAccount ? .username : nil)
            SecureField("", text: $password, prompt: Text("Password"))
                .accessibilityLabel("Password")
                .textContentType(usesSoundbrennerAccount ? .password : nil)
        }
        .labelsHidden()
        .multilineTextAlignment(.leading)
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
    }
}

public struct MacLoginHeader: View {
    private let title: String

    public init(_ title: String) {
        self.title = title
    }

    public var body: some View {
        Self.appIcon
        Self.titleLabel(title)
    }

    static var appIcon: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: 64, height: 64)
            .accessibilityHidden(true)
    }

    static func titleLabel(_ title: String) -> some View {
        Text(title)
            .font(.title.weight(.semibold))
    }
}

/// Overlays a sticky sidebar footer while giving the scroll view its measured bottom clearance.
public struct MacAccountFooter<Content: View, Footer: View>: View {
    private let content: (CGFloat) -> Content
    private let footer: Footer
    @State private var footerHeight: CGFloat = 0

    public init(
        @ViewBuilder content: @escaping (CGFloat) -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.content = content
        self.footer = footer()
    }

    public var body: some View {
        content(footerHeight)
            .overlay(alignment: .bottom) {
                footer.onGeometryChange(for: CGFloat.self, of: { $0.size.height }) {
                    footerHeight = $0
                }
            }
    }
}

/// The height and in-window backdrop shared by sticky sidebar controls.
public struct MacSidebarFooterSurface<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    private let backdropTint: Color?
    private let usesRegularGlass: Bool
    private let content: Content

    public init(
        backdropTint: Color? = nil,
        usesRegularGlass: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.backdropTint = backdropTint
        self.usesRegularGlass = usesRegularGlass
        self.content = content()
    }

    private var showsRegularGlass: Bool {
        if #available(macOS 26.0, *) { return usesRegularGlass }
        return false
    }

    public var body: some View {
        VStack(spacing: 0) {
            Divider().opacity(showsRegularGlass ? 0 : 1)
            content.frame(height: 52)
        }
        .frame(maxWidth: .infinity)
        .background {
            Group {
                if #available(macOS 26.0, *), showsRegularGlass {
                    // Keep the glass rim outside the visible footer.
                    Rectangle().fill(.clear)
                        .glassEffect(.regular.tint(backdropTint), in: Rectangle().inset(by: -24))
                        .clipped()
                } else {
                    Rectangle()
                        .fill(.ultraThinMaterial)
                        .overlay {
                            // Keep the material close to the sidebar's resting tone in dark mode.
                            if colorScheme == .dark {
                                Rectangle().fill(.black.opacity(0.18))
                            }
                        }
                        .overlay {
                            if let backdropTint {
                                Rectangle().fill(backdropTint)
                            }
                        }
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// A source-list scroll view whose rows can pass behind the fixed account footer.
public final class MacAccountSidebarScrollView: NSScrollView {
    public var accountFooterHeight: CGFloat = 0 {
        didSet { if accountFooterHeight != oldValue { updateAccountInsets() } }
    }

    public override func layout() {
        super.layout()
        updateAccountInsets()
    }

    private func updateAccountInsets() {
        let insets = NSEdgeInsets(top: safeAreaInsets.top, left: 0, bottom: accountFooterHeight, right: 0)
        if automaticallyAdjustsContentInsets { automaticallyAdjustsContentInsets = false }
        if contentInsets.top != insets.top || contentInsets.bottom != insets.bottom {
            contentInsets = insets
        }
        if scrollerInsets.bottom != accountFooterHeight {
            scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: accountFooterHeight, right: 0)
        }
    }
}

/// Account entry point for the bottom of a Mac sidebar or window.
public struct MacAccountRow<Actions: View>: View {
    private let name: String?
    private let email: String?
    private let avatarURL: URL?
    private let avatarImage: NSImage?
    private let footerBackdropTint: Color?
    private let footerUsesRegularGlass: Bool
    private let actions: Actions
    @Environment(\.colorScheme) private var colorScheme

    public init(
        name: String?,
        email: String? = nil,
        avatarURL: URL? = nil,
        avatarImage: NSImage? = nil,
        footerBackdropTint: Color? = nil,
        footerUsesRegularGlass: Bool = true,
        @ViewBuilder actions: () -> Actions
    ) {
        self.name = name
        self.email = email
        self.avatarURL = avatarURL
        self.avatarImage = avatarImage
        self.footerBackdropTint = footerBackdropTint
        self.footerUsesRegularGlass = footerUsesRegularGlass
        self.actions = actions()
    }

    public var body: some View {
        let localImage: Image? = {
            if let avatarImage { return Image(nsImage: avatarImage) }
            if let avatarURL, avatarURL.isFileURL, let image = NSImage(contentsOf: avatarURL) {
                return Image(nsImage: image)
            }
            return nil
        }()
        let remoteURL = localImage == nil && avatarURL?.scheme?.lowercased() == "https" ? avatarURL : nil
        MacSidebarFooterSurface(backdropTint: footerBackdropTint, usesRegularGlass: footerUsesRegularGlass) {
            AsyncImage(url: remoteURL) { phase in
                Menu {
                    MacAccountMenuDetails(name: name, email: email)
                    actions
                } label: {
                    HStack(spacing: 6) {
                        avatarImage(localImage ?? phase.image)
                            .accessibilityHidden(true)
                        Text(displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .macHoverHighlight(RoundedRectangle(cornerRadius: 6), hoverOpacity: 0.75)
                .accessibilityLabel(Text("Account, \(displayName)"))
                .help(displayName)
            }
            // The borderless menu supplies its own 3-point leading inset.
            .padding(.leading, 15)
            .padding(.trailing, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var displayName: String {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name, !name.isEmpty { return name }
        let email = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let email, !email.isEmpty { return email }
        return "Logged out"
    }

    private func avatarImage(_ photo: Image?) -> Image {
        // The menu adds 4 points between the image and title. Include the remaining 2 in the image.
        let labelImage = avatar(photo)
            .frame(width: 30, height: 28, alignment: .leading)
            .environment(\.colorScheme, colorScheme)
        let renderer = ImageRenderer(content: labelImage)
        renderer.scale = 2
        guard let image = renderer.nsImage else { return Image(systemName: "person.crop.circle") }
        return Image(nsImage: image).renderingMode(.original)
    }

    private func avatar(_ photo: Image?) -> some View {
        Group {
            if let photo {
                photo.resizable().scaledToFill()
            } else {
                Circle().fill(Color.primary.opacity(0.08)).overlay {
                    if let initials {
                        Text(initials).font(.system(size: 9, weight: .semibold))
                    } else {
                        Image(systemName: "person.fill").font(.system(size: 10, weight: .medium))
                    }
                }
            }
        }
        .frame(width: 28, height: 28)
        .clipShape(Circle())
    }

    private var initials: String? {
        guard let name else { return nil }
        let initials = String(name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first))
        return initials.isEmpty ? nil : initials.uppercased()
    }
}

/// Identity shown above actions in both the footer and the application menu.
public struct MacAccountMenuDetails: View {
    private let name: String?
    private let email: String?

    public init(name: String?, email: String? = nil) {
        self.name = name
        self.email = email
    }

    public var body: some View {
        let address = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        Text(address.flatMap { $0.isEmpty ? nil : $0 } ?? name ?? "Logged out")
        Divider()
    }
}

/// Uses the button label's foreground for an animated progress indicator.
public struct MacButtonProgress: View {
    public init() {}

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 12)) { timeline in
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let phase = Int(timeline.date.timeIntervalSinceReferenceDate * 12) % 12

                for segment in 0..<12 {
                    let angle = Double(segment) * .pi / 6
                    let x = cos(angle)
                    let y = sin(angle)
                    var stroke = Path()
                    stroke.move(to: CGPoint(x: center.x + 4 * x, y: center.y + 4 * y))
                    stroke.addLine(to: CGPoint(x: center.x + 7 * x, y: center.y + 7 * y))
                    var segmentContext = context
                    let distance = (phase - segment + 12) % 12
                    segmentContext.opacity = 1 - Double(distance) * 0.07
                    segmentContext.stroke(stroke, with: .foreground, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                }
            }
        }
        .frame(width: 16, height: 16)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The compact layout and submission states shared by branded Mac login screens.
public struct MacLoginLayout<Footer: View>: View {
    private let title: String
    private let emailTitle: String
    private let usesSoundbrennerAccount: Bool
    @Binding private var email: String
    @Binding private var password: String
    private let busy: Bool
    private let error: String?
    private let tint: Color
    private let actionForeground: Color
    private let action: () -> Void
    private let footer: Footer
    @Environment(\.appearsActive) private var appearsActive

    public init(
        _ title: String,
        emailTitle: String = "Soundbrenner email",
        usesSoundbrennerAccount: Bool = true,
        email: Binding<String>,
        password: Binding<String>,
        busy: Bool,
        error: String? = nil,
        tint: Color = .accentColor,
        actionForeground: Color = .white,
        action: @escaping () -> Void,
        @ViewBuilder footer: () -> Footer = { EmptyView() }
    ) {
        self.title = title
        self.emailTitle = emailTitle
        self.usesSoundbrennerAccount = usesSoundbrennerAccount
        _email = email
        _password = password
        self.busy = busy
        self.error = error
        self.tint = tint
        self.actionForeground = actionForeground
        self.action = action
        self.footer = footer()
    }

    private var state: MacLoginSubmissionState {
        .init(email: email, password: password, busy: busy)
    }

    public var body: some View {
        VStack(spacing: 12) {
            MacLoginHeader(title)
            MacLoginFields(
                emailTitle: emailTitle, usesSoundbrennerAccount: usesSoundbrennerAccount,
                email: $email, password: $password
            )
                // The grouped form reserves outer space even with scrolling disabled.
                .padding(.vertical, -12)
                .disabled(busy)
            if let error {
                MacLoginError(error)
                    // The grouped form still has a bottom inset after its outer padding is removed.
                    .padding(.top, -9)
            }
            submitButton
            footer
        }
        .frame(width: 360)
        .onSubmit(submit)
    }

    private var labelColor: Color {
        if state == .incomplete { return .secondary }
        return busy || appearsActive ? actionForeground : .primary
    }

    private var submitButton: some View {
        Group {
            if #available(macOS 26.0, *) {
                button
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .background {
                        if busy && !appearsActive {
                            Capsule().fill(tint)
                        }
                    }
            } else {
                button.buttonStyle(.borderedProminent)
            }
        }
        .controlSize(.large)
        .tint(tint)
        .keyboardShortcut(busy ? nil : .defaultAction)
        .disabled(state == .incomplete)
        .allowsHitTesting(!busy)
        .macHoverHighlight(Capsule(), color: actionForeground, selected: busy)
        .padding(.horizontal, 20)
    }

    private var button: some View {
        Button(action: submit) {
            HStack(spacing: 8) {
                if busy {
                    MacButtonProgress()
                }
                Text(busy ? "Logging in…" : "Log in")
            }
            .foregroundStyle(labelColor)
            .frame(maxWidth: .infinity)
        }
    }

    private func submit() {
        guard state == .ready else { return }
        action()
    }
}

enum MacLoginSubmissionState {
    case incomplete, ready, busy

    init(email: String, password: String, busy: Bool) {
        if busy {
            self = .busy
        } else if email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty {
            self = .incomplete
        } else {
            self = .ready
        }
    }
}

private struct MacLoginError: View {
    let message: String

    init(_ message: String) { self.message = message }

    var body: some View {
        Text(message)
            .font(.callout)
            .foregroundStyle(.red)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Align with the field text inside the grouped form.
            .padding(.horizontal, 30)
    }
}
#endif

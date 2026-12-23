import AppKit
import Symbols

// MARK: - Motion

/// Small, consistent animations. Everything here honours Reduce Motion.
@MainActor
enum GlassMotion {
    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// View-backed layers do not animate implicitly, so colour changes go through here.
    static func animate(_ layer: CALayer?, backgroundColor: CGColor, duration: CFTimeInterval = 0.18) {
        guard let layer else { return }
        if !reduceMotion, let from = layer.presentation()?.backgroundColor ?? layer.backgroundColor, from != backgroundColor {
            let animation = CABasicAnimation(keyPath: "backgroundColor")
            animation.fromValue = from
            animation.toValue = backgroundColor
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(animation, forKey: "backgroundColor")
        }
        layer.backgroundColor = backgroundColor
    }

    /// Quick scale "pop" around the view's centre.
    static func pop(_ view: NSView, scale: CGFloat = 1.08) {
        guard !reduceMotion, let layer = view.layer, layer.bounds.width > 0 else { return }
        let center = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
        func scaled(_ factor: CGFloat) -> NSValue {
            var transform = CATransform3DMakeTranslation(center.x, center.y, 0)
            transform = CATransform3DScale(transform, factor, factor, 1)
            transform = CATransform3DTranslate(transform, -center.x, -center.y, 0)
            return NSValue(caTransform3D: transform)
        }
        let animation = CAKeyframeAnimation(keyPath: "transform")
        animation.values = [scaled(1), scaled(scale), scaled(0.98), scaled(1)]
        animation.keyTimes = [0, 0.35, 0.7, 1]
        animation.duration = 0.32
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: "pop")
    }

    static func bounce(_ imageView: NSImageView?) {
        guard let imageView, !reduceMotion else { return }
        imageView.addSymbolEffect(.bounce, options: .nonRepeating)
    }

    /// Fades a view on Core Animation. AppKit's `animator().alphaValue` is stepped on
    /// the main thread once per frame; this hands the whole fade to the render server.
    /// Inside an animation group it borrows the group's duration and curve.
    static func fade(
        _ view: NSView,
        from start: CGFloat? = nil,
        to alpha: CGFloat,
        duration: CFTimeInterval? = nil,
        timing: CAMediaTimingFunction? = nil
    ) {
        let context = NSAnimationContext.current
        let length = duration ?? context.duration
        view.wantsLayer = true
        let from = start.map(Float.init) ?? view.layer?.presentation()?.opacity ?? Float(view.alphaValue)
        // Set the final value with implicit animation off, so AppKit does not also step it.
        NSAnimationContext.runAnimationGroup { inner in
            inner.duration = 0
            inner.allowsImplicitAnimation = false
            view.alphaValue = alpha
        }
        guard let layer = view.layer, length > 0, from != Float(alpha) else {
            view.layer?.removeAnimation(forKey: "fade")
            return
        }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = Float(alpha)
        animation.duration = length
        animation.timingFunction = timing ?? context.timingFunction ?? CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(animation, forKey: "fade")
    }

    private static var pageGeneration = 0
    private static let pageKeys = ["page.fade", "page.move"]

    /// Swaps two pages that share a frame. The old page fades and settles back,
    /// the new one rises in, and `stagger` views follow it a beat apart. Runs on
    /// Core Animation only, so nothing is laid out again while it plays.
    static func transition(from outgoing: NSView, to incoming: NSView, stagger: [NSView], animated: Bool) {
        pageGeneration += 1
        let generation = pageGeneration
        for view in [outgoing, incoming] + stagger {
            pageKeys.forEach { view.layer?.removeAnimation(forKey: $0) }
        }
        incoming.isHidden = false
        incoming.alphaValue = 1
        guard animated, let outLayer = outgoing.layer, let inLayer = incoming.layer else {
            outgoing.isHidden = true
            outgoing.alphaValue = 1
            return
        }

        let reduced = reduceMotion
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                guard generation == pageGeneration else { return }
                outgoing.isHidden = true
                outgoing.alphaValue = 1
            }
        }
        let fadeOut = CABasicAnimation(keyPath: "opacity")
        fadeOut.fromValue = outLayer.presentation()?.opacity ?? 1
        fadeOut.toValue = 0
        fadeOut.duration = reduced ? 0.12 : 0.16
        fadeOut.timingFunction = CAMediaTimingFunction(name: .easeIn)
        outLayer.add(fadeOut, forKey: "page.fade")
        outgoing.alphaValue = 0
        if !reduced {
            let settle = CABasicAnimation(keyPath: "transform")
            settle.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            settle.toValue = NSValue(caTransform3D: scaled(outLayer, 0.985))
            settle.duration = 0.16
            settle.timingFunction = CAMediaTimingFunction(name: .easeIn)
            outLayer.add(settle, forKey: "page.move")
        }
        CATransaction.commit()

        let fadeIn = CABasicAnimation(keyPath: "opacity")
        fadeIn.fromValue = 0
        fadeIn.toValue = 1
        fadeIn.duration = reduced ? 0.18 : 0.26
        fadeIn.timingFunction = CAMediaTimingFunction(name: .easeOut)
        inLayer.add(fadeIn, forKey: "page.fade")
        guard !reduced else { return }

        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = -12
        rise.toValue = 0
        rise.duration = 0.42
        rise.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
        inLayer.add(rise, forKey: "page.move")

        for (index, view) in stagger.enumerated() {
            view.wantsLayer = true
            guard let layer = view.layer else { continue }
            let begin = layer.convertTime(CACurrentMediaTime(), from: nil) + 0.05 + 0.035 * Double(index)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.3
            fade.beginTime = begin
            fade.fillMode = .backwards
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: "page.fade")
            let lift = CABasicAnimation(keyPath: "transform.translation.y")
            lift.fromValue = -8
            lift.toValue = 0
            lift.duration = 0.4
            lift.beginTime = begin
            lift.fillMode = .backwards
            lift.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            layer.add(lift, forKey: "page.move")
        }
    }

    /// Scale about the centre of a layer whose anchor is its corner, as AppKit's are.
    private static func scaled(_ layer: CALayer, _ factor: CGFloat) -> CATransform3D {
        let center = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
        var transform = CATransform3DMakeTranslation(center.x, center.y, 0)
        transform = CATransform3DScale(transform, factor, factor, 1)
        return CATransform3DTranslate(transform, -center.x, -center.y, 0)
    }

    /// Staggered fade-and-rise used when the window first appears.
    static func reveal(_ views: [NSView], delayStep: TimeInterval = 0.05) {
        guard !reduceMotion else { return }
        // One pass of Core Animation with staggered begin times, rather than a timer
        // per view and an AppKit alpha animation stepped on the main thread.
        for (index, view) in views.enumerated() {
            view.wantsLayer = true
            guard let layer = view.layer else { continue }
            let begin = layer.convertTime(CACurrentMediaTime(), from: nil) + delayStep * Double(index)
            let rise = CABasicAnimation(keyPath: "transform.translation.y")
            rise.fromValue = -10
            rise.toValue = 0
            rise.duration = 0.45
            rise.beginTime = begin
            rise.fillMode = .backwards
            rise.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            layer.add(rise, forKey: "reveal")
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.4
            fade.beginTime = begin
            fade.fillMode = .backwards
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(fade, forKey: "reveal.fade")
        }
    }
}

// MARK: - Tokens

enum GlassMetrics {
    static let contentInset: CGFloat = 24
    static let columnSpacing: CGFloat = 16
}

@MainActor
enum GlassFont {
    static let groupTitle = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let body = NSFont.systemFont(ofSize: 13, weight: .regular)
    static let caption = NSFont.systemFont(ofSize: 11, weight: .regular)
    static let sidebarHeader = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let value = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
}

enum GlassColor {
    static let stroke = dynamic(dark: .white.withAlphaComponent(0.08), light: .black.withAlphaComponent(0.06))
    static let hover = dynamic(dark: .white.withAlphaComponent(0.06), light: .black.withAlphaComponent(0.04))
    static let selection = dynamic(dark: .white.withAlphaComponent(0.12), light: .black.withAlphaComponent(0.07))
    static let separator = dynamic(dark: .white.withAlphaComponent(0.07), light: .black.withAlphaComponent(0.07))

    private static func dynamic(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.isDark ? dark : light
        }
    }
}

extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}

// MARK: - Labels and symbols

@MainActor
enum GlassLabel {
    static func make(
        _ text: String,
        font: NSFont = GlassFont.body,
        color: NSColor = .labelColor
    ) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    static func sidebarHeader(_ text: String) -> NSTextField {
        make(text, font: GlassFont.sidebarHeader, color: .tertiaryLabelColor)
    }
}

@MainActor
enum GlassSymbol {
    static func image(_ name: String, size: CGFloat = 13, weight: NSFont.Weight = .regular) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }

    static func view(_ name: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, tint: NSColor = .secondaryLabelColor) -> NSImageView {
        let view = NSImageView()
        view.image = image(name, size: size, weight: weight)
        view.contentTintColor = tint
        view.imageScaling = .scaleNone
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentHuggingPriority(.required, for: .horizontal)
        return view
    }
}

// MARK: - Surfaces

/// A view whose layer colours follow the current light/dark appearance.
class AppearanceLayerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        super.updateLayer()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            applyLayerColors()
        }
    }

    func applyLayerColors() {}
}

final class SeparatorLine: AppearanceLayerView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        heightAnchor.constraint(equalToConstant: 1).isActive = true
    }

    override func applyLayerColors() {
        layer?.backgroundColor = GlassColor.separator.cgColor
    }
}

// MARK: - Buttons

final class HandCursorButton: NSButton {
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

@MainActor
enum GlassButton {
    /// Borderless symbol button, as used in sidebars and toolbars.
    static func icon(_ symbol: String, help: String, target: AnyObject?, action: Selector?) -> NSButton {
        let button = HandCursorButton(
            image: GlassSymbol.image(symbol, size: 12, weight: .medium) ?? NSImage(),
            target: target,
            action: action
        )
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = help
        button.setAccessibilityLabel(help)
        button.widthAnchor.constraint(equalToConstant: 22).isActive = true
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return button
    }

    static func push(_ title: String, target: AnyObject?, action: Selector?, isDefault: Bool = false, isCancel: Bool = false) -> NSButton {
        let button = HandCursorButton(title: title, target: target, action: action)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.bezelStyle = .push
        button.controlSize = .large
        if isDefault {
            button.keyEquivalent = "\r"
        }
        if isCancel {
            button.keyEquivalent = "\u{1b}"
        }
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 84).isActive = true
        return button
    }
}

// MARK: - Sheets

/// Shared layout for the small modal sheets: a centred icon badge, title and
/// message, an optional full-width body, and equal-width buttons.
@MainActor
enum GlassSheet {
    static func makeView(
        width: CGFloat,
        symbol: String? = nil,
        symbolTint: NSColor = .controlAccentColor,
        title: String,
        message: String?,
        body: NSView? = nil,
        buttons: [NSButton]
    ) -> NSView {
        let root = SheetRootView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        let contentWidth = width - 2 * GlassMetrics.contentInset

        var stackViews: [NSView] = []
        if let symbol {
            let badge = SheetBadge(symbol: symbol, tint: symbolTint)
            root.badge = badge
            stackViews.append(badge)
        }

        let titleLabel = GlassLabel.make(title, font: .systemFont(ofSize: 15, weight: .semibold))
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingMiddle
        stackViews.append(titleLabel)

        if let message {
            let label = NSTextField(wrappingLabelWithString: message)
            label.font = GlassFont.body
            label.textColor = .secondaryLabelColor
            label.alignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            label.preferredMaxLayoutWidth = contentWidth
            stackViews.append(label)
        }
        if let body {
            stackViews.append(body)
        }

        let buttonRow = NSStackView(views: buttons)
        buttonRow.orientation = .horizontal
        buttonRow.distribution = .fillEqually
        buttonRow.spacing = 10
        buttonRow.translatesAutoresizingMaskIntoConstraints = false
        stackViews.append(buttonRow)

        let stack = NSStackView(views: stackViews)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 16
        if root.badge != nil {
            stack.setCustomSpacing(12, after: stackViews[0])
        }
        stack.setCustomSpacing(6, after: titleLabel)
        stack.setCustomSpacing(22, after: stackViews[stackViews.count - 2])
        root.addSubview(stack)
        root.revealViews = stackViews

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: width),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: GlassMetrics.contentInset),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -GlassMetrics.contentInset),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: GlassMetrics.contentInset),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            buttonRow.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            buttonRow.trailingAnchor.constraint(equalTo: stack.trailingAnchor)
        ])
        if let body {
            body.leadingAnchor.constraint(equalTo: stack.leadingAnchor).isActive = true
            body.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
        }
        return root
    }

    static func textField(value: String, placeholder: String) -> NSTextField {
        let field = NSTextField(string: value)
        field.placeholderString = placeholder
        field.bezelStyle = .roundedBezel
        field.controlSize = .large
        field.font = GlassFont.body
        field.translatesAutoresizingMaskIntoConstraints = false
        return field
    }
}

/// Sheet background that plays a short entrance once it lands in a window.
final class SheetRootView: NSVisualEffectView {
    var badge: SheetBadge?
    var revealViews: [NSView] = []
    private var didReveal = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .sheet
        blendingMode = .behindWindow
        state = .active
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !didReveal else { return }
        didReveal = true
        GlassMotion.reveal(revealViews, delayStep: 0.035)
        if let badge {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                GlassMotion.pop(badge, scale: 1.12)
                GlassMotion.bounce(badge.imageView)
            }
        }
    }
}

/// Round tinted badge holding a sheet's symbol.
final class SheetBadge: AppearanceLayerView {
    let imageView: NSImageView
    private let tint: NSColor
    private static let diameter: CGFloat = 52

    init(symbol: String, tint: NSColor) {
        self.tint = tint
        imageView = GlassSymbol.view(symbol, size: 22, weight: .semibold, tint: tint)
        super.init(frame: .zero)
        addSubview(imageView)
        layer?.cornerRadius = Self.diameter / 2
        layer?.borderWidth = 1
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.diameter),
            heightAnchor.constraint(equalToConstant: Self.diameter),
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func applyLayerColors() {
        layer?.backgroundColor = tint.withAlphaComponent(0.16).cgColor
        layer?.borderColor = tint.withAlphaComponent(0.28).cgColor
    }
}

// MARK: - Dismiss a sheet by clicking the window around it

/// Closes a sheet when the click lands on the parent window, outside the sheet.
/// Clicks inside the sheet are left alone.
final class OutsideClickDismisser: @unchecked Sendable {
    private weak var controller: NSViewController?
    private var monitor: Any?

    func start(_ controller: NSViewController) {
        stop()
        self.controller = controller
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown], handler: Self.handler(self))
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        controller = nil
    }

    private static func handler(_ dismisser: OutsideClickDismisser) -> (NSEvent) -> NSEvent? {
        { [weak dismisser] event in
            guard let dismisser else { return event }
            // The monitor callback is not MainActor-isolated, but it always runs
            // on the main thread. The box keeps the non-Sendable event on that hop.
            let box = EventBox(event: event)
            let dismiss = MainActor.assumeIsolated {
                dismisser.shouldDismiss(box.event)
            }
            guard dismiss else { return event }
            MainActor.assumeIsolated {
                dismisser.performDismiss()
            }
            return nil
        }
    }

    @MainActor
    private func shouldDismiss(_ event: NSEvent) -> Bool {
        guard let controller, let sheetWindow = controller.view.window else { return false }
        if event.window === sheetWindow { return false }
        return event.window === sheetWindow.sheetParent
    }

    @MainActor
    private func performDismiss() {
        guard let controller else { return }
        stop()
        controller.dismiss(nil)
    }
}

private struct EventBox: @unchecked Sendable {
    let event: NSEvent
}

// MARK: - Layout helper

@MainActor
func pin(_ view: NSView, to container: NSView, inset: CGFloat = 0) {
    NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: inset),
        view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -inset),
        view.topAnchor.constraint(equalTo: container.topAnchor, constant: inset),
        view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -inset)
    ])
}

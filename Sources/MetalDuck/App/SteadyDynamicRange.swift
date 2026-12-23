import AppKit

/// Keeps the display's brightness range where Liquid Glass puts it, for as long as MetalDuck is open.
///
/// Glass draws highlights a little brighter than white, so macOS keeps 1.2× of headroom while any
/// is on screen. In full screen the last of it disappears, and about 15 seconds into a film macOS
/// takes the headroom away over four seconds; when a glass control shows again, it brings it back
/// just as slowly. While the range moves, the window server hardly composites: the picture
/// dropped from 120 to 1-2 frames a second. One pixel per screen, on every desktop and too faint
/// to see, asks for the same 1.2×, so the range never has to move.
@MainActor
final class SteadyDynamicRange {
    private var windows: [NSWindow] = []
    private var observer: NSObjectProtocol?

    /// Does nothing before macOS 26, which has no glass.
    func start() {
        guard #available(macOS 26.0, *), observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.coverScreens() }
        }
        coverScreens()
    }

    private func coverScreens() {
        guard #available(macOS 26.0, *) else { return }
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens
            .filter { $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1 }
            .map(Self.makePixel)
        windows.forEach { $0.orderFrontRegardless() }
    }

    @available(macOS 26.0, *)
    private static func makePixel(on screen: NSScreen) -> NSWindow {
        let window = PixelPanel(
            contentRect: NSRect(x: screen.frame.minX, y: screen.frame.minY, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.sharingType = .none
        // Above the scaled picture, or it would be covered and not count.
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.setAccessibilityElement(false)

        let headroom: Float = 1.2
        let pixel = CALayer()
        pixel.backgroundColor = CGColor(
            headroom: headroom, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
            red: CGFloat(headroom), green: CGFloat(headroom), blue: CGFloat(headroom), alpha: 1
        )
        pixel.preferredDynamicRange = .high
        pixel.contentsHeadroom = CGFloat(headroom)
        pixel.opacity = 0.02
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        view.layer = pixel
        view.wantsLayer = true
        window.contentView = view
        return window
    }
}

private final class PixelPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

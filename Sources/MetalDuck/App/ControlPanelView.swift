import AppKit
import SwiftUI

enum CaptureModeChoice: Int, CaseIterable {
    case automatic
    case window
    case display

    var title: String {
        switch self {
        case .automatic: return "Auto"
        case .window: return "Window"
        case .display: return "Display"
        }
    }
}

@MainActor
protocol ControlPanelViewDelegate: AnyObject {
    func controlPanelDidPressStart(_ panel: ControlPanelView)
    func controlPanelDidPressStop(_ panel: ControlPanelView)
    func controlPanelDidRequestRefreshSources(_ panel: ControlPanelView)

    func controlPanel(_ panel: ControlPanelView, didSelectCaptureMode mode: CaptureModeChoice)
    func controlPanel(_ panel: ControlPanelView, didSelectCaptureSourceAt index: Int)

    func controlPanel(_ panel: ControlPanelView, didToggleCursor visible: Bool)
    func controlPanel(_ panel: ControlPanelView, didChangeCaptureFPS fps: Int)
    func controlPanel(_ panel: ControlPanelView, didChangeQueueDepth depth: Int)

    func controlPanel(_ panel: ControlPanelView, didChangeUpscalingAlgorithm algorithm: UpscalingAlgorithm)
    func controlPanel(_ panel: ControlPanelView, didChangeOutputScale scale: Float)
    func controlPanel(_ panel: ControlPanelView, didToggleMatchOutputResolution enabled: Bool)
    func controlPanel(_ panel: ControlPanelView, didChangeSamplingMode mode: SamplingMode)
    func controlPanel(_ panel: ControlPanelView, didChangeSharpness value: Float)

    func controlPanel(_ panel: ControlPanelView, didToggleDynamicResolution enabled: Bool)
    func controlPanel(_ panel: ControlPanelView, didChangeDynamicMinimum value: Float)
    func controlPanel(_ panel: ControlPanelView, didChangeDynamicMaximum value: Float)
    func controlPanel(_ panel: ControlPanelView, didToggleFrameGeneration enabled: Bool)
    func controlPanel(_ panel: ControlPanelView, didChangeFrameGenerationMode mode: FrameGenerationMode)
    func controlPanel(_ panel: ControlPanelView, didChangeArtifactGuard value: ArtifactGuard)
    func controlPanel(_ panel: ControlPanelView, didChangeFrameGenerationEngine engine: FrameGenerationEngineKind)
    func controlPanel(_ panel: ControlPanelView, didChangeLosslessPerformance performance: Bool)
    func controlPanel(_ panel: ControlPanelView, didChangeLosslessFlowScale value: Float)
    func controlPanel(_ panel: ControlPanelView, didToggleHUD visible: Bool)
    func controlPanel(_ panel: ControlPanelView, didChangeShortcut shortcut: ShortcutSettings)

    func controlPanel(_ panel: ControlPanelView, didSelectProfile id: UUID)
    func controlPanelDidRequestAddProfile(_ panel: ControlPanelView)
    func controlPanel(_ panel: ControlPanelView, didRequestRenameProfile id: UUID)
    func controlPanel(_ panel: ControlPanelView, didRequestDuplicateProfile id: UUID)
    func controlPanel(_ panel: ControlPanelView, didRequestDeleteProfile id: UUID)
}

/// The main window's content. The app talks to it in the terms below; what it looks like is
/// SwiftUI, in `Panel/`.
@MainActor
final class ControlPanelView: NSView {
    /// Every page is this size, so the window never moves under the pointer.
    static let contentSize = NSSize(width: 1180, height: 686)

    weak var delegate: ControlPanelViewDelegate?
    private let model = PanelModel()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        model.send = { [weak self] change in
            guard let self, let delegate = self.delegate else { return }
            change(delegate, self)
        }
        let host = NSHostingView(rootView: PanelRoot(model: model))
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        pin(host, to: self)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.contentSize.width),
            heightAnchor.constraint(equalToConstant: Self.contentSize.height)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var page: PanelModel.Page { model.page }

    func showControls() {
        if model.page != .controls { model.show(.controls) }
    }

    #if DEBUG
    func showForTesting(_ page: PanelModel.Page) { model.show(page) }
    #endif

    func apply(settings: RenderSettings, capture: CaptureConfiguration) {
        withAnimation(PanelMotion.isStill ? nil : .smooth(duration: 0.3)) {
            model.captureRate = Double(capture.framesPerSecond)
            model.queueDepth = Double(capture.queueDepth)
            model.showsCursor = capture.showsCursor

            model.multiplier = settings.frameGenerationEnabled ? settings.frameGenerationMode.multiplier : 1
            model.artifactGuard = settings.artifactGuard
            model.engine = settings.frameGenerationEngine
            model.losslessPerformance = settings.losslessPerformance
            model.losslessFlowScale = Double(settings.losslessFlowScale)

            model.upscaler = settings.upscalingAlgorithm
            model.fitsOutput = settings.matchOutputResolution
            model.sampling = settings.samplingMode
            model.scaleFactor = Double(settings.outputScale)
            model.sharpness = Double(settings.sharpness)
            model.dynamicResolution = settings.dynamicResolutionEnabled
            model.dynamicMinimum = Double(settings.dynamicScaleMinimum)
            model.dynamicMaximum = Double(settings.dynamicScaleMaximum)
        }
    }

    func setCaptureMode(_ mode: CaptureModeChoice) {
        model.mode = mode
    }

    func setCaptureSourceTitles(_ titles: [String], selectedIndex: Int?) {
        model.sources = titles
        model.sourceIndex = selectedIndex.flatMap { titles.indices.contains($0) ? $0 : nil } ?? (titles.isEmpty ? nil : 0)
    }

    func setProfiles(_ profiles: [Profile], activeId: UUID) {
        model.profiles = profiles
        model.activeProfileID = activeId
    }

    func setHUDVisible(_ visible: Bool) {
        model.showsStats = visible
    }

    func setShortcut(_ shortcut: ShortcutSettings) {
        model.shortcut = shortcut
    }

    func setRunning(_ running: Bool) {
        guard running != model.isRunning else { return }
        withAnimation(PanelMotion.isStill ? nil : .smooth(duration: 0.4)) {
            model.isRunning = running
            model.stats = nil
        }
    }

    /// Shows or hides the Screen Recording buttons (Open Settings…, Relaunch).
    func setScreenRecordingNeeded(_ needed: Bool) {
        model.needsScreenRecording = needed
    }

    func setStatus(_ message: String, isError: Bool = false) {
        guard message != model.status || isError != model.statusIsError else { return }
        model.status = message
        model.statusIsError = isError
    }

    func setStats(_ stats: RendererStats) {
        model.stats = stats
    }
}

import AppKit
import Observation
import SwiftUI

/// What the main window shows. `ControlPanelView` writes the app's values here; the user's
/// changes go out through `send`, so a value the app sets never echoes back to it.
@MainActor
@Observable
final class PanelModel {
    enum Page { case controls, monitor, guide, settings }

    var page = Page.controls

    // Profiles
    var profiles: [Profile] = []
    var activeProfileID: UUID?

    // Source
    var mode = CaptureModeChoice.automatic
    var sources: [String] = []
    var sourceIndex: Int?
    var showsCursor = false
    var captureRate = 30.0
    var queueDepth = 5.0

    // Frame generation
    /// 1 is off.
    var multiplier = 1
    var artifactGuard = ArtifactGuard.balanced
    var engine = FrameGenerationEngineKind.metalDuck
    var losslessPerformance = false
    var losslessFlowScale = 1.0
    var losslessFileSize: Int?

    // Scaling
    var upscaler = UpscalingAlgorithm.metalFXSpatial
    var fitsOutput = true
    var sampling = SamplingMode.linear
    var scaleFactor = 1.0
    var sharpness = 0.0
    var dynamicResolution = false
    var dynamicMinimum = 0.75
    var dynamicMaximum = 1.0

    // Session
    var showsStats = true
    var isRunning = false
    var stats: RendererStats?
    var status = ""
    var statusIsError = false
    var needsScreenRecording = false
    var shortcut = ShortcutSettings()

    /// Hands the user's change to the app. Set by `ControlPanelView`.
    @ObservationIgnored var send: ((ControlPanelViewDelegate, ControlPanelView) -> Void) -> Void = { _ in }

    var outputRate: Int { Int(captureRate) * multiplier }

    var sourceTitle: String {
        if mode == .automatic { return "Front window" }
        guard let sourceIndex, sources.indices.contains(sourceIndex) else { return "No source" }
        return sources[sourceIndex]
    }

    /// Progress and problems are worth a line; "Sharpness: 0.30" is already on the slider.
    var notice: String? {
        if needsScreenRecording { return "MetalDuck needs Screen Recording. Turned it on already? Relaunch to use it." }
        if statusIsError { return status }
        return status.contains("…") || status.contains("...") || status.hasPrefix("Set a stop") ? status : nil
    }

    func show(_ page: Page) {
        withAnimation(PanelMotion.isStill ? nil : .spring(duration: 0.4, bounce: 0.2)) {
            self.page = self.page == page ? .controls : page
        }
    }

    /// A binding that stores the value and tells the app.
    func binding<Value>(
        _ path: ReferenceWritableKeyPath<PanelModel, Value>,
        _ change: @escaping (ControlPanelViewDelegate, ControlPanelView, Value) -> Void
    ) -> Binding<Value> {
        Binding(get: { self[keyPath: path] }, set: { new in
            self[keyPath: path] = new
            self.send { change($0, $1, new) }
        })
    }
}

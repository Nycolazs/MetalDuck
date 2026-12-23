import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Every setting, in view at once.
struct ControlsPage: View {
    let model: PanelModel

    var body: some View {
        VStack(spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                source.reveal(0)
                generation.reveal(1)
                scaling.reveal(2)
            }
            .fixedSize(horizontal: false, vertical: true)
            if isLossless { LosslessStrip(model: model).transition(.opacity) }
            dynamicResolution.reveal(3)
        }
        .animation(PanelMotion.isStill ? nil : .smooth(duration: 0.3), value: isLossless)
    }

    private var isLossless: Bool { model.engine == .lossless }

    private func column(_ title: String, _ symbol: String, spacing: Double, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: isLossless ? 13 : spacing) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(Tone.text(0.7)).frame(width: 18)
                Text(title).font(.system(size: 15, weight: .semibold))
            }
            .padding(.bottom, 3)
            content()
        }
        .padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).panel()
    }

    private var source: some View {
        column("Source", "macwindow", spacing: 28) {
            Segmented(items: CaptureModeChoice.allCases.map { ($0, $0.title) }, selection: model.mode) { mode in
                model.mode = mode
                model.send { $0.controlPanel($1, didSelectCaptureMode: mode) }
            }
            .help("Capture a window, a whole display, or let MetalDuck pick.")
            HStack(spacing: 8) {
                GlassMenu(
                    label: "Source",
                    titles: model.sources,
                    selection: model.sourceIndex,
                    placeholder: model.mode == .display ? "No displays found" : "No windows found",
                    fillsWidth: true
                ) { index in
                    model.sourceIndex = index
                    model.send { $0.controlPanel($1, didSelectCaptureSourceAt: index) }
                }
                .disabled(model.mode == .automatic || model.sources.isEmpty)
                RoundButton(symbol: "arrow.clockwise", label: "Refresh windows and displays", diameter: 34) {
                    model.send { $0.controlPanelDidRequestRefreshSources($1) }
                }
            }
            SettingLine(title: "Show cursor") {
                SettingToggle(label: "Show cursor", isOn: model.binding(\.showsCursor) { $0.controlPanel($1, didToggleCursor: $2) })
            }
            SettingSlider(
                title: "Capture rate", help: "The most frames kept a second. Match the source.",
                value: model.binding(\.captureRate) { $0.controlPanel($1, didChangeCaptureFPS: Int($2)) },
                range: 15...120, step: 1, text: "\(Int(model.captureRate)) fps"
            )
            SettingSlider(
                title: "Queue depth", help: "Buffered frames. Higher is steadier, lower has less delay.",
                value: model.binding(\.queueDepth) { $0.controlPanel($1, didChangeQueueDepth: Int($2)) },
                range: 1...8, step: 1, text: "\(Int(model.queueDepth))"
            )
        }
    }

    private var generation: some View {
        column("Frame generation", "sparkles", spacing: 32) {
            Segmented(
                items: [(1, "Off")] + FrameGenerationMode.allCases.map { ($0.multiplier, $0.title) },
                selection: model.multiplier, isLarge: true, tint: model.multiplier > 1 ? .built : .plain
            ) { multiplier in
                model.multiplier = multiplier
                if let mode = FrameGenerationMode.allCases.first(where: { $0.multiplier == multiplier }) {
                    model.send { $0.controlPanel($1, didChangeFrameGenerationMode: mode) }
                } else {
                    model.send { $0.controlPanel($1, didToggleFrameGeneration: false) }
                }
            }
            .help("2×, 3× and 4× mean that many shown frames for every captured one.")
            Text(model.multiplier == 1
                ? "Shows the source as it is"
                : "\(Int(model.captureRate)) × \(model.multiplier) = \(model.outputRate) frames a second")
                .font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Tone.text(0.72))
                .frame(maxWidth: .infinity).padding(.bottom, 4)
            stacked("Artifact guard") {
                Segmented(items: ArtifactGuard.allCases.map { ($0, $0.rawValue) }, selection: model.artifactGuard) { value in
                    model.artifactGuard = value
                    model.send { $0.controlPanel($1, didChangeArtifactGuard: value) }
                }
            }
            .opacity(model.multiplier == 1 ? 0.4 : 1).disabled(model.multiplier == 1)
            .help("Keeps large and fast things whole in the frames in between. Strong also stays closer to the real frames in the hardest scenes: cleaner, a little less smooth there. Off uses optical flow alone.")
            stacked("Engine") {
                Segmented(items: FrameGenerationEngineKind.allCases.map { ($0, $0.rawValue) }, selection: model.engine) { engine in
                    model.engine = engine
                    model.send { $0.controlPanel($1, didChangeFrameGenerationEngine: engine) }
                }
            }
            .padding(.top, 5)
            .help("MetalDuck's own engine, or Lossless Scaling's shaders from your own Lossless.dll.")
        }
    }

    private func stacked(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13)).foregroundStyle(Tone.text(0.9))
            content()
        }
    }

    private var scaling: some View {
        // MetalFX Spatial first: it is the default.
        let upscalers: [UpscalingAlgorithm] = [.metalFXSpatial, .metalFXTemporal, .nativeLinear]
        return column("Scaling", "arrow.up.left.and.arrow.down.right", spacing: 28) {
            SettingLine(title: "Upscaler", help: "MetalFX Spatial is sharper; Native Linear is cheaper.") {
                GlassMenu(label: "Upscaler", titles: upscalers.map(\.rawValue), selection: upscalers.firstIndex(of: model.upscaler)) { index in
                    model.upscaler = upscalers[index]
                    model.send { $0.controlPanel($1, didChangeUpscalingAlgorithm: upscalers[index]) }
                }
            }
            SettingLine(title: "Fit to output", help: "Fill the output first, then apply the factor.") {
                SettingToggle(label: "Fit to output", isOn: model.binding(\.fitsOutput) { $0.controlPanel($1, didToggleMatchOutputResolution: $2) })
            }
            SettingLine(title: "Sampling", help: "Filter used for native resampling.") {
                Segmented(items: SamplingMode.allCases.map { ($0, $0.rawValue) }, selection: model.sampling) { mode in
                    model.sampling = mode
                    model.send { $0.controlPanel($1, didChangeSamplingMode: mode) }
                }
                .fixedSize()
            }
            SettingSlider(
                title: "Scale factor",
                value: model.binding(\.scaleFactor) { $0.controlPanel($1, didChangeOutputScale: Float($2)) },
                range: 0.75...3, text: String(format: "%.2f×", model.scaleFactor)
            )
            SettingSlider(
                title: "Sharpness", help: "Sharpening after the resize.",
                value: model.binding(\.sharpness) { $0.controlPanel($1, didChangeSharpness: Float($2)) },
                range: 0...1, text: String(format: "%.2f", model.sharpness)
            )
        }
    }

    private var dynamicResolution: some View {
        HStack(spacing: 28) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Dynamic resolution").font(.system(size: 14, weight: .semibold))
                    Text("Lowers the scale when frames run late").font(.system(size: 12)).foregroundStyle(Tone.text(0.68))
                }
                .fixedSize()
                SettingToggle(label: "Dynamic resolution", isOn: model.binding(\.dynamicResolution) { $0.controlPanel($1, didToggleDynamicResolution: $2) })
            }
            // Minimum never passes maximum: moving one takes the other along.
            SettingSlider(
                title: "Minimum",
                value: Binding(get: { model.dynamicMinimum }, set: { value in
                    model.dynamicMinimum = value
                    model.dynamicMaximum = max(model.dynamicMaximum, value)
                    model.send { $0.controlPanel($1, didChangeDynamicMinimum: Float(value)) }
                }),
                range: 0.5...1, text: String(format: "%.2f", model.dynamicMinimum), isEnabled: model.dynamicResolution
            )
            SettingSlider(
                title: "Maximum",
                value: Binding(get: { model.dynamicMaximum }, set: { value in
                    model.dynamicMaximum = value
                    model.dynamicMinimum = min(model.dynamicMinimum, value)
                    model.send { $0.controlPanel($1, didChangeDynamicMaximum: Float(value)) }
                }),
                range: 0.6...1.25, text: String(format: "%.2f", model.dynamicMaximum), isEnabled: model.dynamicResolution
            )
        }
        .padding(.horizontal, 20).padding(.vertical, isLossless ? 12 : 20).panel()
    }
}

// MARK: - Lossless FG

/// What Lossless FG needs: the user's own Lossless.dll, and its two settings.
private struct LosslessStrip: View {
    let model: PanelModel
    @State private var copied = false
    @State private var alert: (title: String, message: String)?

    var body: some View {
        HStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Lossless.dll").font(.system(size: 14, weight: .semibold))
                Text(fileStatus).font(.system(size: 12)).foregroundStyle(model.losslessFileSize == nil ? Tone.warning : Tone.text(0.68))
            }
            .fixedSize()
            HStack(spacing: 8) {
                PillButton(title: "Open Steam", action: openSteam)
                    .help("Opens the Steam console and copies the download command. MetalDuck imports the file when you come back.")
                PillButton(title: copied ? "Copied" : "Copy command", action: copyCommand)
                    .help("Paste this in the Steam console: \(LosslessScalingLibrary.downloadCommand)")
                PillButton(title: "Import…", action: importFile).help("Choose a Lossless.dll you already have.")
            }
            Segmented(items: [(false, "Quality"), (true, "Performance")], selection: model.losslessPerformance) { performance in
                model.losslessPerformance = performance
                model.send { $0.controlPanel($1, didChangeLosslessPerformance: performance) }
            }
            .frame(width: 210)
            .help("Performance uses half of LSFG's feature channels: faster, a little softer.")
            SettingSlider(
                title: "Flow scale", help: "Resolution of the motion search. Lower is faster; 100% follows motion most closely.",
                value: model.binding(\.losslessFlowScale) { $0.controlPanel($1, didChangeLosslessFlowScale: Float($2)) },
                range: 0.25...1, text: "\(Int((model.losslessFlowScale * 100).rounded()))%"
            )
        }
        .padding(.horizontal, 20).padding(.vertical, 12).panel()
        .onAppear(perform: refresh)
        // Coming back from Steam: the download may be there now.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .alert(alert?.title ?? "", isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
            Button("OK") {}
        } message: { Text(alert?.message ?? "") }
    }

    private var fileStatus: String {
        guard let size = model.losslessFileSize else { return "Not found" }
        return "Imported, " + ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    private func refresh() {
        let hadFile = LosslessScalingLibrary.installedSize != nil
        LosslessScalingLibrary.importFromSteamIfNeeded()
        model.losslessFileSize = LosslessScalingLibrary.installedSize
        if !hadFile, model.losslessFileSize != nil { engineReady() }
    }

    /// Choosing the engine again builds it from the file that just arrived.
    private func engineReady() {
        guard model.engine == .lossless else { return }
        model.send { $0.controlPanel($1, didChangeFrameGenerationEngine: .lossless) }
    }

    private func copyCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(LosslessScalingLibrary.downloadCommand, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    private func openSteam() {
        copyCommand()
        if !LosslessScalingLibrary.openSteamConsole() {
            alert = ("Steam is not installed", "Install Steam, sign in, then try again. The command \(LosslessScalingLibrary.downloadCommand) is on the clipboard.")
        }
    }

    private func importFile() {
        guard let window = NSApplication.shared.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose Lossless.dll from your Lossless Scaling download."
        panel.prompt = "Import"
        panel.canChooseDirectories = false
        if let dll = UTType(filenameExtension: "dll") { panel.allowedContentTypes = [dll] }
        if let folder = LosslessScalingLibrary.steamDownloadFolder { panel.directoryURL = folder }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try LosslessScalingLibrary.importFile(from: url)
                model.losslessFileSize = LosslessScalingLibrary.installedSize
                engineReady()
            } catch {
                alert = ("Could not import Lossless.dll", error.localizedDescription)
            }
        }
    }
}

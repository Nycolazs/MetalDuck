import AppKit
import CoreGraphics
import Foundation
import MetalKit

@MainActor
final class MainViewController: NSViewController {
    private struct CaptureEntry {
        let title: String
        let target: CaptureTarget
    }

    private static let showHUDKey = "com.metalduck.showHUD"

    private let controlPanel = ControlPanelView(frame: .zero)
    private let renderer: RendererCoordinator
    private let settingsStore = SettingsStore()
    private let profileManager = ProfileManager.shared
    private let overlayController: ScalingOverlayController
    private let menuBar = MenuBarController()
    private let outsideClickDismisser = OutsideClickDismisser()

    private var autoRecoveryAttemptCount = 0
    private var lastAutoRecoveryTime: CFTimeInterval = 0

    private var captureConfiguration = CaptureConfiguration(framesPerSecond: 60, queueDepth: 5)

    private var selectedCaptureMode: CaptureModeChoice = .automatic
    private var selectedDisplayIndex: Int = 0
    private var selectedWindowIndex: Int = 0

    private var displayEntries: [CaptureEntry] = []
    private var windowEntries: [CaptureEntry] = []
    private var lastStatsUpdateTime: CFTimeInterval?
    private var captureReconfiguration: Task<Void, Never>?
    private var captureConfigurationPending = false

    init(
        context: MetalContext,
        captureService: FrameCaptureService,
        initialTarget: CaptureTarget,
        outputView: MTKView,
        overlayController: ScalingOverlayController
    ) throws {
        self.overlayController = overlayController

        self.renderer = try RendererCoordinator(
            view: outputView,
            context: context,
            captureService: captureService,
            captureConfiguration: captureConfiguration,
            settingsStore: settingsStore,
            initialTarget: initialTarget
        )

        super.init(nibName: nil, bundle: nil)

        switch initialTarget {
        case .automatic:
            selectedCaptureMode = .automatic
        case .display:
            selectedCaptureMode = .display
        case .window:
            selectedCaptureMode = .window
        }

        controlPanel.delegate = self
        wireRendererCallbacks()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let rootView = NSView(frame: NSRect(origin: .zero, size: ControlPanelView.contentSize))
        rootView.addSubview(controlPanel)
        controlPanel.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            controlPanel.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            controlPanel.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            controlPanel.topAnchor.constraint(equalTo: rootView.topAnchor),
            controlPanel.bottomAnchor.constraint(equalTo: rootView.bottomAnchor)
        ])

        self.view = rootView
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(self)
        updateWindowTitle()
    }

    /// True while capture and scaling run.
    var isScaling: Bool { renderer.isRunning }

    func start() async {
        // Check Screen Recording now and whenever MetalDuck comes back to the front
        // (for example after turning it on in System Settings).
        refreshScreenRecordingPermission()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshScreenRecordingPermission() }
        }
        await refreshCaptureSources()
        controlPanel.setCaptureMode(selectedCaptureMode)
        applyCaptureTargetSelection()
        
        controlPanel.setProfiles(profileManager.profiles, activeId: profileManager.activeProfileId)
        applyProfile(profileManager.activeProfile)
        
        let showHUD = UserDefaults.standard.object(forKey: Self.showHUDKey) as? Bool ?? true
        controlPanel.setHUDVisible(showHUD)
        overlayController.setHUDVisible(showHUD, animated: false)

        controlPanel.setRunning(false)
        menuBar.setRunning(false)
        controlPanel.setStatus("Ready")
        overlayController.hide()
        updateWindowTitle()
        setupShortcutManager()
        #if DEBUG
        showPageFromEnvironmentForTesting()
        startFromEnvironmentForTesting()
        #endif
    }

    #if DEBUG
    /// Debug builds only: `METALDUCK_PAGE=monitor|guide|settings` opens that page at launch,
    /// and `METALDUCK_APPEARANCE=light|dark` overrides the system's appearance.
    private func showPageFromEnvironmentForTesting() {
        switch ProcessInfo.processInfo.environment["METALDUCK_APPEARANCE"] {
        case "light": NSApplication.shared.appearance = NSAppearance(named: .aqua)
        case "dark": NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        switch ProcessInfo.processInfo.environment["METALDUCK_PAGE"] {
        case "monitor": controlPanel.showForTesting(.monitor)
        case "guide": controlPanel.showForTesting(.guide)
        case "settings": controlPanel.showForTesting(.settings)
        default: break
        }
    }

    /// Debug builds only: `METALDUCK_AUTOSTART=<part of a window title>` picks that window and
    /// starts, and `METALDUCK_AUTOSTOP=<seconds>` stops again, so a run can be measured unattended.
    private func startFromEnvironmentForTesting() {
        let environment = ProcessInfo.processInfo.environment
        guard let match = environment["METALDUCK_AUTOSTART"], !match.isEmpty,
              let index = windowEntries.firstIndex(where: { $0.title.localizedCaseInsensitiveContains(match) }) else {
            return
        }
        selectedCaptureMode = .window
        selectedWindowIndex = index
        controlPanel.setCaptureMode(.window)
        applyCaptureModeToPicker()
        controlPanelDidPressStart(controlPanel)
        if let seconds = environment["METALDUCK_AUTOSTOP"].flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let self else { return }
                self.controlPanelDidPressStop(self.controlPanel)
            }
        }
    }
    #endif

    private func setupShortcutManager() {
        ShortcutManager.shared.onTrigger = { [weak self] in
            guard let self else { return }
            if self.renderer.isRunning {
                self.controlPanelDidPressStop(self.controlPanel)
            } else {
                self.controlPanelDidPressStart(self.controlPanel)
            }
        }
        ShortcutManager.shared.onPanic = { [weak self] in
            guard let self, self.renderer.isRunning else { return }
            PipelineLog.shared.event("session", "panic stop")
            self.controlPanelDidPressStop(self.controlPanel)
        }
        ShortcutManager.shared.update(settings: settingsStore.shortcut)
        menuBar.onStart = { [weak self] in
            guard let self else { return }
            self.controlPanelDidPressStart(self.controlPanel)
        }
        menuBar.onStop = { [weak self] in
            guard let self else { return }
            PipelineLog.shared.event("session", "stop from the menu bar")
            self.controlPanelDidPressStop(self.controlPanel)
        }
        menuBar.onShowWindow = { [weak self] in
            guard let window = self?.view.window else { return }
            window.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        menuBar.onQuit = {
            NSApplication.shared.terminate(nil)
        }
        refreshSafetyHint()
    }

    private var hasStopShortcut: Bool {
        let shortcut = settingsStore.shortcut
        return shortcut.enabled && shortcut.keyCode != nil
    }

    private func refreshSafetyHint() {
        controlPanel.setShortcut(settingsStore.shortcut)
        menuBar.setHint(Self.safetyHint(settingsStore.shortcut))
    }

    static func safetyHint(_ shortcut: ShortcutSettings) -> String {
        let panic = ShortcutManager.panicDisplay
        guard shortcut.enabled, shortcut.keyCode != nil else { return panic }
        return "\(shortcut.displayString)  ·  \(panic)"
    }

    /// Presented rate is exactly capture × multiplier, or the capture rate when generation is off.
    private func alignedOutputTarget(captureFPS: Int, settings: RenderSettings) -> Int {
        let capture = max(captureFPS, 1)
        guard settings.frameGenerationEnabled else { return capture }
        return capture * settings.frameGenerationMode.multiplier
    }

    private func alignOutputTarget(syncUI: Bool) {
        updateRenderSettings(syncUI: syncUI) { settings in
            settings.targetPresentationFPS = self.alignedOutputTarget(
                captureFPS: self.captureConfiguration.framesPerSecond,
                settings: settings
            )
        }
    }

    private func outputTargetStatus() -> String {
        let settings = settingsStore.snapshot()
        let capture = max(captureConfiguration.framesPerSecond, 1)
        if settings.frameGenerationEnabled {
            let multiplier = settings.frameGenerationMode.multiplier
            return "Output: \(capture) × \(multiplier) = \(capture * multiplier) fps"
        }
        return "Output: \(capture) fps, frame generation off"
    }


    func stop() async {
        RunGuard.shared.disarm()
        overlayController.hide()
        await renderer.stop()
        DispatchQueue.main.async { [weak self] in
            self?.controlPanel.setRunning(false)
            self?.menuBar.setRunning(false)
            self?.controlPanel.setStatus("Stopped")
            self?.updateWindowTitle()
        }
    }

    private func wireRendererCallbacks() {
        renderer.onStatsUpdate = { [weak self] stats in
            DispatchQueue.main.async {
                self?.handleRendererStats(stats)
            }
        }
        
        renderer.onGeometryUpdate = { [weak self] rect in
            self?.overlayController.updateFrame(to: rect)
        }
        
        renderer.onError = { [weak self] error in
            DispatchQueue.main.async {
                self?.handleRendererError(error)
            }
        }

        overlayController.isSourceOnScreen = { [weak self] in
            guard let id = self?.renderer.capturedWindowID else { return true }
            let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
            return info?.first?[kCGWindowIsOnscreen as String] as? Bool ?? false
        }

        renderer.onFirstFrame = { [weak self] in
            self?.overlayController.revealPicture()
        }
    }

    private func handleRendererError(_ error: Error) {
        if (error as? CaptureStaleError) == .framesStalled {
            let now = CACurrentMediaTime()
            if now - lastAutoRecoveryTime > 10.0 {
                autoRecoveryAttemptCount = 0
            }
            
            if autoRecoveryAttemptCount < 3 {
                autoRecoveryAttemptCount += 1
                lastAutoRecoveryTime = now
                controlPanel.setStatus("Tracking new window (Fullscreen?)...", isError: false)
                
                PipelineLog.shared.event("capture", "auto-recovery \(autoRecoveryAttemptCount)/3 after stalled frames")
                Task {
                    await renderer.stop()
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    let target = self.selectedCaptureTarget()
                    let config = self.captureConfiguration
                    try? await self.renderer.reconfigureCapture(target: target)
                    try? await self.renderer.reconfigureCapture(configuration: config)
                    try? await self.renderer.start()
                }
            } else {
                controlPanel.setStatus("Capture stalled. Please refresh sources or capture Display.", isError: true)
                overlayController.setCaptureError("Window lost. Check if window is visible.")
            }
        } else {
            controlPanel.setStatus("Error: \(error.localizedDescription)", isError: true)
            overlayController.setCaptureError(error.localizedDescription)
        }
    }

    private func handleRendererStats(_ stats: RendererStats) {
        lastStatsUpdateTime = CACurrentMediaTime()
        controlPanel.setStats(stats)
        overlayController.updateStats(stats)
        if stats.isRunning {
            controlPanel.setStatus("Running")
            if stats.captureFPS > 5.0 {
                autoRecoveryAttemptCount = 0
            }
        }
    }

    private func updateWindowTitle() {
        guard let window = view.window else {
            return
        }

        window.title = "MetalDuck"
    }

    private func refreshCaptureSources() async {
        controlPanel.setStatus("Scanning sources...")

        let catalog = await CaptureSourceCatalogProvider.load()

        displayEntries = catalog.displays.map { source in
            CaptureEntry(title: source.title, target: .display(source.displayID))
        }

        windowEntries = catalog.windows.map { source in
            CaptureEntry(title: source.title, target: .window(source.windowID))
        }

        if selectedCaptureMode == .window,
           !windowEntries.isEmpty {
            let browserHints = ["Firefox", "Google Chrome", "Safari", "Brave", "Arc"]
            if let browserIndex = windowEntries.firstIndex(where: { entry in
                browserHints.contains(where: { entry.title.localizedCaseInsensitiveContains($0) })
            }) {
                selectedWindowIndex = browserIndex
            } else {
                selectedWindowIndex = min(selectedWindowIndex, windowEntries.count - 1)
            }
        }

        applyCaptureModeToPicker()
        applyCaptureTargetSelection()
        controlPanel.setStatus("Sources updated")
    }

    private func applyCaptureModeToPicker() {
        switch selectedCaptureMode {
        case .automatic:
            controlPanel.setCaptureSourceTitles(["Automatic (Window preferred)"], selectedIndex: 0)

        case .display:
            let titles = displayEntries.map(\.title)
            controlPanel.setCaptureSourceTitles(titles, selectedIndex: selectedDisplayIndex)
            if !titles.isEmpty {
                selectedDisplayIndex = min(selectedDisplayIndex, titles.count - 1)
            }

        case .window:
            let titles = windowEntries.map(\.title)
            controlPanel.setCaptureSourceTitles(titles, selectedIndex: selectedWindowIndex)
            if !titles.isEmpty {
                selectedWindowIndex = min(selectedWindowIndex, titles.count - 1)
            }
        }
    }

    private func selectedCaptureTarget() -> CaptureTarget {
        switch selectedCaptureMode {
        case .automatic:
            return .automatic
        case .display:
            guard !displayEntries.isEmpty else { return .automatic }
            return displayEntries[min(selectedDisplayIndex, displayEntries.count - 1)].target
        case .window:
            guard !windowEntries.isEmpty else { return .window(nil) }
            return windowEntries[min(selectedWindowIndex, windowEntries.count - 1)].target
        }
    }

    private func applyCaptureTargetSelection() {
        let target = selectedCaptureTarget()

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.renderer.reconfigureCapture(target: target)
                await MainActor.run {
                    if self.renderer.isRunning {
                        self.overlayController.show(on: self.outputDisplayID(for: target))
                    }
                }
            } catch {
                await MainActor.run {
                    self.controlPanel.setStatus("Capture target failed", isError: true)
                }
            }
        }
    }

    /// A slider drag sends many changes. Only one reconfiguration runs at a time,
    /// and when it finishes the latest values go out once, so the stream is not
    /// rebuilt for every step of the drag.
    private func updateCaptureConfiguration(_ mutate: (inout CaptureConfiguration) -> Void) {
        mutate(&captureConfiguration)
        captureConfigurationPending = true
        guard captureReconfiguration == nil else { return }

        captureReconfiguration = Task { [weak self] in
            while let self, self.captureConfigurationPending {
                self.captureConfigurationPending = false
                do {
                    try await self.renderer.reconfigureCapture(configuration: self.captureConfiguration)
                } catch {
                    self.controlPanel.setStatus("Capture config failed", isError: true)
                }
            }
            self?.captureReconfiguration = nil
        }
    }

    private func updateRenderSettings(syncUI: Bool = false, _ mutate: (inout RenderSettings) -> Void) {
        let updated = settingsStore.update(action: mutate)
        if syncUI {
            controlPanel.apply(settings: updated, capture: captureConfiguration)
        }
        updateWindowTitle()
    }

    private var screenRecordingMissing = false

    private func refreshScreenRecordingPermission() {
        let granted = CGPreflightScreenCaptureAccess()
        controlPanel.setScreenRecordingNeeded(!granted)
        if granted, screenRecordingMissing {
            controlPanel.setStatus("Screen Recording is on. Ready.")
        }
        screenRecordingMissing = !granted
    }

    private func ensureScreenCapturePermission() -> Bool {
        if CGPreflightScreenCaptureAccess() {
            return true
        }

        let granted = CGRequestScreenCaptureAccess()
        return granted
    }

    private func outputDisplayID(for target: CaptureTarget) -> CGDirectDisplayID? {
        switch target {
        case .display(let displayID):
            return displayID
        case .window(let windowID):
            return displayIDForWindow(windowID) ?? displayIDForScreen(view.window?.screen)
        case .automatic:
            return displayIDForFrontmostExternalWindow() ?? displayIDForScreen(view.window?.screen)
        }
    }

    private func displayIDForWindow(_ windowID: CGWindowID?) -> CGDirectDisplayID? {
        guard let windowID else {
            return nil
        }

        guard let rawInfo = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let info = rawInfo.first,
              let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary else {
            return nil
        }

        var bounds = CGRect.zero
        guard CGRectMakeWithDictionaryRepresentation(boundsDictionary, &bounds) else {
            return nil
        }

        return displayIDForBounds(bounds)
    }

    private func displayIDForFrontmostExternalWindow() -> CGDirectDisplayID? {
        let currentPID = ProcessInfo.processInfo.processIdentifier
        guard let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        for entry in entries {
            guard let ownerPID = entry[kCGWindowOwnerPID as String] as? NSNumber,
                  pid_t(ownerPID.intValue) != currentPID,
                  let layer = entry[kCGWindowLayer as String] as? NSNumber,
                  layer.intValue == 0,
                  let boundsDictionary = entry[kCGWindowBounds as String] as? NSDictionary else {
                continue
            }

            var bounds = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDictionary, &bounds) else {
                continue
            }

            if let displayID = displayIDForBounds(bounds) {
                return displayID
            }
        }

        return nil
    }

    private func displayIDForBounds(_ bounds: CGRect) -> CGDirectDisplayID? {
        var bestDisplayID: CGDirectDisplayID?
        var bestArea: CGFloat = 0

        for screen in NSScreen.screens {
            let intersection = screen.frame.intersection(bounds)
            let area = intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                bestDisplayID = displayIDForScreen(screen)
            }
        }

        return bestDisplayID
    }

    private func displayIDForScreen(_ screen: NSScreen?) -> CGDirectDisplayID? {
        guard let screen,
              let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }

        return CGDirectDisplayID(screenNumber.uint32Value)
    }

    private func scheduleCaptureHealthCheck() {
        let startedAt = CACurrentMediaTime()
        lastStatsUpdateTime = nil

        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run {
                guard let self else { return }
                guard self.renderer.isRunning else { return }

                let receivedStats = (self.lastStatsUpdateTime ?? 0) > startedAt
                if !receivedStats {
                    // The overlay stays invisible until a frame arrives, so nothing is covered.
                    self.controlPanel.setStatus(
                        "No picture from the selected window yet. If it is full screen on another desktop, switch to it, or pick the window again.",
                        isError: true
                    )
                    self.overlayController.setWaitingForFrames(message: "Waiting for frames...")
                }
            }
        }
    }

    private func applyProfile(_ profile: Profile) {
        applySettings(profile.settings)
        applyCaptureConfiguration(profile.capture)
        alignOutputTarget(syncUI: false)
        controlPanel.apply(settings: settingsStore.snapshot(), capture: profile.capture)
        updateWindowTitle()
    }

    private func applySettings(_ settings: RenderSettings) {
        settingsStore.upscalingAlgorithm = settings.upscalingAlgorithm
        settingsStore.outputScale = settings.outputScale
        settingsStore.matchOutputResolution = settings.matchOutputResolution
        settingsStore.samplingMode = settings.samplingMode
        settingsStore.sharpness = settings.sharpness
        settingsStore.dynamicResolutionEnabled = settings.dynamicResolutionEnabled
        settingsStore.dynamicScaleMinimum = settings.dynamicScaleMinimum
        settingsStore.dynamicScaleMaximum = settings.dynamicScaleMaximum
        settingsStore.targetPresentationFPS = settings.targetPresentationFPS
        settingsStore.frameGenerationEnabled = settings.frameGenerationEnabled
        settingsStore.frameGenerationMode = settings.frameGenerationMode
        settingsStore.artifactGuard = settings.artifactGuard
        // Engine, LSFG mode and flow scale are app-wide (SettingsStore keeps them), not per profile.
        if settingsStore.frameGenerationEngine == .lossless {
            prepareLosslessEngine()
        }
    }

    private func applyCaptureConfiguration(_ config: CaptureConfiguration) {
        self.captureConfiguration = config
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    override func keyDown(with event: NSEvent) {
        guard let character = event.charactersIgnoringModifiers?.lowercased() else {
            super.keyDown(with: event)
            return
        }

        switch character {
        case " ":
            if renderer.isRunning {
                controlPanelDidPressStop(controlPanel)
            } else {
                controlPanelDidPressStart(controlPanel)
            }
        case "\u{1b}" where controlPanel.page != .controls:
            controlPanel.showControls()
        default:
            super.keyDown(with: event)
        }
    }
}

extension MainViewController: ControlPanelViewDelegate {
    func controlPanelDidPressStart(_ panel: ControlPanelView) {
        guard hasStopShortcut else {
            panel.setStatus("Set a stop shortcut before starting.")
            view.window?.makeKeyAndOrderFront(nil)
            NSApplication.shared.activate(ignoringOtherApps: true)
            let sheet = StopShortcutViewController(settingsStore: settingsStore)
            sheet.onReady = { [weak self] in
                self?.refreshSafetyHint()
                self?.beginScaling()
            }
            presentTransientSheet(sheet)
            return
        }
        beginScaling()
    }

    private func beginScaling() {
        let panel = controlPanel
        guard ensureScreenCapturePermission() else {
            PipelineLog.shared.event("session", "start refused: Screen Recording permission denied")
            panel.setStatus("Screen Recording permission denied.", isError: true)
            panel.setScreenRecordingNeeded(true)
            screenRecordingMissing = true
            overlayController.setCaptureError("Screen Recording permission denied")
            return
        }

        panel.setStatus("Starting...")
        let target = selectedCaptureTarget()
        overlayController.show(on: outputDisplayID(for: target))
        overlayController.setWaitingForFrames(message: "Starting capture...")

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.renderer.reconfigureCapture(target: target)
                try await self.renderer.start()
                await MainActor.run {
                    panel.setRunning(true)
                    self.menuBar.setRunning(true)
                    panel.setStatus("Running (waiting for frames...)")
                    self.overlayController.setWaitingForFrames(message: "Processing active")
                    self.scheduleCaptureHealthCheck()
                    self.goToSourceIfElsewhere()
                    self.updateWindowTitle()
                    RunGuard.shared.arm()
                }
            } catch {
                PipelineLog.shared.event("session", "start failed: \(error.localizedDescription)")
                await MainActor.run {
                    panel.setRunning(false)
                    self.menuBar.setRunning(false)
                    panel.setStatus("Start failed", isError: true)
                    self.overlayController.setCaptureError("Start failed: \(error.localizedDescription)")
                    self.overlayController.hide()
                }
            }
        }
    }

    /// Started from MetalDuck's window while the video is full screen on another desktop:
    /// go there, since that is where the picture appears.
    private func goToSourceIfElsewhere() {
        guard !overlayController.isSourceOnScreen(),
              let id = renderer.capturedWindowID,
              let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t else { return }
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    func controlPanelDidPressStop(_ panel: ControlPanelView) {
        RunGuard.shared.disarm()
        PipelineLog.shared.event("session", "stop pressed")
        // First, before anything that can take time: the capture may need seconds to end when
        // macOS is busy, and the last frame stayed over the whole screen until then.
        overlayController.hide()
        panel.setStatus("Stopping...")

        Task { [weak self] in
            await self?.renderer.stop()
            await MainActor.run {
                panel.setRunning(false)
                self?.menuBar.setRunning(false)
                panel.setStatus("Stopped")
                self?.updateWindowTitle()
            }
        }
    }

    func controlPanelDidRequestRefreshSources(_ panel: ControlPanelView) {
        Task { [weak self] in
            await self?.refreshCaptureSources()
        }
    }

    func controlPanel(_ panel: ControlPanelView, didSelectCaptureMode mode: CaptureModeChoice) {
        selectedCaptureMode = mode
        applyCaptureModeToPicker()
        applyCaptureTargetSelection()
    }

    func controlPanel(_ panel: ControlPanelView, didSelectCaptureSourceAt index: Int) {
        switch selectedCaptureMode {
        case .automatic:
            break
        case .display:
            selectedDisplayIndex = max(index, 0)
        case .window:
            selectedWindowIndex = max(index, 0)
        }
        applyCaptureTargetSelection()
    }

    func controlPanel(_ panel: ControlPanelView, didToggleCursor visible: Bool) {
        updateCaptureConfiguration { config in
            config.showsCursor = visible
        }
    }

    func controlPanel(_ panel: ControlPanelView, didChangeCaptureFPS fps: Int) {
        updateCaptureConfiguration { config in
            config.framesPerSecond = fps
        }
        alignOutputTarget(syncUI: false)
        panel.setStatus(outputTargetStatus())
    }

    func controlPanel(_ panel: ControlPanelView, didChangeQueueDepth depth: Int) {
        updateCaptureConfiguration { config in
            config.queueDepth = depth
        }
    }

    func controlPanel(_ panel: ControlPanelView, didChangeUpscalingAlgorithm algorithm: UpscalingAlgorithm) {
        updateRenderSettings { settings in
            settings.upscalingAlgorithm = algorithm
        }
        panel.setStatus("Upscaling: \(algorithm.rawValue)")
    }

    func controlPanel(_ panel: ControlPanelView, didChangeOutputScale scale: Float) {
        updateRenderSettings { settings in
            settings.outputScale = scale
        }
        panel.setStatus(String(format: "Scale factor: %.2fx", scale))
    }

    func controlPanel(_ panel: ControlPanelView, didChangeShortcut shortcut: ShortcutSettings) {
        settingsStore.shortcut = shortcut
        ShortcutManager.shared.update(settings: shortcut)
        refreshSafetyHint()
    }

    func controlPanel(_ panel: ControlPanelView, didToggleMatchOutputResolution enabled: Bool) {
        updateRenderSettings { settings in
            settings.matchOutputResolution = enabled
        }
        panel.setStatus(enabled ? "Match output resolution: On" : "Match output resolution: Off")
    }

    func controlPanel(_ panel: ControlPanelView, didChangeSamplingMode mode: SamplingMode) {
        updateRenderSettings { settings in
            settings.samplingMode = mode
        }
        panel.setStatus("Sampling: \(mode.rawValue)")
    }

    func controlPanel(_ panel: ControlPanelView, didChangeSharpness value: Float) {
        updateRenderSettings { settings in
            settings.sharpness = value
        }
        panel.setStatus(String(format: "Sharpness: %.2f", value))
    }

    func controlPanel(_ panel: ControlPanelView, didToggleDynamicResolution enabled: Bool) {
        updateRenderSettings { settings in
            settings.dynamicResolutionEnabled = enabled
        }
        panel.setStatus(enabled ? "Dynamic Resolution: On" : "Dynamic Resolution: Off")
    }

    // The panel already keeps minimum ≤ maximum on its own sliders, so a drag
    // only stores the value instead of re-applying every control.
    func controlPanel(_ panel: ControlPanelView, didChangeDynamicMinimum value: Float) {
        updateRenderSettings { settings in
            settings.dynamicScaleMinimum = value
            if settings.dynamicScaleMaximum < value {
                settings.dynamicScaleMaximum = value
            }
        }
    }

    func controlPanel(_ panel: ControlPanelView, didChangeDynamicMaximum value: Float) {
        updateRenderSettings { settings in
            settings.dynamicScaleMaximum = value
            if settings.dynamicScaleMinimum > value {
                settings.dynamicScaleMinimum = value
            }
        }
    }

    func controlPanel(_ panel: ControlPanelView, didToggleFrameGeneration enabled: Bool) {
        settingsStore.update { settings in
            settings.frameGenerationEnabled = enabled
            let capture = max(self.captureConfiguration.framesPerSecond, 1)
            settings.targetPresentationFPS = enabled ? capture * settings.frameGenerationMode.multiplier : capture
        }
        panel.setStatus(outputTargetStatus())
    }

    func controlPanel(_ panel: ControlPanelView, didToggleHUD visible: Bool) {
        UserDefaults.standard.set(visible, forKey: Self.showHUDKey)
        overlayController.setHUDVisible(visible, animated: true)
        PipelineLog.shared.event("ui", "stats overlay \(visible ? "shown" : "hidden")")
        panel.setStatus(visible ? "Stats overlay: On" : "Stats overlay: Off")
    }

    func controlPanel(_ panel: ControlPanelView, didChangeFrameGenerationMode mode: FrameGenerationMode) {
        updateRenderSettings(syncUI: false) { settings in
            settings.frameGenerationMode = mode
            settings.frameGenerationEnabled = true
            let capture = max(self.captureConfiguration.framesPerSecond, 1)
            settings.targetPresentationFPS = capture * mode.multiplier
        }
        panel.setStatus(outputTargetStatus())
    }

    func controlPanel(_ panel: ControlPanelView, didChangeArtifactGuard value: ArtifactGuard) {
        updateRenderSettings { settings in
            settings.artifactGuard = value
        }
        panel.setStatus("Artifact guard: \(value.rawValue)")
    }

    func controlPanel(_ panel: ControlPanelView, didChangeFrameGenerationEngine engine: FrameGenerationEngineKind) {
        updateRenderSettings { settings in
            settings.frameGenerationEngine = engine
        }
        if engine == .lossless {
            prepareLosslessEngine()
        } else {
            panel.setStatus("Engine: MetalDuck")
        }
    }

    func controlPanel(_ panel: ControlPanelView, didChangeLosslessPerformance performance: Bool) {
        updateRenderSettings { settings in
            settings.losslessPerformance = performance
        }
        panel.setStatus("LSFG mode: \(performance ? "Performance" : "Quality")")
    }

    func controlPanel(_ panel: ControlPanelView, didChangeLosslessFlowScale value: Float) {
        updateRenderSettings { settings in
            settings.losslessFlowScale = value
        }
        panel.setStatus(String(format: "Flow scale: %.0f%%", value * 100))
    }

    /// Builds Lossless FG from Lossless.dll. Until it is ready, or if it fails, frames come from
    /// MetalDuck's engine; the choice stays, so the Lossless rows stay open to fix the cause.
    private func prepareLosslessEngine() {
        guard LosslessScalingLibrary.installedSize != nil else {
            controlPanel.setStatus("Lossless FG needs Lossless.dll. Download it with Open Steam or choose a copy with Import…. MetalDuck's engine runs until then.", isError: true)
            return
        }
        controlPanel.setStatus("Building Lossless FG from Lossless.dll…")
        renderer.prepareLosslessEngine { [weak self] result in
            guard let self, self.settingsStore.frameGenerationEngine == .lossless else { return }
            switch result {
            case .success:
                self.controlPanel.setStatus("Engine: Lossless FG")
            case .failure(let error):
                self.controlPanel.setStatus("Lossless FG could not start: \(error.localizedDescription) MetalDuck's engine runs meanwhile.", isError: true)
            }
        }
    }

    func controlPanel(_ panel: ControlPanelView, didSelectProfile id: UUID) {
        profileManager.selectProfile(id: id)
        controlPanel.setProfiles(profileManager.profiles, activeId: profileManager.activeProfileId)
        applyProfile(profileManager.activeProfile)
    }

    /// The stop-shortcut prompt closes when the click lands on the window around the sheet.
    private func presentTransientSheet(_ controller: NSViewController) {
        presentAsSheet(controller)
        outsideClickDismisser.start(controller)
    }

    func controlPanelDidRequestAddProfile(_ panel: ControlPanelView) {
        let addVC = AddProfileViewController()
        addVC.delegate = self
        presentAsSheet(addVC)
    }

    func controlPanel(_ panel: ControlPanelView, didRequestRenameProfile id: UUID) {
        guard let profile = profileManager.profiles.first(where: { $0.id == id }), !profile.isBuiltIn else { return }
        
        let renameVC = RenameProfileViewController(currentName: profile.name)
        renameVC.delegate = self
        renameVC.representedObject = id
        presentAsSheet(renameVC)
    }

    func controlPanel(_ panel: ControlPanelView, didRequestDuplicateProfile id: UUID) {
        guard let profile = profileManager.profiles.first(where: { $0.id == id }) else { return }
        let new = profileManager.duplicateProfile(profile)
        profileManager.selectProfile(id: new.id)
        controlPanel.setProfiles(profileManager.profiles, activeId: profileManager.activeProfileId)
        applyProfile(profileManager.activeProfile)
    }

    func controlPanel(_ panel: ControlPanelView, didRequestDeleteProfile id: UUID) {
        guard let profile = profileManager.profiles.first(where: { $0.id == id }), !profile.isBuiltIn else { return }
        
        let deleteVC = DeleteProfileViewController(profileName: profile.name)
        deleteVC.delegate = self
        deleteVC.representedObject = id
        presentAsSheet(deleteVC)
    }
}

extension MainViewController: AddProfileViewControllerDelegate {
    func addProfileViewController(_ vc: AddProfileViewController, didCreateProfileWithName name: String) {
        dismiss(vc)
        let new = profileManager.createProfile(
            name: name,
            settings: settingsStore.snapshot(),
            capture: captureConfiguration
        )
        profileManager.selectProfile(id: new.id)
        controlPanel.setProfiles(profileManager.profiles, activeId: profileManager.activeProfileId)
        applyProfile(profileManager.activeProfile)
    }
    
    func addProfileViewControllerDidCancel(_ vc: AddProfileViewController) {
        dismiss(vc)
    }
}

extension MainViewController: RenameProfileViewControllerDelegate {
    func renameProfileViewController(_ vc: RenameProfileViewController, didRenameProfileWithName name: String) {
        guard let id = vc.representedObject as? UUID else { return }
        dismiss(vc)
        profileManager.renameProfile(id: id, newName: name)
        controlPanel.setProfiles(profileManager.profiles, activeId: profileManager.activeProfileId)
    }

    func renameProfileViewControllerDidCancel(_ vc: RenameProfileViewController) {
        dismiss(vc)
    }
}

extension MainViewController: DeleteProfileViewControllerDelegate {
    func deleteProfileViewControllerDidConfirm(_ vc: DeleteProfileViewController) {
        guard let id = vc.representedObject as? UUID else { return }
        dismiss(vc)
        profileManager.deleteProfile(id: id)
        controlPanel.setProfiles(profileManager.profiles, activeId: profileManager.activeProfileId)
        applyProfile(profileManager.activeProfile)
    }
    
    func deleteProfileViewControllerDidCancel(_ vc: DeleteProfileViewController) {
        dismiss(vc)
    }
}



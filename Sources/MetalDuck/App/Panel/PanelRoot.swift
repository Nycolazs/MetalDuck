import SwiftUI

/// Profiles and pages on top, the logo with Start under them, and one page below. The top two
/// stay put on every page, so Stop is always in the same place.
struct PanelRoot: View {
    let model: PanelModel

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model)
            VStack(spacing: 14) {
                HeroPanel(model: model)
                Group {
                    switch model.page {
                    case .controls: ControlsPage(model: model).transition(.page)
                    case .monitor: MonitorPage(model: model).transition(.page)
                    case .guide: GuidePage(model: model).transition(.page)
                    case .settings: SettingsPage(model: model).transition(.page)
                    }
                }
                .frame(height: 486, alignment: .top)
            }
            .padding(.horizontal, 18).padding(.bottom, 18)
        }
        .frame(width: ControlPanelView.contentSize.width, height: ControlPanelView.contentSize.height, alignment: .top)
        .background(PanelBackdrop())
        .ignoresSafeArea()
    }
}

// MARK: - Top bar

private struct TopBar: View {
    let model: PanelModel

    /// Profiles that fit beside each other; the rest go in a menu.
    private var inlineCount: Int {
        var used = 0
        for (index, profile) in model.profiles.enumerated() {
            used += min(profile.name.count, 20) + 3
            if used > 62 { return index }
        }
        return model.profiles.count
    }

    var body: some View {
        let shown = Array(model.profiles.prefix(inlineCount))
        let rest = Array(model.profiles.dropFirst(inlineCount))
        ZStack {
            HStack(spacing: 10) {
                Segmented(
                    items: shown.map { (Optional($0.id), Self.short($0.name)) },
                    selection: model.activeProfileID,
                    tint: .plain,
                    menu: { id in AnyView(profileMenu(id)) },
                    select: { id in if let id { choose(id) } }
                )
                .fixedSize()
                if !rest.isEmpty {
                    GlassMenu(
                        label: "More profiles",
                        titles: rest.map { Self.short($0.name) },
                        selection: rest.firstIndex { $0.id == model.activeProfileID },
                        placeholder: "More",
                        select: { choose(rest[$0].id) }
                    )
                    .contextMenu { profileMenu(model.activeProfileID) }
                }
                RoundButton(symbol: "plus", label: "Save these settings as a new profile", diameter: 31) {
                    model.send { $0.controlPanelDidRequestAddProfile($1) }
                }
            }
            HStack(spacing: 10) {
                Spacer()
                page(LiveIcon.pulse, "Monitor", .monitor)
                page("book", "Guide", .guide)
                page("gearshape", "Settings", .settings)
            }
        }
        .padding(.horizontal, 18).frame(height: 62)
    }

    private func page(_ symbol: String, _ label: String, _ page: PanelModel.Page) -> some View {
        RoundButton(symbol: symbol, label: label, isOn: model.page == page) { model.show(page) }
    }

    private func choose(_ id: UUID) {
        model.send { $0.controlPanel($1, didSelectProfile: id) }
    }

    @ViewBuilder private func profileMenu(_ id: UUID?) -> some View {
        if let id, let profile = model.profiles.first(where: { $0.id == id }) {
            Button("Duplicate") { model.send { $0.controlPanel($1, didRequestDuplicateProfile: id) } }
            Button("Rename…") { model.send { $0.controlPanel($1, didRequestRenameProfile: id) } }.disabled(profile.isBuiltIn)
            Button("Delete…", role: .destructive) { model.send { $0.controlPanel($1, didRequestDeleteProfile: id) } }.disabled(profile.isBuiltIn)
        }
    }

    private static func short(_ name: String) -> String {
        name.count > 20 ? name.prefix(19) + "…" : name
    }
}

// MARK: - Hero

private struct HeroPanel: View {
    let model: PanelModel
    private static let duck = MetalDuckIcon.glassMark()

    var body: some View {
        HStack(spacing: 20) {
            Image(nsImage: Self.duck).resizable().interpolation(.high)
                .frame(width: 74, height: 74).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if model.isRunning { liveNumbers } else { plannedNumbers }
                if let notice = model.notice {
                    Text(notice).font(.system(size: 12.5, weight: .medium)).lineLimit(2)
                        .foregroundStyle(model.needsScreenRecording || model.statusIsError ? Tone.warning : Tone.text(0.72))
                        .fixedSize(horizontal: false, vertical: true).help(notice)
                } else if !model.isRunning {
                    Text("\(model.sourceTitle), \(model.upscaler.rawValue) at \(String(format: "%.2f×", model.scaleFactor))")
                        .font(.system(size: 13)).foregroundStyle(Tone.text(0.7)).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.needsScreenRecording {
                HStack(spacing: 8) {
                    PillButton(title: "Open Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    PillButton(title: "Relaunch", symbol: "arrow.clockwise") { AppDelegate.relaunch() }
                }
            } else {
                HStack(spacing: 10) {
                    Text("Stats on screen").font(.system(size: 13)).foregroundStyle(Tone.text(0.9)).fixedSize()
                    SettingToggle(label: "Stats on screen", isOn: model.binding(\.showsStats) { $0.controlPanel($1, didToggleHUD: $2) })
                }
                .help("Show frame rates in the corner of the scaled picture")
            }
            startButton
        }
        .padding(.leading, 20).padding(.trailing, 22).frame(height: 106).panel(28)
    }

    private var plannedNumbers: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(Int(model.captureRate))").foregroundStyle(Tone.capture)
            if model.multiplier > 1 {
                Image(systemName: "arrow.right").font(.system(size: 17, weight: .semibold)).opacity(0.55)
                Text("\(model.outputRate)").foregroundStyle(Tone.built).contentTransition(.numericText())
            }
            Text("frames a second").font(.system(size: 15, weight: .medium)).opacity(0.85)
        }
        .font(.system(size: 34, weight: .semibold)).monospacedDigit().fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Int(model.captureRate)) captured, \(model.outputRate) shown frames a second")
    }

    private var liveNumbers: some View {
        HStack(spacing: 34) {
            LiveNumber(label: "Captured", value: rate(\.captureFPS), unit: "fps", color: Tone.capture)
            LiveNumber(label: "On screen", value: rate(\.presentFPS), unit: "fps", color: model.multiplier > 1 ? Tone.built : .primary)
            LiveNumber(label: "Generated", value: rate(\.generatedFPS), unit: "fps")
            LiveNumber(label: "Resolution", value: resolution)
        }
    }

    private func rate(_ path: KeyPath<RendererStats, Double>) -> String {
        model.stats.map { "\(Int($0[keyPath: path].rounded()))" } ?? "–"
    }

    private var resolution: String {
        guard let size = model.stats?.outputSize, size.width > 0 else { return "–" }
        return "\(Int(size.width)) × \(Int(size.height))"
    }

    private var startButton: some View {
        Button {
            model.send { model.isRunning ? $0.controlPanelDidPressStop($1) : $0.controlPanelDidPressStart($1) }
        } label: {
            HStack(spacing: 9) {
                LiveIcon(symbol: model.isRunning ? "stop.fill" : "play.fill", hover: false, clicks: 0)
                Text(model.isRunning ? "Stop" : "Start").font(.system(size: 17, weight: .semibold)).contentTransition(.numericText())
            }
            .foregroundStyle(.white)
            .frame(width: 148, height: 54).contentShape(Capsule())
        }
        .buttonStyle(SpringyButtonStyle())
        .liquid(Capsule(), tint: (model.isRunning ? Tone.stopFill : Tone.accentFill).opacity(0.9))
        .help(model.isRunning ? "Stop scaling (Space)" : "Start scaling (Space)")
    }
}

private struct LiveNumber: View {
    let label: String
    let value: String
    var unit = ""
    var color = Color.primary

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(size: 21, weight: .semibold)).monospacedDigit().foregroundStyle(color)
                Text(unit).font(.system(size: 11.5, weight: .medium)).opacity(0.7)
            }
            Text(label).font(.system(size: 11.5)).opacity(0.75)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Page header

struct PageHeader<Trailing: View>: View {
    let model: PanelModel
    let title: String
    let line: String
    var tone = Tone.text(0.7)
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            PillButton(title: "Back", symbol: "chevron.left") { model.show(.controls) }.keyboardShortcut(.cancelAction)
            Text(title).font(.system(size: 19, weight: .semibold))
            Text(line).font(.system(size: 13)).foregroundStyle(tone).lineLimit(1).help(line)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 4).padding(.top, 2)
    }
}

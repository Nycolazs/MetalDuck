import AppKit
import SwiftUI

private struct GuideTopic {
    let title: String
    let affects: String
    let body: String
    /// Steps of the strip this topic is about.
    let steps: Set<Int>

    static let all: [GuideTopic] = [
        GuideTopic(
            title: "Capture",
            affects: "Decides the frames everything else works from.",
            body: "Auto, Window and Display pick what is captured. Capture rate is how many of its frames MetalDuck takes each second. A deeper queue holds a few back, so a hitch in the source does not drop the picture, at the cost of a little delay.",
            steps: [0]
        ),
        GuideTopic(
            title: "Frame generation",
            affects: "Multiplies the capture rate. It does not have its own fps.",
            body: "Off shows each captured frame as it arrived. 2×, 3× and 4× draw that many frames for every one captured, inventing the ones in between by following the motion between two real captures. That needs the next capture first, so the picture trails the source by roughly one capture plus a few milliseconds. The output rate is always capture × multiplier, so 30 fps at 2× is 60 fps.",
            steps: [1, 2]
        ),
        GuideTopic(
            title: "Scaling",
            affects: "Changes how large and how sharp the picture is drawn.",
            body: "Fit to output sizes the picture to the output window first. Scale factor then multiplies that size. MetalFX Spatial rebuilds detail; Native Linear only resamples and costs less. Sharpness runs after the resize.",
            steps: [3]
        ),
        GuideTopic(
            title: "Dynamic resolution",
            affects: "Gives back size when the output cannot keep up.",
            body: "When drawing falls behind the output rate, the render scale slides down between Minimum and Maximum, then climbs back. The picture gets slightly smaller instead of stuttering.",
            steps: [3]
        ),
        GuideTopic(
            title: "Start and stop",
            affects: "Runs the chain, and lets you leave it from anywhere.",
            body: "The first Start asks you to choose a stop shortcut. After that, Start begins scaling. The menu-bar icon stops it whether or not generation is running, and ⌃⌥⌘⎋ always stops it. Stats on screen draws captured, generated and shown fps on the picture.",
            steps: [0, 1, 2, 3, 4]
        )
    ]
}

struct GuidePage: View {
    let model: PanelModel
    @State private var chosen = 0

    private static let repository = URL(string: "https://github.com/Nycolazs/MetalDuck")!
    private let steps = [
        ("macwindow", "Your window"), ("arrow.left.and.right", "Follow the motion"), ("sparkles", "Build frames"),
        ("arrow.up.left.and.arrow.down.right", "Scale up"), ("display", "Your screen")
    ]

    var body: some View {
        VStack(spacing: 14) {
            PageHeader(model: model, title: "Guide", line: "Each step only sees what the one before it made.") {
                PillButton(title: "GitHub", symbol: "arrow.up.forward", symbolTrails: true) { NSWorkspace.shared.open(Self.repository) }
                    .help("Open the MetalDuck repository")
            }
            .reveal(0)
            strip.reveal(1)
            HStack(alignment: .top, spacing: 14) {
                topicList.reveal(3)
                topicText.reveal(4)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var strip: some View {
        HStack(spacing: 0) {
            ForEach(steps.indices, id: \.self) { index in
                let isOn = GuideTopic.all[chosen].steps.contains(index)
                VStack(spacing: 8) {
                    Image(systemName: steps[index].0).font(.system(size: 18, weight: .medium))
                        .foregroundStyle(isOn ? .white : .primary)
                        .frame(width: 52, height: 52)
                        .symbolEffect(.bounce, value: isOn)
                        .background(isOn ? (index == 2 ? Tone.builtFill : Tone.accentFill).opacity(0.88) : Tone.veil(0.07, 0.05), in: Circle())
                        .modifier(GlassRim(shape: Circle(), strength: isOn ? 1 : 0.5))
                        .scaleEffect(isOn ? 1.08 : 1)
                    Text(steps[index].1).font(.system(size: 13, weight: isOn ? .semibold : .regular)).opacity(isOn ? 1 : 0.75)
                }
                .frame(width: 150).reveal(index + 1)
                if index < steps.count - 1 {
                    Image(systemName: "arrow.right").font(.system(size: 14, weight: .semibold)).opacity(0.4)
                        .frame(maxWidth: .infinity).padding(.bottom, 24)
                }
            }
        }
        .padding(.horizontal, 30).padding(.vertical, 18).panel()
        .accessibilityElement(children: .combine)
    }

    private var topicList: some View {
        VStack(spacing: 4) {
            ForEach(GuideTopic.all.indices, id: \.self) { index in
                Button {
                    withAnimation(PanelMotion.isStill ? nil : .spring(duration: 0.4, bounce: 0.25)) { chosen = index }
                } label: {
                    HStack {
                        Text(GuideTopic.all[index].title).font(.system(size: 14, weight: chosen == index ? .semibold : .regular))
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).opacity(chosen == index ? 0.8 : 0.25)
                    }
                    .padding(.horizontal, 14).frame(height: 40).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(chosen == index ? Tone.veil(0.12, 0.08) : .clear, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .accessibilityAddTraits(chosen == index ? .isSelected : [])
            }
        }
        .padding(10).frame(width: 290).frame(maxHeight: .infinity, alignment: .top).panel()
    }

    private var topicText: some View {
        let topic = GuideTopic.all[chosen]
        return VStack(alignment: .leading, spacing: 10) {
            Text(topic.title).font(.system(size: 22, weight: .semibold))
            Text(topic.affects).font(.system(size: 15, weight: .medium))
            Text(topic.body).font(.system(size: 14)).lineSpacing(5).foregroundStyle(Tone.text(0.82))
                .frame(maxWidth: 640, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        .id(chosen)
        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 18)), removal: .opacity.animation(.easeIn(duration: 0.1))))
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: 240, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .panel()
    }
}

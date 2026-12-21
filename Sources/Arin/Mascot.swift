import SwiftUI
import AppKit

struct Mascot: View {
    @AppStorage("motion") private var motion = Motion.lively
    @AppStorage("sound") private var sound = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var pointer = CGSize.zero
    @State private var greeting = false
    @State private var reset: Task<Void, Never>?
    var preview = false
    var resting = false

    private var active: Bool {
        !resting && !reduceMotion && phase == .active && motion != .off
    }
    private var floating: Bool { active && (motion == .lively || motion == .interactive) }
    private var interactive: Bool { active && motion == .interactive }

    var body: some View {
        GeometryReader { proxy in
            let length = min(proxy.size.height, proxy.size.width / 1.27)
            ZStack(alignment: .leading) {
                trail.frame(width: length * 0.49, height: length * 0.46)
                    .offset(x: length * 0.78, y: length * 0.11)
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !floating)) { tick in
                    let t = tick.date.timeIntervalSinceReferenceDate * 1.65
                    Image(nsImage: Artwork.bee)
                        .resizable().interpolation(.high).scaledToFit()
                        .frame(width: length, height: length)
                        .rotationEffect(.degrees(floating ? sin(t * 0.7) * 1.5 : 0))
                        .offset(y: length * 0.04 + (floating ? sin(t) * 4 : 0))
                }
                .rotationEffect(.degrees(greeting && active ? -9 : 0))
                .offset(x: interactive ? pointer.width : 0,
                        y: (interactive ? pointer.height : 0) - (greeting && active ? 13 : 0))
                .animation(.spring(duration: 0.4), value: pointer)
                .animation(.spring(duration: 0.35), value: greeting)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .center)
            .contentShape(Rectangle())
            .onContinuousHover { event in
                guard interactive else { return }
                if case let .active(point) = event {
                    pointer = CGSize(width: (point.x / proxy.size.width - 0.5) * 20,
                                     height: (point.y / proxy.size.height - 0.5) * 15)
                } else { pointer = .zero }
            }
            .onTapGesture { if interactive { greet() } }
            .onChange(of: motion) { _, _ in
                pointer = .zero
                if preview { greet() }
            }
            .onDisappear { reset?.cancel() }
        }.accessibilityElement(children: .ignore).accessibilityLabel("Bız, büyüteçli arı")
    }

    private func greet() {
        guard active else { return }
        if sound { NSSound(named: "Pop")?.play() }
        greeting = true
        reset?.cancel()
        reset = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { greeting = false }
        }
    }

    private var trail: some View {
        ZStack {
            Canvas { context, size in
                context.scaleBy(x: size.width / 200, y: size.height / 200)
                var p = Path()
                p.move(to: CGPoint(x: 0,y: 172))
                p.addCurve(to: CGPoint(x: 132,y: 108), control1: CGPoint(x: 67,y: 208), control2: CGPoint(x: 180,y: 146))
                p.addCurve(to: CGPoint(x: 123,y: 143), control1: CGPoint(x: 95,y: 78), control2: CGPoint(x: 74,y: 143))
                p.addCurve(to: CGPoint(x: 182,y: 46), control1: CGPoint(x: 180,y: 142), control2: CGPoint(x: 203,y: 87))
                context.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [2,8]))
            }.foregroundStyle(.secondary)
            Image(systemName: "sparkle").font(.subheadline).foregroundStyle(.orange).offset(x: 20, y: -24)
            Image(systemName: "sparkle").font(.title3).foregroundStyle(.yellow).offset(x: 42, y: -45)
        }
    }
}

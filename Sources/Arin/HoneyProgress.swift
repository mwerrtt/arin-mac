import SwiftUI

struct HoneyProgress: View {
    let fraction: Double
    let paused: Bool
    @AppStorage("motion") private var motion = Motion.lively
    @AppStorage("showBee") private var showBee = true
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var animate: Bool { showBee && !reduced && motion != .off }

    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            if showBee {
                RoundedRectangle(cornerRadius: 9).fill(.thinMaterial)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(.orange.gradient).frame(height: 34 * fraction)
                    }.clipShape(RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(.secondary))
                    .overlay(alignment: .top) {
                        Capsule().fill(.brown.gradient).frame(width: 26, height: 7).offset(y: -4)
                    }.frame(width: 34, height: 36)
            }
            GeometryReader { bounds in
                let width = bounds.size.width
                ZStack(alignment: .bottomLeading) {
                    Capsule().fill(.quaternary).frame(height: 9)
                    Capsule().fill(Color.accentColor.gradient).frame(width: width * fraction, height: 9)
                    if showBee {
                        TimelineView(.animation(minimumInterval: 1/30, paused: paused || !animate)) { tick in
                            let wave = animate && !paused ? sin(tick.date.timeIntervalSinceReferenceDate * 8) : 0
                            bee(wave * (motion == .calm ? 0.25 : 1))
                        }.frame(width: 100, height: 78)
                        .offset(x: min(width - 100, max(0, width * fraction - 80)), y: -5)
                    }
                }.frame(maxHeight: .infinity, alignment: .bottom)
            }
            Text("%\(Int((fraction * 100).rounded()))").monospacedDigit().bold().frame(width: 48)
        }.frame(height: showBee ? 88 : 22)
        .accessibilityElement(children: .ignore).accessibilityLabel("Örnek ilerleme")
        .accessibilityValue("%\(Int((fraction * 100).rounded()))")
    }

    private func bee(_ wave: Double) -> some View {
        ZStack {
            if !paused {
                Image(systemName: "sparkles").foregroundStyle(.yellow).offset(x: -40, y: 14 + 3 * wave)
                ForEach(0..<3) { i in
                    Circle().fill(.secondary).frame(width: 3).offset(x: 36 + 5 * Double(i), y: 32 - 3 * wave)
                }
                Text("🧹").font(.system(size: 27)).scaleEffect(x: -1, y: 1)
                    .rotationEffect(.degrees(15 * wave)).offset(x: 26, y: 21)
            }
            ForEach([-1, 1], id: \.self) { side in
                Ellipse().fill(.cyan.opacity(0.25)).overlay(Ellipse().stroke(.white.opacity(0.65)))
                    .frame(width: 16, height: 32)
                    .rotationEffect(.degrees(Double(side) * (32 + wave * 8)))
                    .offset(x: -14 + Double(side) * 9, y: -14)
            }
            Capsule().fill(.yellow.gradient)
                .overlay(HStack(spacing: 7) { Rectangle().frame(width: 7); Rectangle().frame(width: 7) }
                    .foregroundStyle(.black.opacity(0.85)))
                .clipShape(Capsule()).frame(width: 42, height: 26).offset(x: -10, y: 6)
            ZStack {
                ForEach([-1, 1], id: \.self) { side in
                    Capsule().frame(width: 2, height: 13).rotationEffect(.degrees(Double(side) * 25))
                        .offset(x: Double(side) * 8, y: -19)
                }
                Circle().fill(.yellow.gradient).frame(width: 34)
                HStack(spacing: 8) {
                    Capsule().frame(width: 4, height: 7)
                    Capsule().frame(width: 4, height: 7)
                }.offset(x: paused ? 0 : 5, y: -2)
                Circle().trim(from: 0.05, to: 0.45).stroke(lineWidth: 1.6)
                    .frame(width: 9, height: 9).offset(x: paused ? 0 : 5, y: 4)
            }.foregroundStyle(Color(red: 0.21, green: 0.12, blue: 0.04))
                .rotationEffect(.degrees(paused ? -18 : 6)).offset(x: 13, y: -2)
                .animation(animate ? .spring(duration: 0.4) : nil, value: paused)
        }.offset(y: wave * 2)
    }
}

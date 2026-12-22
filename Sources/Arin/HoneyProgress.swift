import SwiftUI

struct HoneyProgress: View {
    let fraction: Double
    let paused: Bool
    @AppStorage("showBee") private var showBee = true
    @AppStorage("motion") private var motion = Motion.lively
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let value = min(1, max(0, fraction))
        let animate = !reduced && motion != .off
        HStack(alignment: .bottom, spacing: 12) {
            if showBee {
                RoundedRectangle(cornerRadius: 9).fill(.thinMaterial)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(.orange.gradient).frame(height: 34 * value)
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
                    Capsule().fill(Color.accentColor.gradient).frame(width: width * value, height: 9)
                    if showBee {
                        let x = min(max(0, width - 110), max(0, width * value - 94))
                        BeeSprite(pose: paused ? .wait : .sweep, playing: true)
                            .frame(width: 110, height: 110)
                            .overlay(alignment: .bottomLeading) {
                                if !paused && animate {
                                    Image(systemName: "sparkles").foregroundStyle(.yellow)
                                        .offset(x: 7, y: -16)
                                    ForEach(0..<3) { i in
                                        Circle().fill(.secondary).frame(width: 3)
                                            .offset(x: 97 + Double(i)*5, y: -3 * abs(sin(value*60 + Double(i))))
                                    }
                                }
                            }
                            .offset(x: animate ? x : (width-110)/2, y: 5)
                            .animation(animate ? .linear(duration: 0.05) : nil, value: value)
                    }
                }.frame(maxHeight: .infinity, alignment: .bottom)
            }
            Text("%\(Int((value * 100).rounded()))").monospacedDigit().bold().frame(width: 48)
        }.frame(height: showBee ? 102 : 22)
        .accessibilityElement(children: .ignore).accessibilityLabel("Örnek ilerleme")
        .accessibilityValue("%\(Int((value * 100).rounded()))")
    }
}

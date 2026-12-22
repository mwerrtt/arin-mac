import SwiftUI

struct HoneyProgress: View {
    let fraction: Double
    let paused: Bool
    var shielding = false
    let segments: [Color]
    let weights: [Int64]
    @AppStorage("showBee") private var showBee = true
    @AppStorage("motion") private var motion = Motion.lively
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let value = min(1, max(0, fraction))
        let animate = !reduced && motion != .off && !ProcessInfo.processInfo.isLowPowerModeEnabled
        HStack(alignment: .bottom, spacing: 12) {
            GeometryReader { bounds in
                let width = bounds.size.width
                let usable = max(0, width - 4 * CGFloat(max(0, segments.count - 1)))
                let total = max(1, weights.reduce(0, +))
                ZStack(alignment: .bottomLeading) {
                    HStack(spacing: 4) {
                        ForEach(segments.indices, id: \.self) { i in
                            Capsule().fill(segments[i]).frame(width: usable * CGFloat(weights[i]) / CGFloat(total), height: 9)
                        }
                    }.accessibilityHidden(true)
                    if showBee {
                        let x = min(max(0, width - 110), max(0, width * value - 94))
                        BeeSprite(pose: paused || shielding ? .wait : .sweep, playing: animate)
                            .frame(width: 110, height: 110)
                            .overlay(alignment: .bottomLeading) {
                                if shielding {
                                    Image(systemName: "checkmark.shield.fill").font(.title).foregroundStyle(.mint)
                                        .offset(x: 73, y: -20)
                                } else if !paused && animate {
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

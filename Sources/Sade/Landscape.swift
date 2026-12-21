import SwiftUI

extension Color {
    init(hex: Int) {
        self.init(red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255)
    }
    static let pine = Color(hex: 0x096452)
    static let ink = Color(hex: 0x162E30)
    static let muted = Color(hex: 0x536B6B)
    static let mist = Color(hex: 0xF5F8F7)
}

struct Landscape: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width / 760, y: size.height / 190)
            let sky = Path(CGRect(x: 0, y: 0, width: 760, height: 190))
            ctx.fill(sky, with: .linearGradient(Gradient(colors: [Color(hex: 0xBCE5DE), Color(hex: 0xFFEFCD)]),
                                                startPoint: .zero, endPoint: CGPoint(x: 0, y: 147)))
            ctx.fill(Path(ellipseIn: CGRect(x: 531, y: 31, width: 67, height: 67)), with: .color(Color(hex: 0xFFBD7A)))
            func ridge(_ points: [CGPoint], _ color: Int) {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: 191))
                path.addLines(points)
                path.addLine(to: CGPoint(x: 760, y: 191))
                path.closeSubpath()
                ctx.fill(path, with: .color(Color(hex: color)))
            }
            ridge([.init(x: 0,y: 165), .init(x: 334,y: 92), .init(x: 390,y: 102), .init(x: 467,y: 70),
                   .init(x: 490,y: 73), .init(x: 538,y: 96), .init(x: 564,y: 90), .init(x: 592,y: 96),
                   .init(x: 686,y: 46), .init(x: 760,y: 68)], 0x9ECEBE)
            ridge([.init(x: 0,y: 180), .init(x: 374,y: 116), .init(x: 440,y: 95), .init(x: 477,y: 104),
                   .init(x: 520,y: 122), .init(x: 607,y: 98), .init(x: 644,y: 88), .init(x: 684,y: 90),
                   .init(x: 760,y: 61)], 0x64AE9E)
            func forest(_ start: CGFloat, _ rise: CGFloat, _ height: CGFloat, _ color: Int) {
                var trees = Path()
                for i in 0...210 {
                    let t = CGFloat(i) / 210
                    let x = start + t * (770 - start)
                    let y = 192 - rise * t * t + 3 * sin(12 * t)
                    let h = (0.18 + 0.82 * t) * height * (0.3 + 0.7 * abs(sin(CGFloat(i * 523))))
                    let w = h * 0.20
                    trees.move(to: .init(x: x - w, y: y))
                    trees.addLine(to: .init(x: x, y: y - h))
                    trees.addLine(to: .init(x: x + w, y: y))
                    trees.addLine(to: .init(x: x + w, y: 194))
                    trees.addLine(to: .init(x: x - w, y: 194))
                    trees.closeSubpath()
                }
                ctx.fill(trees, with: .color(Color(hex: color)), style: FillStyle(antialiased: true))
            }
            forest(250, 93, 25, 0x368B7D)
            forest(400, 69, 44, 0x18665F)
            forest(540, 36, 106, 0x0D4445)
            for (x,y) in [(470,39), (489,29), (503,44)] {
                var wing = Path()
                wing.move(to: CGPoint(x: x-6, y: y-2))
                wing.addQuadCurve(to: CGPoint(x: x, y: y+1), control: CGPoint(x: x-2,y: y-2))
                wing.addQuadCurve(to: CGPoint(x: x+6,y: y-3), control: CGPoint(x: x+2,y: y-3))
                ctx.stroke(wing, with: .color(.pine), lineWidth: 1.4)
            }
            let fog = Color(hex: 0xE1F3EA)
            ctx.fill(sky, with: .linearGradient(Gradient(colors: [fog, fog.opacity(0)]),
                                                startPoint: CGPoint(x: 280, y: 0), endPoint: CGPoint(x: 513,y: 0)))
        }.accessibilityHidden(true)
    }
}

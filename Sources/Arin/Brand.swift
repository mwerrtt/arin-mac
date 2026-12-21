import SwiftUI

struct WingMark: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 80, y: size.height / 48)
            let gold = Gradient(colors: [Color(red: 1, green: 0.84, blue: 0.38),
                                         Color(red: 0.94, green: 0.60, blue: 0.09)])
            var wing = Path()
            wing.move(to: CGPoint(x: 33, y: 16))
            wing.addCurve(to: CGPoint(x: 2, y: 7), control1: CGPoint(x: 23, y: 3), control2: CGPoint(x: 7,y: -4))
            wing.addCurve(to: CGPoint(x: 26, y: 31), control1: CGPoint(x: -4, y: 20), control2: CGPoint(x: 15, y: 30))
            wing.closeSubpath()
            wing.addPath(wing, transform: CGAffineTransform(a: -1,b: 0,c: 0,d: 1,tx: 80,ty: 0))
            context.fill(wing, with: .linearGradient(gold, startPoint: .zero, endPoint: CGPoint(x: 0, y: 31)))
            var letter = Path()
            letter.move(to: CGPoint(x: 22, y: 43))
            letter.addLine(to: CGPoint(x: 40, y: 6))
            letter.addLine(to: CGPoint(x: 58, y: 43))
            letter.move(to: CGPoint(x: 30, y: 28))
            letter.addLine(to: CGPoint(x: 50, y: 28))
            context.stroke(letter, with: .foreground, style: StrokeStyle(lineWidth: 6.4, lineCap: .round, lineJoin: .round))
        }.aspectRatio(80 / 48, contentMode: .fit)
    }
}

struct DockIcon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 194, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.26), Color(white: 0.07)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: 194, style: .continuous).stroke(.white.opacity(0.3), lineWidth: 4))
                .frame(width: 820, height: 820).shadow(color: .black.opacity(0.35), radius: 20, y: 12)
            WingMark().foregroundStyle(.white).frame(width: 700, height: 420).offset(y: 18)
        }.frame(width: 1024, height: 1024)
    }
}

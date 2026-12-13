import SwiftUI

/// LGplayer 品牌图标（1:1 复刻安卓 ic_lg_brand_icon：深黑底 + 白色 LG + 流光斜线 + 星芒）。
struct LgBrandIconView: View {
    var size: CGFloat = 64
    var cornerRadius: CGFloat? = nil

    var body: some View {
        let radius = cornerRadius ?? (size * 15.0 / 64.0)
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(hex: 0x161822), Color(hex: 0x090A0F)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            Canvas { context, canvasSize in
                let w = canvasSize.width
                let h = canvasSize.height

                // L 字母
                var lPath = Path()
                lPath.addRoundedRect(in: CGRect(x: w * 0.21, y: h * 0.27, width: w * 0.11, height: h * 0.44), cornerSize: CGSize(width: w * 0.03, height: w * 0.03))
                lPath.addRoundedRect(in: CGRect(x: w * 0.21, y: h * 0.61, width: w * 0.25, height: h * 0.10), cornerSize: CGSize(width: w * 0.03, height: w * 0.03))
                context.fill(lPath, with: .color(.white))

                // G 字母主体（圆弧 + 横杠）
                var gPath = Path()
                let gCenter = CGPoint(x: w * 0.64, y: h * 0.50)
                let gRadius = w * 0.17
                gPath.addArc(center: gCenter, radius: gRadius, startAngle: .degrees(30), endAngle: .degrees(330), clockwise: false)
                context.stroke(gPath, with: .color(.white), style: StrokeStyle(lineWidth: w * 0.105, lineCap: .round))

                var gBar = Path()
                gBar.move(to: CGPoint(x: w * 0.64, y: h * 0.52))
                gBar.addLine(to: CGPoint(x: w * 0.79, y: h * 0.52))
                context.stroke(gBar, with: .color(.white), style: StrokeStyle(lineWidth: w * 0.095, lineCap: .round))

                // 流光斜线（蓝→紫→粉）
                var streak = Path()
                streak.move(to: CGPoint(x: w * 0.16, y: h * 0.78))
                streak.addQuadCurve(
                    to: CGPoint(x: w * 0.83, y: h * 0.20),
                    control: CGPoint(x: w * 0.54, y: h * 0.60)
                )
                context.stroke(
                    streak,
                    with: .linearGradient(
                        Gradient(colors: LgColors.liuguangColors),
                        startPoint: CGPoint(x: w * 0.16, y: h * 0.78),
                        endPoint: CGPoint(x: w * 0.83, y: h * 0.20)
                    ),
                    style: StrokeStyle(lineWidth: w * 0.065, lineCap: .round)
                )

                // 右上星芒
                let sx = w * 0.83
                let sy = h * 0.20
                let sr = w * 0.09
                var star = Path()
                star.move(to: CGPoint(x: sx, y: sy - sr))
                star.addLine(to: CGPoint(x: sx + sr * 0.28, y: sy - sr * 0.28))
                star.addLine(to: CGPoint(x: sx + sr, y: sy))
                star.addLine(to: CGPoint(x: sx + sr * 0.28, y: sy + sr * 0.28))
                star.addLine(to: CGPoint(x: sx, y: sy + sr))
                star.addLine(to: CGPoint(x: sx - sr * 0.28, y: sy + sr * 0.28))
                star.addLine(to: CGPoint(x: sx - sr, y: sy))
                star.addLine(to: CGPoint(x: sx - sr * 0.28, y: sy - sr * 0.28))
                star.closeSubpath()
                context.fill(star, with: .color(Color(hex: 0xFFB8D2)))
            }
        }
        .frame(width: size, height: size)
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        }
        .shadow(color: Color.black.opacity(0.50), radius: 14, x: 0, y: 6)
    }
}

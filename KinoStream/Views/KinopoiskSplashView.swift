import SwiftUI

/// Анимация запуска в стиле Кинопоиска: три оранжево-янтарных шеврона логотипа
/// последовательно выезжают слева направо, появляется надпись KinoStream,
/// затем экран плавно растворяется.
struct KinopoiskSplashView: View {
    let onFinished: () -> Void

    @State private var p1: CGFloat = 0
    @State private var p2: CGFloat = 0
    @State private var p3: CGFloat = 0
    @State private var glow: CGFloat = 0
    @State private var textP: CGFloat = 0
    @State private var exitAlpha: Double = 1
    @State private var exitScale: CGFloat = 1

    var body: some View {
        ZStack {
            Color(red: 0.027, green: 0.027, blue: 0.031)
                .ignoresSafeArea()

            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(red: 1.0, green: 0.34, blue: 0.0).opacity(0.32 * glow),
                            Color(red: 1.0, green: 0.48, blue: 0.0).opacity(0.08 * glow),
                            .clear
                        ],
                        center: .center,
                        startRadius: 10,
                        endRadius: 180
                    )
                )
                .frame(width: 360, height: 360)
                .scaleEffect(0.65 + 0.35 * glow)

            VStack(spacing: 18) {
                ZStack {
                    // Часть 1: левый блок с тремя отверстиями киноплёнки
                    LeftFilmShape()
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 1.0, green: 0.24, blue: 0.0), Color(red: 1.0, green: 0.48, blue: 0.0)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            style: FillStyle(eoFill: true)
                        )
                        .opacity(p1)
                        .offset(x: (1 - p1) * -28)
                        .scaleEffect(0.84 + 0.16 * p1)

                    // Часть 2: средний шеврон
                    MidChevronShape()
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 1.0, green: 0.37, blue: 0.0), Color(red: 1.0, green: 0.60, blue: 0.0)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .opacity(p2)
                        .offset(x: (1 - p2) * -28)
                        .scaleEffect(0.84 + 0.16 * p2)

                    // Часть 3: правый наконечник Play
                    RightTipShape()
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 1.0, green: 0.52, blue: 0.0), Color(red: 1.0, green: 0.72, blue: 0.0)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .opacity(p3)
                        .offset(x: (1 - p3) * -28)
                        .scaleEffect(0.84 + 0.16 * p3)
                }
                .frame(width: 128, height: 128)
                .shadow(color: Color(red: 1.0, green: 0.35, blue: 0.0).opacity(0.35), radius: 22, x: 0, y: 10)

                (Text("Kino").foregroundColor(Color(white: 0.96)) + Text("Stream").foregroundColor(KPTheme.accentOrangeLight))
                    .font(.system(size: 32, weight: .heavy))
                    .opacity(textP)
                    .offset(y: (1 - textP) * 12)
            }
        }
        .opacity(exitAlpha)
        .scaleEffect(exitScale)
        .onAppear {
            withAnimation(.easeOut(duration: 0.9)) { glow = 1 }
            withAnimation(.spring(response: 0.52, dampingFraction: 0.78).delay(0.05)) { p1 = 1 }
            withAnimation(.spring(response: 0.52, dampingFraction: 0.78).delay(0.20)) { p2 = 1 }
            withAnimation(.spring(response: 0.52, dampingFraction: 0.78).delay(0.35)) { p3 = 1 }
            withAnimation(.easeOut(duration: 0.45).delay(0.46)) { textP = 1 }

            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                withAnimation(.easeInOut(duration: 0.4)) {
                    exitAlpha = 0
                    exitScale = 1.06
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) {
                    onFinished()
                }
            }
        }
    }
}

private struct LeftFilmShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 200.0
        var path = Path()
        path.move(to: CGPoint(x: 36 * s, y: 42 * s))
        path.addCurve(to: CGPoint(x: 52 * s, y: 28 * s), control1: CGPoint(x: 36 * s, y: 33 * s), control2: CGPoint(x: 43 * s, y: 26 * s))
        path.addLine(to: CGPoint(x: 66 * s, y: 36 * s))
        path.addLine(to: CGPoint(x: 98 * s, y: 100 * s))
        path.addLine(to: CGPoint(x: 66 * s, y: 164 * s))
        path.addLine(to: CGPoint(x: 52 * s, y: 172 * s))
        path.addCurve(to: CGPoint(x: 36 * s, y: 158 * s), control1: CGPoint(x: 43 * s, y: 174 * s), control2: CGPoint(x: 36 * s, y: 167 * s))
        path.closeSubpath()

        // Перфорация (вычитается с even-odd через отдельные сабпути)
        for y in [57.0, 92.0, 127.0] {
            path.addRoundedRect(
                in: CGRect(x: 46 * s, y: y * s, width: 16 * s, height: 16 * s),
                cornerSize: CGSize(width: 2 * s, height: 2 * s)
            )
        }
        return path
    }
}

private struct MidChevronShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 200.0
        var path = Path()
        path.move(to: CGPoint(x: 77 * s, y: 33 * s))
        path.addLine(to: CGPoint(x: 103 * s, y: 48 * s))
        path.addLine(to: CGPoint(x: 131 * s, y: 100 * s))
        path.addLine(to: CGPoint(x: 103 * s, y: 152 * s))
        path.addLine(to: CGPoint(x: 77 * s, y: 167 * s))
        path.addLine(to: CGPoint(x: 109 * s, y: 100 * s))
        path.closeSubpath()
        return path
    }
}

private struct RightTipShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 200.0
        var path = Path()
        path.move(to: CGPoint(x: 114 * s, y: 55 * s))
        path.addLine(to: CGPoint(x: 168 * s, y: 89 * s))
        path.addCurve(to: CGPoint(x: 168 * s, y: 111 * s), control1: CGPoint(x: 176 * s, y: 94 * s), control2: CGPoint(x: 176 * s, y: 106 * s))
        path.addLine(to: CGPoint(x: 114 * s, y: 145 * s))
        path.addLine(to: CGPoint(x: 139 * s, y: 100 * s))
        path.closeSubpath()
        return path
    }
}

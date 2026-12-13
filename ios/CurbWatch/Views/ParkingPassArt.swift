import SwiftUI

/// A parking bay viewed from above. The compact banner leaves extra room for the title.
struct ParkingPassArt: View {
    let plan: PreviewPlan
    var banner = false

    var body: some View {
        Canvas { context, size in
            let width = size.width
            let height = banner ? size.height : size.height - 50
            let bounds = Path(CGRect(origin: .zero, size: size))
            let asphalt = Color(red: 0.045, green: 0.075, blue: 0.18)
            context.fill(bounds, with: .color(asphalt))
            context.drawLayer { lot in
                lot.clip(to: Path(CGRect(x: 0, y: 0, width: width, height: height)))
                lot.fill(bounds, with: .linearGradient(
                    Gradient(colors: [asphalt, plan.tint, plan.accent]),
                    startPoint: CGPoint(x: width * 0.15, y: height),
                    endPoint: CGPoint(x: width, y: 0)))

                // Lay out the same stall in either aspect ratio.
                let scale = min(height / 154, width / (banner ? 378 : 306))
                lot.translateBy(x: width * (banner ? 0.81 : 0.74), y: height * 0.51)
                lot.rotate(by: .degrees(22))
                lot.scaleBy(x: scale, y: scale)
                for x in [-138, -46, 46, 138] {
                    let stripe = CGRect(x: x - 2, y: -250, width: 4, height: 316)
                    lot.fill(Path(roundedRect: stripe, cornerRadius: 2), with: .color(.white.opacity(0.85)))
                }
                // Striped access aisle next to the parking space.
                for y in stride(from: -170, to: 65, by: 19) {
                    var paint = Path()
                    paint.move(to: CGPoint(x: 48, y: y))
                    paint.addLine(to: CGPoint(x: 137, y: y - 60))
                    lot.stroke(paint, with: .color(.white.opacity(0.26)), lineWidth: 5)
                }
                for x in [-92, 0, 92] {
                    let stop = CGRect(x: x - 29, y: -72, width: 58, height: 7)
                    lot.fill(Path(roundedRect: stop.offsetBy(dx: 0, dy: 3), cornerRadius: 2), with: .color(asphalt.opacity(0.6)))
                    lot.fill(Path(roundedRect: stop, cornerRadius: 2), with: .color(.yellow))
                }
                ParkedCarArt(plan: plan).draw(in: &lot, ink: asphalt)
            }
            // Fade the empty bays behind the lettering.
            context.fill(bounds, with: .linearGradient(
                Gradient(colors: [asphalt, asphalt.opacity(0.82), .clear]),
                startPoint: CGPoint(x: width * (banner ? 0.34 : 0.1), y: 0),
                endPoint: CGPoint(x: width * (banner ? 0.72 : 0.54), y: 0)))
        }
        .accessibilityHidden(true)
    }
}

/// The same overhead illustration at pass and avatar sizes.
struct ParkedCarArt {
    let plan: PreviewPlan

    func draw(in context: inout GraphicsContext, ink: Color) {
        let cabin = Color(red: 0.06, green: 0.13, blue: 0.23)
        let paint: Color = switch plan {
        case .free: .white
        case .plus: Color(red: 1, green: 0.24, blue: 0.12)
        case .family: Color(red: 0.36, green: 0.93, blue: 1)
        }
        let body = Path(roundedRect: CGRect(x: -27, y: -55, width: 54, height: 110),
                        cornerRadius: plan == .family ? 12 : 18)
        context.drawLayer { shadow in
            shadow.addFilter(.blur(radius: 3))
            shadow.fill(body.offsetBy(dx: 5, dy: 6), with: .color(ink.opacity(0.68)))
        }
        context.fill(body, with: .linearGradient(
            Gradient(colors: [paint, paint.mix(with: .white, by: 0.42), paint, paint.mix(with: ink, by: 0.45)]),
            startPoint: CGPoint(x: -26, y: 0), endPoint: CGPoint(x: 27, y: 0)))
        context.stroke(body, with: .color(.white.opacity(0.45)), lineWidth: 1)

        func detail(_ rect: CGRect, radius: CGFloat, color: Color) {
            context.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(color))
        }
        for side: CGFloat in [-1, 1] {
            detail(CGRect(x: side * 27 - 5, y: -14, width: 10, height: 6), radius: 3, color: paint)
            detail(CGRect(x: side * 17 - 5, y: -50, width: 10, height: 4), radius: 2, color: .white)
            detail(CGRect(x: side * 16 - 6, y: 47, width: 12, height: 5), radius: 2, color: .red)
        }
        detail(CGRect(x: -22, y: -28, width: 44, height: 68), radius: 12, color: cabin)
        detail(CGRect(x: -18, y: -9, width: 36, height: 35), radius: 6, color: paint)
        detail(CGRect(x: -8, y: -54, width: 16, height: 3), radius: 1.5, color: ink)
        detail(CGRect(x: -6, y: 50, width: 12, height: 3), radius: 1, color: .yellow)
        // Each pass has a different model, from a compact to a coupe and a roof-rack SUV.
        switch plan {
        case .free:
            detail(CGRect(x: -14, y: -5, width: 28, height: 19), radius: 4, color: cabin)
        case .plus:
            for x: CGFloat in [-6, 1] {
                for (y, height): (CGFloat, CGFloat) in [(-51, 23), (-9, 35), (40, 9)] {
                    detail(CGRect(x: x, y: y, width: 5, height: height), radius: 0, color: .white)
                }
            }
        case .family:
            for x: CGFloat in [-16, 13] {
                detail(CGRect(x: x, y: -8, width: 3, height: 34), radius: 1.5, color: cabin)
            }
            for y: CGFloat in [-2, 18] {
                detail(CGRect(x: -19, y: y, width: 38, height: 3), radius: 1, color: cabin)
            }
        }
        var reflection = Path()
        reflection.move(to: CGPoint(x: -20, y: -13))
        reflection.addQuadCurve(to: CGPoint(x: -9, y: -26), control: CGPoint(x: -20, y: -26))
        reflection.addLine(to: CGPoint(x: 13, y: -26))
        reflection.addLine(to: CGPoint(x: -6, y: -13))
        context.fill(reflection, with: .color(.white.opacity(0.2)))
    }
}

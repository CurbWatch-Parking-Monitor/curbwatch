import SwiftUI

struct ProfileAvatar: View {
    let avatar: DriverProfile.Avatar
    let size: CGFloat

    var body: some View {
        Group {
            switch avatar {
            case .icon(let icon):
                ParkingBadge(icon: icon)
            case .photo(let data):
                if let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    placeholder
                }
            case .person:
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        Image(systemName: "person.fill")
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.tint)
    }
}

/// Original miniature parking illustrations, drawn in a 100-point circle.
private struct ParkingBadge: View {
    let icon: ParkingIcon

    private var base: Color {
        switch icon {
        case .coupe: Color(red: 0.86, green: 0.27, blue: 0.19)
        case .compact: .teal
        case .suv: .purple
        case .meter: .mint
        case .cone: .indigo
        case .sign: .cyan
        case .ticket: .orange
        case .garage: .pink
        case .keys: .yellow
        case .barrier: .blue
        }
    }

    var body: some View {
        let color = base
        let ink = Color(red: 0.05, green: 0.09, blue: 0.21)
        Canvas { ctx, size in
            let scale = size.width / 100
            ctx.scaleBy(x: scale, y: scale)
            ctx.fill(Path(CGRect(x: 0, y: 0, width: 100, height: 100)), with: .linearGradient(
                Gradient(colors: [color.mix(with: .white, by: 0.36), color, color.mix(with: ink, by: 0.75)]),
                startPoint: .zero, endPoint: CGPoint(x: 80, y: 100)))
            ctx.translateBy(x: 50, y: 50)
            ctx.drawLayer { art in
                art.addFilter(.shadow(color: ink.opacity(0.34), radius: 3, x: 1, y: 4))
                draw(in: &art, ink: ink)
            }
        }
    }

    private func draw(in context: inout GraphicsContext, ink: Color) {
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ color: Color) {
            context.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r), with: .color(color))
        }
        func polygon(_ points: [CGPoint], _ color: Color) {
            var path = Path()
            path.addLines(points)
            path.closeSubpath()
            context.fill(path, with: .color(color))
        }
        let orange = Color(red: 1, green: 0.32, blue: 0.08)
        let blue = Color(red: 0.05, green: 0.30, blue: 0.78)
        switch icon {
        case .coupe, .compact, .suv:
            context.rotate(by: .degrees(icon == .compact ? -20 : 21))
            context.scaleBy(x: 0.69, y: 0.69)
            for x: CGFloat in [-49, 44] { box(x, -60, 5, 120, 2, .white.opacity(0.75)) }
            let plan: PreviewPlan = icon == .compact ? .free : icon == .suv ? .family : .plus
            ParkedCarArt(plan: plan).draw(in: &context, ink: ink)
        case .meter:
            context.rotate(by: .degrees(9))
            box(-6, 8, 12, 50, 3, ink)
            box(-24, -35, 48, 61, 17, ink)
            box(-20, -31, 40, 38, 14, .white)
            box(-16, -27, 32, 30, 12, blue)
            box(-10, -16, 20, 12, 4, .mint)
            box(-10, 12, 20, 5, 2, .yellow)
        case .cone:
            context.rotate(by: .degrees(-11))
            box(-35, 23, 70, 12, 5, ink)
            box(-32, 20, 64, 8, 4, orange)
            polygon([.init(x: -24, y: 21), .init(x: -5, y: -35), .init(x: 5, y: -35), .init(x: 24, y: 21)], orange)
            for y: CGFloat in [-20, 1] {
                let w = 5 + (y + 35) * 19 / 56
                polygon([.init(x: -w, y: y), .init(x: w, y: y), .init(x: w + 3.4, y: y + 10),
                         .init(x: -w - 3.4, y: y + 10)], .white)
            }
        case .sign:
            context.rotate(by: .degrees(-9))
            box(-5, 11, 10, 50, 2, ink)
            box(-29, -35, 58, 58, 11, .white)
            box(-25, -31, 50, 50, 8, blue)
            context.draw(Text(verbatim: "P").font(.system(size: 42, weight: .black, design: .rounded))
                .foregroundStyle(.white), at: CGPoint(x: 0, y: -6))
        case .ticket:
            context.rotate(by: .degrees(-19))
            box(-25, -34, 50, 68, 5, .white)
            box(-25, -34, 50, 17, 4, ink)
            box(-17, -10, 34, 5, 2, orange)
            box(-17, 0, 23, 4, 2, ink.opacity(0.5))
            for x in stride(from: -17, to: 18, by: 5) {
                box(CGFloat(x), 13, x.isMultiple(of: 2) ? 4 : 2, 13, 0, ink)
            }
        case .garage:
            box(-30, -13, 60, 43, 3, .white)
            box(-23, -7, 46, 37, 2, ink)
            for y: CGFloat in [-4, 4, 12] { box(-20, y, 40, 5, 1, .cyan) }
            polygon([.init(x: -40, y: -10), .init(x: 0, y: -36), .init(x: 40, y: -10)], ink)
            box(-6, -22, 12, 7, 2, .yellow)
        case .keys:
            context.rotate(by: .degrees(29))
            box(-6, 0, 12, 39, 2, .white)
            for y: CGFloat in [19, 29] { box(4, y, 9, 7, 2, .white) }
            box(-21, -37, 42, 47, 11, ink)
            box(-10, -31, 20, 6, 3, .yellow)
            box(-11, -17, 22, 7, 3, .white)
            box(-11, -5, 22, 7, 3, orange)
        case .barrier:
            box(-33, -8, 20, 41, 4, ink)
            box(-30, 8, 14, 19, 2, .yellow)
            context.translateBy(x: -23, y: -7)
            context.rotate(by: .degrees(-25))
            box(-7, -7, 71, 14, 4, .white)
            for x: CGFloat in [9, 26, 43] { box(x, -7, 9, 14, 0, .red) }
            box(-6, -6, 12, 12, 6, ink)
        }
    }
}

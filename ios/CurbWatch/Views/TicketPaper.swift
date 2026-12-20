import SwiftUI

/// A quiet glass surface keeps the weekly snapshot legible over the sky.
struct TicketPaper: View {
    let color: Color
    let stub: CGFloat
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let ticket = SnapshotTicket(stub: stub, mirrored: direction == .rightToLeft)
        ZStack {
            ticket.fill(LeaderboardPalette.slate.opacity(opaque ? 1 : 0.44))
            ticket.fill(LinearGradient(colors: [color.opacity(0.15), .white.opacity(0.055), .white.opacity(0.025)],
                                       startPoint: .leading, endPoint: .trailing))
            ticket.stroke(LinearGradient(colors: [color.opacity(0.32), .white.opacity(0.12)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.85)
            GeometryReader { proxy in
                ticket.perforation(in: CGRect(origin: .zero, size: proxy.size))
                    .stroke(color.opacity(0.38), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
    }
}

/// A pair of punched notches marks the perforation between the stub and the body.
private struct SnapshotTicket: Shape {
    let stub: CGFloat
    let mirrored: Bool

    private func seam(in rect: CGRect) -> CGFloat {
        mirrored ? rect.maxX - stub : rect.minX + stub
    }

    func perforation(in rect: CGRect) -> Path {
        let x = seam(in: rect)
        var line = Path()
        line.move(to: CGPoint(x: x, y: rect.minY + 8))
        line.addLine(to: CGPoint(x: x, y: rect.maxY - 8))
        return line
    }

    func path(in rect: CGRect) -> Path {
        let x = seam(in: rect)
        var holes = Path()
        for y in [rect.minY, rect.maxY] {
            holes.addEllipse(in: CGRect(x: x - 4, y: y - 4, width: 8, height: 8))
        }
        return RoundedRectangle(cornerRadius: 17).path(in: rect).subtracting(holes)
    }
}

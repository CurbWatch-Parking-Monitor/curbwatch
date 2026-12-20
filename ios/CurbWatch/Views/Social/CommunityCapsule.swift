import SwiftUI

/// The small illustrated controls in Discover and the garage share the same glass,
/// touch target and text metrics. Only a pair of shortcuts fills its columns.
struct CommunityCapsule<Artwork: View>: View {
    let title: LocalizedStringKey
    var fillsWidth = false
    var indicator = "chevron.forward"
    @ViewBuilder var artwork: Artwork
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: fillsWidth ? 8 : 10) {
            artwork
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
            Text(title)
                .font(.callout.weight(.semibold))
                .minimumScaleFactor(fillsWidth ? 0.9 : 1)
                .fixedSize(horizontal: false, vertical: true)
            Image(systemName: indicator)
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.leading, fillsWidth ? 11 : 14)
        .padding(.trailing, fillsWidth ? 14 : 17)
        .padding(.vertical, 9)
        .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: PanelMetrics.communityButtonHeight)
        .contentShape(.capsule)
        .glassEffect(.regular.interactive(isEnabled), in: .capsule)
    }
}

/// Two slightly fanned profile photos, small enough for a capsule.
struct FriendCards: View {
    var body: some View {
        ZStack {
            PortraitCard(color: .mint)
                .rotationEffect(.degrees(12))
                .offset(x: 4, y: -2)
            PortraitCard(color: .blue)
                .rotationEffect(.degrees(-10))
                .shadow(color: .black.opacity(0.22), radius: 1, x: 1)
                .offset(x: -4, y: 2)
        }
    }
}

private struct PortraitCard: View {
    let color: Color

    var body: some View {
        Image(systemName: "person.fill")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 17, height: 20)
            .background(color.gradient, in: .rect(cornerRadius: 4))
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.34), lineWidth: 0.7) }
    }
}

/// A tiny year-end receipt tied with a gold ribbon.
struct WrappedReceipt: View {
    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 2) {
                Capsule().frame(width: 12, height: 2)
                Capsule().frame(width: 8, height: 1.5)
            }
            .foregroundStyle(.white)
            .offset(y: -5)
            .frame(width: 18, height: 23)
            .background(.indigo.gradient, in: ReceiptShape())
            .overlay {
                ZStack {
                    Rectangle().fill(.yellow.gradient).frame(width: 18, height: 3)
                    HStack(spacing: -1) {
                        Ellipse().stroke(lineWidth: 1.3).rotationEffect(.degrees(30))
                        Ellipse().stroke(lineWidth: 1.3).rotationEffect(.degrees(-30))
                    }
                    .frame(width: 11, height: 4)
                    .foregroundStyle(.yellow)
                    .offset(y: -2)
                }
                .offset(y: 3)
            }
            .rotationEffect(.degrees(-10))
            Image(systemName: "sparkle")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.yellow)
                .offset(x: 9, y: -9)
        }
    }
}

import CoreText
import SwiftUI
import UIKit

/// A license plate drawn natively, after New York's white plates: the state's name in blue
/// script across the top, the characters raised out of the metal in navy, "EMPIRE STATE"
/// along the foot (other states show their code there), two screws at the top and a raised
/// rim. It's lit from the top left and sits a little off the panel, like the fact cards.
///
/// It's a graphic, so it scales with its width, not with Dynamic Type; the text around it
/// carries the information at every size. Like paper in the fact cards, the plate stays a
/// plate in dark mode, dimmed as if in shade, and its ink keeps a fixed colour so it keeps its
/// contrast. Never glass.
///
/// One VoiceOver element: "License plate, A B C 1 2 3 4, New York".
struct PlateCard: View {
    enum Style { case hero, compact }

    let plate: String
    let state: PlateState?
    var theme: PlateTheme = .standard
    var style: Style = .hero

    /// The compact plate on shelves and in cards.
    static let compactSize = CGSize(width: 112, height: 56)

    var body: some View {
        Group {
            switch style {
            case .hero:
                PlateArt(plate: plate, state: state, theme: theme, isDetailed: true)
                    .aspectRatio(2, contentMode: .fit)
                    .frame(maxWidth: 320)
            case .compact:
                PlateArt(plate: plate, state: state, theme: theme, isDetailed: false)
                    .frame(width: Self.compactSize.width, height: Self.compactSize.height)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("License plate"))
        .accessibilityValue(Self.spokenPlate(plate, state: state))
    }

    /// "A B C 1 2 3 4, New York", spelled out so VoiceOver never reads "ABC" as a word or
    /// "1234" as a number.
    static func spokenPlate(_ plate: String, state: PlateState?) -> Text {
        let spelled = Text(verbatim: plate).speechSpellsOutCharacters()
        if let state {
            return Text("\(spelled), \(state.name)", comment: "VoiceOver: a plate's characters, then its state")
        }
        return Text("\(spelled), state not set", comment: "VoiceOver: a plate's characters when no state is saved")
    }
}

// MARK: - The metal

/// The plate itself, laid out in proportion to its height (a US plate is twice as wide as tall).
private struct PlateArt: View {
    let plate: String
    let state: PlateState?
    let theme: PlateTheme
    let isDetailed: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let h = size.height, w = size.width
            let ink = PlateInk(scheme, contrast, theme: theme)
            let hasFooter = isDetailed || theme == .virginia
            let shape = RoundedRectangle(cornerRadius: h * 0.09, style: .continuous)
            ZStack {
                // The blank, lit from the top left.
                shape.fill(ink.face)
                shape.fill(LinearGradient(stops: [
                    .init(color: .white.opacity(ink.dark ? 0.18 : 0.55), location: 0),
                    .init(color: .white.opacity(0), location: 0.5),
                    .init(color: .black.opacity(ink.dark ? 0.10 : 0.05), location: 1),
                ], startPoint: .topLeading, endPoint: .bottomTrailing))
                // The raised rim pressed into the metal: a navy line with a highlight above it.
                shape.inset(by: h * 0.055)
                    .stroke(.white.opacity(ink.dark ? 0.25 : 0.8), lineWidth: max(0.5, h * 0.012))
                    .offset(x: -h * 0.006, y: -h * 0.006)
                shape.inset(by: h * 0.055)
                    .stroke(ink.rim, lineWidth: max(1, h * 0.016))

                header(ink: ink, w: w, h: h)
                    .position(x: w / 2, y: h * (isDetailed ? 0.2 : 0.21))

                Embossed(text: plate, ink: ink, height: h)
                    .frame(width: w * 0.84, height: h * 0.5)
                    .position(x: w / 2, y: h * (hasFooter ? 0.55 : 0.6))

                if theme == .virginia {
                    VirginiaSlogan(height: h)
                        .position(x: w / 2, y: h * 0.835)
                } else if isDetailed {
                    footer(ink: ink, h: h)
                        .frame(width: w * 0.7)
                        .position(x: w / 2, y: h * 0.84)
                }

                Screw(diameter: h * 0.085)
                    .position(x: w * 0.19, y: h * 0.19)
                Screw(diameter: h * 0.085)
                    .position(x: w * 0.81, y: h * 0.19)
            }
            .clipShape(shape)
            .overlay { shape.stroke(.black.opacity(ink.dark ? 0.35 : 0.14), lineWidth: 0.5) }
            // A crisp contact shadow and a soft one: a white plate on the off-white panel.
            .shadow(color: .black.opacity(ink.dark ? 0.5 : 0.12), radius: 0.5, y: 0.5)
            .shadow(color: .black.opacity(ink.dark ? 0.35 : 0.10), radius: h * 0.04, y: h * 0.02)
        }
    }

    /// Keep the state name clear of the screws at both sizes.
    @ViewBuilder
    private func header(ink: PlateInk, w: CGFloat, h: CGFloat) -> some View {
        if theme == .virginia {
            Text(verbatim: "VIRGINIA")
                .font(.custom("TimesNewRomanPS-BoldMT", fixedSize: h * 0.17))
                .tracking(h * 0.012)
                .foregroundStyle(ink.script)
        } else if let state {
            Text(verbatim: state.name)
                .font(.system(size: h * 0.15, weight: .semibold, design: .serif).italic())
                .foregroundStyle(ink.script)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: w * 0.5)
        }
    }

    /// "EMPIRE STATE" on a New York plate, the state's code on another, and a note when no
    /// state is saved.
    @ViewBuilder
    private func footer(ink: PlateInk, h: CGFloat) -> some View {
        Group {
            if state == .newYork {
                Text("EMPIRE STATE", comment: "Printed along the foot of a drawn New York license plate")
            } else if let state {
                Text(verbatim: state.code)
            } else {
                Text("STATE NOT SET", comment: "Printed along the foot of a drawn license plate with no state")
            }
        }
        .font(.system(size: h * 0.075, weight: .bold).width(.expanded))
        .tracking(h * 0.02)
        .foregroundStyle(ink.characters.opacity(0.85))
        .lineLimit(1)
        .minimumScaleFactor(0.5)
    }
}

/// Draw the heart separately so it stays red even on the small garage card.
private struct VirginiaSlogan: View {
    let height: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Text(verbatim: "VIRGINIA IS FOR L")
            Image(systemName: "heart.fill")
                .resizable()
                .frame(width: height * 0.095, height: height * 0.086)
                .foregroundStyle(Color(red: 0.86, green: 0.07, blue: 0.15))
            Text(verbatim: "VERS")
        }
        .font(.system(size: height * 0.104, weight: .black).width(.condensed))
        .foregroundStyle(Color(white: 0.09))
        .environment(\.layoutDirection, .leftToRight)
        .fixedSize()
    }
}

/// The characters, stamped up out of the metal: a highlight along their top-left edges and a
/// shadow along the bottom right. The zero is slashed and the I has serifs, so a plate typed or
/// scanned with 0 for O or 1 for I (the mistakes the Add form warns about) looks different
/// from the right one.
private struct Embossed: View {
    let text: String
    let ink: PlateInk
    let height: CGFloat

    var body: some View {
        let step = max(0.5, height * 0.007)
        Text(verbatim: text)
            .font(Self.font(size: height * 0.44))
            .tracking(height * 0.012)
            .foregroundStyle(ink.characters)
            .lineLimit(1)
            .minimumScaleFactor(0.35)
            .shadow(color: .white.opacity(ink.dark ? 0.3 : 0.9), radius: 0, x: -step, y: -step)
            .shadow(color: .black.opacity(ink.dark ? 0.55 : 0.32), radius: step, x: step * 1.2, y: step * 1.8)
    }

    /// Heavy condensed SF with even-width digits, a slashed zero and a serifed capital I (SF's
    /// own character variants), so O and 0, I and 1 never look alike. A graphic's font: it
    /// follows the plate's size, not Dynamic Type.
    static func font(size: CGFloat) -> Font {
        let base = UIFont.systemFont(ofSize: size, weight: .heavy, width: .condensed) as CTFont
        let features: [[CFString: Any]] = [
            [kCTFontOpenTypeFeatureTag: "tnum" as CFString, kCTFontOpenTypeFeatureValue: 1],
            [kCTFontOpenTypeFeatureTag: "cv08" as CFString, kCTFontOpenTypeFeatureValue: 1],
            [kCTFontOpenTypeFeatureTag: "cv05" as CFString, kCTFontOpenTypeFeatureValue: 1],
        ]
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(
            CTFontCopyFontDescriptor(base), [kCTFontFeatureSettingsAttribute: features] as CFDictionary
        )
        return Font(CTFontCreateWithFontDescriptor(descriptor, size, nil))
    }
}

/// A chrome screw head with its slot, sunk into a hole in the plate.
private struct Screw: View {
    let diameter: CGFloat

    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [Color(white: 0.95), Color(white: 0.58)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                Capsule()
                    .fill(.black.opacity(0.45))
                    .frame(width: diameter * 0.66, height: max(0.6, diameter * 0.14))
                    .rotationEffect(.degrees(-28))
            }
            .overlay { Circle().stroke(.black.opacity(0.35), lineWidth: 0.5) }
            .frame(width: diameter, height: diameter)
            .shadow(color: .black.opacity(0.3), radius: diameter * 0.08, y: diameter * 0.05)
    }
}

/// The plate's fixed colours for one appearance. Dark mode dims the blank, as if in shade, and
/// keeps the ink dark so it keeps its contrast on it.
private struct PlateInk {
    var face: Color
    var characters: Color
    var script: Color
    var rim: Color
    var dark: Bool

    init(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast, theme: PlateTheme) {
        dark = scheme == .dark
        let strong = contrast == .increased
        face = dark ? Color(red: 0.76, green: 0.755, blue: 0.74) : Color(red: 0.985, green: 0.982, blue: 0.97)
        characters = strong ? Color(red: 0.02, green: 0.06, blue: 0.20) : Color(red: 0.06, green: 0.13, blue: 0.33)
        script = strong ? characters : Color(red: 0.11, green: 0.29, blue: 0.62)
        rim = characters.opacity(strong ? 1 : 0.8)
        if theme == .virginia {
            face = Color(white: dark ? 0.78 : 0.995)
            if !strong { characters = Color(red: 0.055, green: 0.17, blue: 0.42) }
            script = characters
            rim = characters.opacity(strong ? 0.85 : 0.36)
        }
    }
}

#Preview("Plates", traits: .sizeThatFitsLayout) {
    VStack(spacing: 20) {
        PlateCard(plate: "ABC1234", state: .newYork)
        PlateCard(plate: "KXR4821", state: PlateState(code: "PA"))
        PlateCard(plate: "VAB1234", state: PlateState(code: "VA"), theme: .virginia)
        HStack {
            PlateCard(plate: "ABC1234", state: .newYork, style: .compact)
            PlateCard(plate: "LONGPLATE1", state: nil, style: .compact)
        }
    }
    .padding()
}

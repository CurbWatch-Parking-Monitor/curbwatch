import SwiftUI

enum PanelMetrics {
    /// Side margin inside the panel.
    static let inset: CGFloat = 20
    /// Extra side margin for the header in the collapsed bar, whose round ends
    /// sit closer to the text than the panel's corners do.
    static let collapsedInset: CGFloat = 10
    /// Space between the content and the rail.
    static let railGap: CGFloat = 12
    /// How far the rail sits from the panel's bottom and trailing edges. The
    /// summary's last row ends on the same line as the rail.
    static let cornerInset: CGFloat = 20
    /// Space above the first row under the header.
    static let contentTop: CGFloat = 6
    static let hourlyTapPadding: CGFloat = 15
    // Keep the reports and personal shortcuts in reach at the middle height.
    static let reportHeight: CGFloat = 156
    static let communityButtonHeight: CGFloat = 48
    static let reportGap: CGFloat = 12

    /// How visible content below the header is, given how much room it has: none
    /// when collapsed, fully once there's a comfortable band of it.
    static func revealOpacity(_ height: CGFloat) -> Double {
        min(1, max(0, (height - 16) / 72))
    }
}

extension EnvironmentValues {
    /// Width of the rail along the panel's trailing edge, or zero when it has none.
    @Entry var panelRailWidth: CGFloat = 0
    @Entry var bottomTabInset: CGFloat = 0
    /// True while the panel is collapsed to its header.
    @Entry var isPanelCollapsed = false
    /// The shared capsule height for pages with shorter headers than the street page.
    @Entry var collapsedHeaderHeight: CGFloat?
    /// True while the panel is pulled all the way up.
    @Entry var isPanelFull = false
    /// How far a header's trailing controls rise while the panel is collapsed. The
    /// collapsed bar tucks part of the header's bottom padding away, so its middle sits
    /// higher than the header's; this puts the controls back in the middle of the bar.
    @Entry var collapsedLift: CGFloat = 0
}

/// Hardware that reaches into the panel's top-trailing corner, like the iPhone Duo's
/// camera-and-status column when the panel is pulled all the way up on the outer screen.
///
/// The system reports that column as a trailing safe-area inset down the whole
/// screen, which would leave a wide gap beside everything in the panel. The panel
/// ignores that inset and steps around the column only where the column actually is.
struct PanelObstruction: Equatable {
    /// How far the obstruction reaches in from the trailing edge.
    var width: CGFloat = 0
    /// How far down it reaches, measured from the panel's top.
    var bottom: CGFloat = 0

    init() {}

    /// Reads the obstruction from a proxy that spans the panel's full width.
    init(_ proxy: GeometryProxy) {
        if #available(iOS 27.1, *) {
            let width = proxy.size.width
            let regions = proxy.reservedRegions(kind: .occlusion).filter {
                $0.frame.maxY > 0 && $0.frame.minX < width && $0.frame.maxX >= width - 1
            }
            self.width = regions.map { width - $0.frame.minX }.max() ?? 0
            self.bottom = regions.map(\.frame.maxY).max() ?? 0
        } else {
            // Rounded panel corners report square insets; hardware is taller than wide.
            let corner = proxy.containerCornerInsets.topTrailing
            if corner.height > corner.width + 8 {
                width = corner.width
                bottom = corner.height
            }
        }
    }
}

/// One page of the panel: a fixed header (all that shows when the panel is
/// collapsed) above scrolling content. The header sits outside the scroll view,
/// so dragging it always moves the panel; scrolled content fades out under it.
struct PanelPage<Header: View, Content: View>: View {
    let obstruction: PanelObstruction
    var headerVerticalInset: CGFloat = 18
    var onHeaderHeight: (CGFloat) -> Void = { _ in }
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content

    @Environment(\.panelRailWidth) private var railWidth
    @Environment(\.bottomTabInset) private var bottomTabInset
    @Environment(\.isPanelCollapsed) private var isCollapsed
    @Environment(\.isPanelFull) private var isFull
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.collapsedHeaderHeight) private var collapsedHeaderHeight
    @State private var headerHeight: CGFloat = 0
    @State private var position = ScrollPosition(edge: .top)
    @State private var fadeHeight: CGFloat = 0

    /// With a rail, the content sits beside its column at every height: the column
    /// is wider than any hardware reaching into the top corner, so pulling the panel up
    /// under it never narrows the content. Without one, the content runs full width and
    /// steps below hardware that reaches past the header.
    private var contentTrailing: CGFloat {
        railWidth > 0 ? PanelMetrics.inset + railWidth + PanelMetrics.railGap : PanelMetrics.inset
    }

    private var contentTop: CGFloat {
        let top = PanelMetrics.contentTop
        return railWidth > 0 ? top : max(top, obstruction.bottom - headerHeight)
    }

    var body: some View {
        let collapsedInset = isCollapsed ? PanelMetrics.collapsedInset : 0
        let trailingInset = collapsedHeaderHeight == nil ? collapsedInset / 2 : collapsedInset
        VStack(spacing: 0) {
            header
                // Always its natural height: the panel's peek height is measured
                // from it, so it must not shrink when the panel is collapsed.
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, PanelMetrics.inset + collapsedInset)
                .padding(.trailing, max(PanelMetrics.inset + trailingInset, obstruction.width + 10,
                                        !isCollapsed && railWidth > 0 ? contentTrailing : 0))
                .padding(.vertical, headerVerticalInset)
                .animation(.smooth(duration: 0.25), value: obstruction.width)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    headerHeight = height
                    onHeaderHeight(height)
                }
                // Measure the natural header first. Then center its entire row in the capsule
                // so short titles, badges and buttons share the same vertical midpoint.
                .frame(height: collapsedHeaderHeight)
                .animation(.spring(duration: 0.4, bounce: 0.2), value: isCollapsed)
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, PanelMetrics.inset)
                    .padding(.trailing, contentTrailing)
                    .padding(.bottom, 28)
            }
            // A little room for glows at the top, and below hardware that reaches
            // past the header.
            .contentMargins(.top, contentTop, for: .scrollContent)
            .scrollPosition($position)
            // Below full height the page always starts at its top, however far it
            // was scrolled, as when the panel is pulled down by its handle.
            .onChange(of: isFull) { _, full in
                guard !full, fadeHeight > 0 else { return }
                withAnimation(.smooth(duration: 0.35)) { position.scrollTo(edge: .top) }
            }
            .scrollBounceBehavior(.always, axes: .vertical)
            .scrollDismissesKeyboard(.immediately)
            // Follow the actual scroll distance through the last few points.
            // A separate fade animation can keep moving after the scroll has bounced.
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                min(28, max(0, geometry.contentOffset.y + geometry.contentInsets.top))
            } action: { _, height in
                fadeHeight = height
            }
            // Content scrolled past the top fades out softly under the header. The
            // mask runs on past the bottom so rows still scroll to the panel's edge.
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: fadeHeight)
                    Rectangle()
                }
                .padding(.bottom, -200)
            }
            // As the panel collapses onto its header, the content fades away
            // instead of a sliver of it showing under the header.
            .visualEffect { content, proxy in
                content.opacity(PanelMetrics.revealOpacity(proxy.size.height))
            }
            .padding(.bottom, bottomTabInset)
        }
        // Keep secondary and tertiary text at its resting color even while the
        // system changes the sheet material during a quick drag.
        .foregroundStyle(Color.primary, labelColor(secondary: true), labelColor(secondary: false))
    }

    private func labelColor(secondary: Bool) -> Color {
        if contrast == .increased {
            return Color(uiColor: secondary ? .secondaryLabel : .tertiaryLabel)
        }
        if scheme == .dark {
            return secondary ? Color(red: 154/255, green: 154/255, blue: 161/255)
                             : Color(red: 93/255, green: 93/255, blue: 97/255)
        }
        return secondary ? Color(red: 136/255, green: 136/255, blue: 140/255)
                         : Color(red: 193/255, green: 193/255, blue: 195/255)
    }
}

extension Color {
    /// Opaque equivalent of the tertiary fill on the resting panel. It keeps
    /// the same shade when the sheet changes its material during a drag.
    static let panelCard = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 52/255, green: 52/255, blue: 57/255, alpha: 1)
            : UIColor(red: 234/255, green: 234/255, blue: 235/255, alpha: 1)
    })
}

/// The panel's backdrop: one solid colour at every height, a very dark gray in dark
/// mode and an off-white in light mode. Solid, so it never shifts as the panel moves
/// over different parts of the map.
struct PanelBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        colorScheme == .dark
            ? Color(red: 32 / 255, green: 32 / 255, blue: 34 / 255)
            : Color(red: 250 / 255, green: 250 / 255, blue: 250 / 255)
    }
}

/// The small tinted line above a header's title, like "You're on".
struct PanelCaption: View {
    let text: LocalizedStringKey
    let symbol: String
    var tinted = true

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .imageScale(.small)
            Text(text)
                .lineLimit(1)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(tinted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        .accessibilityElement(children: .combine)
    }
}

/// A coloured capsule with a short value, like a chance of a ticket or time left.
struct ValuePill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.headline.weight(.bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(color.gradient, in: .capsule)
    }
}

/// Icon, optional caption and title: the header for pages without a block.
struct PanelTitle<Trailing: View>: View {
    let symbol: String
    var caption: LocalizedStringKey?
    let title: LocalizedStringKey
    var pulses = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white)
                .symbolEffect(.pulse, options: .repeating, isActive: pulses)
                .frame(width: 46, height: 46)
                .background(Color.accentColor.gradient, in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if let caption {
                    Text(caption)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text(title)
                    .font(.title3.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            trailing
        }
        .accessibilityElement(children: .contain)
    }
}

/// One glass surface and hit target for both header buttons and menus.
struct PanelIcon: View {
    let symbol: String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 44, height: 44)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(isEnabled), in: .circle)
    }
}

struct CircleIconButton: View {
    let symbol: String
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PanelIcon(symbol: symbol)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct SearchField: View {
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Street or address", text: $text,
                      prompt: Text("Street or address").foregroundStyle(Color.primary.opacity(0.65)))
                .focused(isFocused)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit(onSubmit)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .glassEffect(.regular, in: .capsule)
    }
}

/// Rows on one rounded background, separated by hairlines.
struct RowGroup<Data: RandomAccessCollection, Row: View>: View where Data.Element: Identifiable {
    var title: LocalizedStringKey?
    let items: Data
    @ViewBuilder let row: (Data.Element) -> Row

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 6)
            }
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    VStack(spacing: 0) {
                        row(item)
                        if item.id != items.last?.id {
                            Divider().padding(.leading, 38)
                        }
                    }
                }
            }
            .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 22))
            .clipShape(.rect(cornerRadius: 22))
        }
    }
}

/// A full-width tappable row that lights up while pressed.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if configuration.isPressed {
                    Rectangle().fill(.fill.secondary)
                }
            }
            .contentShape(.rect)
    }
}

/// A block with its current risk.
struct BlockRow: View {
    let block: StreetBlock
    let result: RiskResult?
    var distance: Double?
    /// Inside one street's list the street name is redundant; lead with the block.
    var showsStreetName = true

    private var title: String {
        showsStreetName ? block.streetName : block.blockName ?? block.streetName
    }

    private var subtitle: String {
        showsStreetName ? block.detail : block.span
    }

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(result?.level.color ?? .secondary)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                if let result {
                    Text(result.chance.percentText)
                        .font(.body.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(result.level.color)
                } else if block.sweeping != nil {
                    Label("Sweeping", systemImage: "calendar")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if block.weekdays != nil {
                    Text("By weekday")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("No estimate")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let distance {
                    Text(Measurement(value: distance, unit: UnitLength.meters).formatted(.measurement(width: .abbreviated, usage: .road)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

struct StreetRow: View {
    let street: StreetEntry
    let peak: RiskLevel?

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(peak?.color ?? .secondary)
                .frame(width: 10, height: 10)
            Text(street.name)
                .font(.body.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: 8)
            Text("^[\(street.blockIDs.count) block](inflect: true)")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct PrimaryButton: View {
    let title: LocalizedStringKey
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
    }
}

struct SecondaryButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.soft(.large))
    }
}

/// A Liquid Glass capsule button for the panel (Change, Find Car, Now, Add 1 hr, I've
/// Left): the same glass as the rail, with its label in the tint (red for destructive).
struct SoftButtonStyle: ButtonStyle {
    enum Size { case mini, small, large }
    var size: Size

    func makeBody(configuration: Configuration) -> some View {
        SoftButton(configuration: configuration, size: size)
    }
}

extension ButtonStyle where Self == SoftButtonStyle {
    static func soft(_ size: SoftButtonStyle.Size) -> SoftButtonStyle { SoftButtonStyle(size: size) }
}

private struct SoftButton: View {
    let configuration: ButtonStyleConfiguration
    let size: SoftButtonStyle.Size
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let padding: (horizontal: CGFloat, vertical: CGFloat) = switch size {
        case .mini: (10, 5)
        case .small: (14, 8)
        case .large: (20, 14)
        }
        configuration.label
            .padding(.horizontal, padding.horizontal)
            .padding(.vertical, padding.vertical)
            .foregroundStyle(configuration.role == .destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(.tint))
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(.capsule)
            .glassEffect(.regular.interactive(isEnabled), in: .capsule)
    }
}

/// Lays out its content at least `minHeight` tall and offers it all of that height,
/// so spacers inside push the last row down to the bottom. (A plain minimum-height
/// frame in a scroll view keeps the content at its own height.)
struct FillHeight: Layout {
    var minHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let natural = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: proposal.width ?? natural.width, height: max(natural.height, minHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// A short paragraph in the panel, secondary and wrapping.
struct Message: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct StayDurationPicker: View {
    @Binding var hours: Int

    var body: some View {
        PanelTimePicker(values: RiskModel.stayOptions, selection: Binding(get: { hours }, set: { value in
            if value != hours { Analytics.shared.record("duration_selected", ["hours": value]) }
            hours = value
        })) { $0.hoursText }
    }
}

/// Keep native sliding and VoiceOver. Handle the first completed tap if the
/// sheet swallows its selection event, then leave input to the control.
struct PanelTimePicker: UIViewRepresentable {
    let values: [Int]
    @Binding var selection: Int
    let title: (Int) -> String

    func makeCoordinator() -> Coordinator { Coordinator(picker: self) }

    func makeUIView(context: Context) -> UISegmentedControl {
        let control = UISegmentedControl(items: values.map(title))
        control.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .valueChanged)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        control.addGestureRecognizer(tap)
        context.coordinator.firstTap = tap
        return control
    }

    func updateUIView(_ control: UISegmentedControl, context: Context) {
        context.coordinator.picker = self
        if let index = values.firstIndex(of: selection), index != control.selectedSegmentIndex {
            control.selectedSegmentIndex = index
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var firstTap: UITapGestureRecognizer?
        var picker: PanelTimePicker
        init(picker: PanelTimePicker) { self.picker = picker }

        @objc func changed(_ control: UISegmentedControl) {
            let options = picker.values
            guard options.indices.contains(control.selectedSegmentIndex) else { return }
            let value = options[control.selectedSegmentIndex]
            guard picker.selection != value else { return }
            firstTap?.isEnabled = false
            picker.selection = value
        }

        @objc func tapped(_ tap: UITapGestureRecognizer) {
            guard let control = tap.view as? UISegmentedControl else { return }
            let point = tap.location(in: control)
            let bounds = control.bounds
            guard bounds.contains(point) else { return }
            // The control uses equal-width segments in visual order.
            let count = control.numberOfSegments
            let column = Int((point.x - bounds.minX) / bounds.width * CGFloat(count))
            guard column < count else { return }
            let index = control.effectiveUserInterfaceLayoutDirection == .rightToLeft ? count - 1 - column : column
            if control.selectedSegmentIndex != index { control.selectedSegmentIndex = index }
            changed(control)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

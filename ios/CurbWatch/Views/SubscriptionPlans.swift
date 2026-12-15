import SwiftUI

/// A preference for the design preview only. Never used to grant access or authorize a purchase.
enum PreviewPlan: String, CaseIterable, Identifiable {
    case free, plus, family
    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .free: "Free"
        case .plus: "Plus"
        case .family: "Family"
        }
    }

    var tint: Color {
        switch self {
        case .free: Color(red: 0.02, green: 0.41, blue: 0.54)
        case .plus: Color(red: 0.74, green: 0.21, blue: 0.29)
        case .family: Color(red: 0.38, green: 0.26, blue: 0.78)
        }
    }

    var accent: Color {
        switch self {
        case .free: Color(red: 0.41, green: 0.96, blue: 0.90)
        case .plus: Color(red: 1, green: 0.65, blue: 0.28)
        case .family: Color(red: 0.94, green: 0.54, blue: 0.94)
        }
    }
}

struct SubscriptionPlans: View {
    @Binding var preferred: PreviewPlan?
    @State private var visible: PreviewPlan?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    init(preferred: Binding<PreviewPlan?>) {
        _preferred = preferred
        _visible = State(initialValue: preferred.wrappedValue ?? .plus)
    }

    private var plan: PreviewPlan { visible ?? preferred ?? .plus }
    private var motion: Animation? { reduceMotion ? nil : .smooth(duration: 0.36) }

    var body: some View {
        GeometryReader { proxy in
            // Keep one pass centered, with room to start a swipe on either neighbor.
            let width = min(460, max(0, proxy.size.width - 56))
            let inset = (proxy.size.width - width) / 2
            ScrollView {
                VStack(spacing: 18) {
                    carousel(width: width, inset: inset)
                    details
                        .frame(width: width)
                    Text("Sample plans only. Your account saves your preference. Choosing a plan won’t charge you or change your features.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(width: width)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            .scrollBounceBehavior(.always, axes: .vertical)
            .background {
                plan.accent
                    .opacity(0.22)
                    .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center))
                    .background(Color(uiColor: .systemGroupedBackground))
                    .ignoresSafeArea()
                    .animation(motion, value: plan)
            }
        }
        // On the inner screen the focused pass clears the status column on
        // either side. Center it on the whole display, including that column.
        .ignoresSafeArea(.container, edges: horizontalSizeClass == .regular ? .horizontal : [])
        .navigationTitle("Plan preview")
        .onAppear { Analytics.shared.record("plan_previewed", ["action": "view"]) }
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: preferred)
    }

    private var details: some View {
        VStack(spacing: 18) {
            Picker("Plan", selection: Binding(get: { plan }, set: { value in
                withAnimation(motion) { visible = value }
            })) {
                ForEach(PreviewPlan.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)

            features(for: plan)
                .contentTransition(.opacity)
                .animation(motion, value: plan)
            chooseButton(for: plan)
        }
    }

    private func features(for item: PreviewPlan) -> some View {
        benefits(for: item)
            .font(.body.weight(.medium))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(.primary)
            .symbolRenderingMode(.monochrome)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(18)
            .background(.background, in: .rect(cornerRadius: 22))
    }

    private func chooseButton(for item: PreviewPlan) -> some View {
        Button {
            withAnimation(motion) {
                visible = item
                preferred = item
                Analytics.shared.record("plan_previewed", ["action": "select"])
            }
        } label: {
            Group {
                if preferred == item {
                    Label("Preference saved", systemImage: "checkmark.circle.fill")
                } else {
                    Text("Choose \(item.title)")
                }
            }
            .frame(maxWidth: .infinity, minHeight: 36)
            .font(.headline)
        }
        .buttonStyle(.borderedProminent)
        .tint(item.tint)
        .disabled(preferred == item)
    }

    private var initialAnchor: UnitPoint {
        switch plan {
        case .free: .leading
        case .plus: .center
        case .family: .trailing
        }
    }

    private func carousel(width: CGFloat, inset: CGFloat) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                ForEach(PreviewPlan.allCases) { item in
                    PlanPass(plan: item)
                        .frame(width: width)
                        .scrollTransition(.interactive, axis: .horizontal) { [reduceMotion] card, phase in
                            card.opacity(inset > 28 && !phase.isIdentity ? 0.52 : 1)
                                .scaleEffect(x: 1, y: reduceMotion || phase.isIdentity ? 1 : 0.92)
                                .rotation3DEffect(.degrees(reduceMotion ? 0 : phase.value * -6),
                                                  axis: (x: 0, y: 1, z: 0), perspective: 0)
                        }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, inset, for: .scrollContent)
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(initialAnchor, for: .initialOffset)
        .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne, anchor: .center))
        .scrollPosition(id: $visible, anchor: .center)
        // Keep the selected pass inside the safe area, but let the next
        // pass draw behind the Duo's status column and native back button.
        .scrollClipDisabled()
        .sensoryFeedback(.selection, trigger: plan)
    }

    private func benefits(for plan: PreviewPlan) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            switch plan {
            case .free:
                Label("Street risk by hour and day", systemImage: "map")
                Label("Parking reminders", systemImage: "bell")
                Label("Vehicle ticket history", systemImage: "ticket")
            case .plus:
                Label("Everything in Free", systemImage: "checkmark.circle")
                Label("Save your favorite blocks", systemImage: "heart")
                Label("Compare nearby streets", systemImage: "arrow.left.arrow.right")
            case .family:
                Label("Everything in Plus", systemImage: "checkmark.circle")
                Label("Share a household garage", systemImage: "car.2")
                Label("Send reminders to family", systemImage: "person.2")
            }
        }
    }
}

private struct PlanPass: View {
    let plan: PreviewPlan

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("CurbWatch", systemImage: "parkingsign.square.fill")
                .font(.headline)
            Text(plan.title)
                .font(.system(size: 46, weight: .heavy, design: .rounded))
                .minimumScaleFactor(0.7)
                .lineLimit(1)
                .padding(.top, 4)
            Spacer(minLength: 34)
            HStack {
                Text("SYRACUSE   NY").tracking(1.6)
                Spacer()
                Image(systemName: "barcode").font(.title)
            }
            .font(.caption2.monospaced().bold())
            .padding(.top, 10)
            .overlay(alignment: .top) {
                Line().stroke(.white.opacity(0.46), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .frame(height: 1)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 22)
        .padding(.top, 22)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, minHeight: 214)
        .background(ParkingPassArt(plan: plan))
        .clipShape(.rect(cornerRadius: 26))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(plan.title))
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: rect.maxX, y: 0))
            }
        }
    }
}

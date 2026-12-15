import SwiftUI

/// The Parked page: save your spot, count down your stay, and get reminded before
/// your time is up or before ticketing picks up on your block.
struct ParkedPage: View {
    let model: RiskModel
    let panel: PanelModel
    let obstruction: PanelObstruction
    let onShowCar: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let outlook = model.parkingOutlook
        // Move both pages by the same width. Each keeps its own header, scroll
        // position and content until it's offscreen, with no overlapping fades.
        ZStack(alignment: .top) {
            if let outlook {
                page(outlook: outlook)
                    .transition(.move(edge: .trailing))
            } else {
                page(outlook: nil)
                    .transition(.move(edge: .leading))
            }
        }
        .disabled(model.parking.writing)
        .overlay { if model.parking.writing { ProgressView("Saving…").padding().background(.regularMaterial, in: .capsule) } }
        .animation(reduceMotion ? nil : .smooth(duration: 0.36), value: outlook != nil)
    }

    private func page(outlook: RiskModel.ParkingOutlook?) -> some View {
        PanelPage(obstruction: obstruction) {
            header(outlook: outlook)
        } content: {
            VStack(alignment: .leading, spacing: 22) {
                if let notice = model.parking.saveNotice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Reload parking") { Task { await model.reloadAccount() } }
                }
                // As tall as the risk page's summary, so the panel keeps its size when
                // you switch pages and the summary's last row meets the rail's foot.
                FillHeight(minHeight: panel.summaryContentHeight) { summary(outlook: outlook) }
                details(outlook: outlook)
                    // Like the risk page: details below the summary fade in as the
                    // panel or the scroll reveals them.
                    .visualEffect { content, proxy in
                        let revealed = proxy.bounds(of: .scrollView)?.maxY ?? .infinity
                        return content.opacity(min(1, max(0, (revealed - 36) / 48)))
                    }
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: outlook?.session.hours)
    }

    @ViewBuilder
    private func header(outlook: RiskModel.ParkingOutlook?) -> some View {
        if let outlook {
            ParkedHeader(model: model, panel: panel, outlook: outlook, onShowCar: onShowCar)
        } else if model.parking.session != nil {
            PanelTitle(symbol: "car.fill", title: "Saved parking") {
                CircleIconButton(symbol: "map", label: "Show car", action: onShowCar)
            }
        } else if let block = model.focusedBlock {
            ReadyHeader(model: model, panel: panel, block: block)
        } else {
            PanelTitle(symbol: "car.fill", title: "Where are you parking?") {
                CircleIconButton(symbol: "magnifyingglass", label: "Choose a street") { panel.openSearch() }
            }
        }
    }

    @ViewBuilder
    private func summary(outlook: RiskModel.ParkingOutlook?) -> some View {
        if let outlook {
            ParkedSummary(model: model, panel: panel, outlook: outlook)
        } else if let session = model.parking.session {
            VStack(alignment: .leading, spacing: 12) {
                Text("Planned end: \(session.end.formatted())")
                Message("Your saved block is outside the loaded map.")
                SecondaryButton(title: "I’ve Left") { model.leaveParking() }
            }
        } else if let block = model.focusedBlock {
            ReadySummary(model: model, block: block)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Text("Find your block on the map or pick a street, then tap I Parked Here to start your stay.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 18)
                SecondaryButton(title: "Choose a Street") { panel.openSearch() }
            }
        }
    }

    @ViewBuilder
    private func details(outlook: RiskModel.ParkingOutlook?) -> some View {
        if let outlook {
            ParkedDetails(model: model, outlook: outlook)
        } else if model.focusedBlock != nil && model.parking.session == nil {
            VStack(alignment: .leading, spacing: 16) {
                RemindersRow(model: model)
                Text("Saving your spot sends its location and times to your account. Ending a timer clears the pin. Your history has no automatic deletion date.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Before parking

private struct ReadyHeader: View {
    let model: RiskModel
    let panel: PanelModel
    let block: StreetBlock
    @Environment(\.collapsedLift) private var collapsedLift

    var body: some View {
        let isCollapsed = panel.size == .peek
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                PanelCaption(text: "Ready to park", symbol: "parkingsign.square.fill")
                Text(block.streetName)
                    .font(.title2.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !block.detail.isEmpty {
                    Text(block.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            // PanelPage owns the resize animation. Only transition the button here.
            if isCollapsed {
                Button("Park") { model.parkHere() }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .offset(y: -collapsedLift)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
    }
}

private struct ReadySummary: View {
    @Bindable var model: RiskModel
    let block: StreetBlock

    var body: some View {
        // Spare height is shared out between the rows; the button stays at the foot,
        // level with the rail's foot.
        let result = model.risk(for: block)
        VStack(alignment: .leading, spacing: 0) {
            if let result {
                HStack(spacing: 14) {
                    ValuePill(text: result.chance.percentText, color: result.level.color)
                        .contentTransition(.numericText(value: result.chance))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.level.title)
                            .font(.headline)
                            .foregroundStyle(result.level.color)
                        Text("Past ticket activity for a \(model.stayHours.hoursText) stay")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 18)
            } else if model.city?.streetsOnly == true {
                Text("Check posted signs for time limits and parking rules.")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 18)
            } else if model.isDenver {
                Text("Check signs for sweeping times on your side of the street.")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 18)
            } else {
                Text(block.weekdays == nil ? "Insufficient data for this block" : "Only weekday counts are available here")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 18)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Staying for")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                StayDurationPicker(hours: $model.stayHours)
            }
            Spacer(minLength: 18)
            ParkButton(risk: result?.level) { model.parkHere() }
        }
        .sensoryFeedback(.selection, trigger: model.stayHours)
    }
}

// MARK: - Parked

private struct ParkedHeader: View {
    let model: RiskModel
    let panel: PanelModel
    let outlook: RiskModel.ParkingOutlook
    let onShowCar: () -> Void
    @Environment(\.collapsedLift) private var collapsedLift
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isCollapsed = panel.size == .peek
        let block = outlook.block
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                PanelCaption(text: "Parked on", symbol: "car.fill")
                Text(block.streetName)
                    .font(.title2.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !block.detail.isEmpty {
                    Text(block.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            HStack(spacing: 12) {
                // Collapsed, keep the time left in view.
                // At the largest text sizes there's only room for the button; the
                // timer over the map still shows the time.
                if isCollapsed, !typeSize.isAccessibilitySize {
                    TimeLeftPill(end: outlook.session.end)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
                Button("Find Car", action: onShowCar)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.soft(.small))
            }
            .fixedSize()
            .offset(y: -collapsedLift)
        }
        .animation(.spring(duration: 0.4, bounce: 0.25), value: isCollapsed)
    }
}

private struct ParkedSummary: View {
    let model: RiskModel
    let panel: PanelModel
    let outlook: RiskModel.ParkingOutlook

    /// Redrawn the moment the stay ends, so the headline and buttons switch with the ring.
    var body: some View {
        // The schedule only triggers the redraw: before its date, the context's date
        // is that date, not the time now.
        TimelineView(.explicit([outlook.session.end])) { _ in
            content(isOver: Date.now >= outlook.session.end)
        }
    }

    private func content(isOver: Bool) -> some View {
        let session = outlook.session
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                StayRing(start: session.start, end: session.end, diameter: 112)
                VStack(alignment: .leading, spacing: 6) {
                    Group {
                        if isOver {
                            Text("Time's up")
                        } else {
                            Text("Leave by \(session.end.formatted(timeStyle))")
                        }
                    }
                    .font(.title3.weight(.bold))
                    .foregroundStyle(isOver ? RiskLevel.high.color : .primary)
                    Text("\(session.hours.hoursText) stay, parked at \(session.start.formatted(timeStyle))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    let advice = Advice(outlook: outlook, isOver: isOver, clock: model.clock)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: advice.symbol)
                        Text(advice.title)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(advice.color)
                    .padding(.top, 2)
                    .accessibilityElement(children: .combine)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 18)
            HStack(spacing: 10) {
                if isOver {
                    SecondaryButton(title: "Start Again") { model.restartParking() }
                } else {
                    SecondaryButton(title: "Add 1 hr") { model.extendParking() }
                        .disabled(session.hours >= ParkingSession.maxHours)
                }
                Button(role: .destructive) {
                    model.leaveParking()
                } label: {
                    Text("I've Left")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.soft(.large))
            }
            moreRow
                .padding(.top, 18)
        }
        .sensoryFeedback(.success, trigger: session.hours)
    }

    private var timeStyle: Date.FormatStyle {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        if let zone = model.clock?.calendar.timeZone { style.timeZone = zone }
        return style
    }

    /// Pulls the panel up to the hour-by-hour chart, like the risk page's.
    private var moreRow: some View {
        let isFull = panel.size == .full
        return Button {
            if !isFull { panel.size = .full }
        } label: {
            HStack(spacing: 6) {
                Text(outlook.stay == nil ? "Stay details" : "Your stay, hour by hour")
                Spacer()
                if !isFull {
                    Text("More")
                    Image(systemName: "chevron.up")
                }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(isFull ? "" : "Shows stay details and reminder settings")
    }
}

private struct ParkedDetails: View {
    let model: RiskModel
    let outlook: RiskModel.ParkingOutlook

    var body: some View {
        if let clock = model.clock {
            let block = outlook.block
            VStack(alignment: .leading, spacing: 16) {
                if outlook.stay != nil {
                    HourlyRiskChart(
                        points: model.hourlyRisk(for: block, highlighting: outlook.window),
                        now: hoursSinceMidnight(clock),
                        clock: clock
                    )
                }
                TimelineView(.explicit([outlook.session.end])) { _ in
                    AdviceRow(advice: Advice(outlook: outlook, isOver: Date.now >= outlook.session.end, clock: clock))
                }
                if let stay = outlook.stay {
                    FactRow {
                        StayFact(percentText: stay.chance.percentText, color: stay.level.color)
                        FineFact(dollars: block.typicalFine)
                        CategoryFact(category: block.topCategories.first)
                    }
                }
                RemindersRow(model: model)
                if model.parkingMap?.citywide != nil {
                    Link("Check your address with Denver", destination: ColoradoParking.sweeping)
                        .observingPortal("services")
                } else if let city = model.parkingMap, city.streetsOnly {
                    Text(city.attribution).font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text("Historical activity comes from \(model.parkingMap?.attribution ?? "city") ticket records for this block. Past tickets don't guarantee future ones.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func hoursSinceMidnight(_ clock: CityClock) -> Double {
        let parts = clock.calendar.dateComponents([.hour, .minute], from: model.now)
        return Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60
    }
}

/// What to do about the rest of the stay, from the block's ticket record: a short
/// headline beside the timer, and the reason behind it further down.
private struct Advice {
    let symbol: String
    let color: Color
    let title: String
    let detail: String

    init(outlook: RiskModel.ParkingOutlook, isOver: Bool, clock: CityClock?) {
        var time = Date.FormatStyle.dateTime.hour()
        if let zone = clock?.calendar.timeZone { time.timeZone = zone }
        let days = { (result: RiskResult) in (clock?.weekdayName(result.window.weekday) ?? "") + "s" }
        if isOver {
            symbol = "exclamationmark.triangle.fill"
            color = RiskLevel.high.color
            title = String(localized: "Your stay is over")
            detail = String(localized: "Move your car, or start your timer again if you're staying.")
        } else if let schedule = outlook.block.sweeping {
            symbol = "calendar"
            color = .secondary
            title = String(localized: "Check sweeping signs")
            detail = String(localized: "Area schedule · \(schedule). Check the signs on your side of the street.")
        } else if outlook.block.weekdays != nil {
            symbol = "calendar"
            color = .secondary
            title = String(localized: "Weekday counts only")
            detail = String(localized: "Hourly activity is unavailable. Check posted signs for current restrictions.")
        } else if outlook.stay == nil {
            symbol = "chart.bar"
            color = .secondary
            title = String(localized: "Insufficient data")
            detail = String(localized: "There isn’t enough ticket history for this block. Check posted signs for current restrictions.")
        } else if let rise = outlook.rise {
            symbol = "chart.line.uptrend.xyaxis"
            color = rise.result.level.color
            title = String(localized: "Tickets pick up around \(rise.start.formatted(time))")
            detail = String(localized: "This block was ticketed then on \(rise.result.ticketedDays) of the last \(rise.result.comparableDays) \(days(rise.result)). Move before then if you can.")
        } else if let current = outlook.current, current.level >= .moderate {
            symbol = "exclamationmark.circle.fill"
            color = current.level.color
            title = String(localized: "Often ticketed at this hour")
            detail = String(localized: "This block was ticketed at this hour on \(current.ticketedDays) of the last \(current.comparableDays) \(days(current)).")
        } else {
            symbol = "checkmark.circle.fill"
            color = RiskLevel.low.color
            title = String(localized: "No pickup in tickets expected")
            detail = String(localized: "Ticketing on this block usually stays quiet until you leave.")
        }
    }
}

private struct AdviceRow: View {
    let advice: Advice

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: advice.symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(advice.color)
                .frame(width: 28)
            Text(advice.detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(.fill.tertiary, in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }
}

private struct RemindersRow: View {
    let model: RiskModel
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    private var selection: Binding<Int> {
        Binding {
            model.parking.remindersOn ? model.parking.reminderLead.rawValue : 0
        } set: { minutes in
            let lead = ParkingReminders.Lead(rawValue: minutes)
            model.setParkingReminders(lead != nil, lead: lead)
        }
    }

    var body: some View {
        let parking = model.parking
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) { expanded.toggle() }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: parking.remindersOn ? "bell.fill" : "bell.slash")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(parking.remindersOn ? Color.accentColor : .secondary)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Reminders")
                            .font(.subheadline.weight(.semibold))
                        Group {
                            if parking.remindersOn {
                                Text("\(parking.reminderLead.rawValue) minutes before time’s up")
                            } else {
                                Text("Off")
                            }
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reminders")
            .accessibilityValue(parking.remindersOn ? Text("\(parking.reminderLead.rawValue) minutes before time’s up") : Text("Off"))
            .accessibilityHint(expanded ? "Hide reminder options" : "Show reminder options")

            if expanded {
                PanelTimePicker(values: [0] + ParkingReminders.Lead.allCases.map(\.rawValue), selection: selection) {
                    $0 == 0 ? String(localized: "Off") : $0.formatted()
                }
                .accessibilityLabel("Minutes before time’s up")
                Text("Choose how many minutes early to be reminded. You’ll also get alerts when time runs out and before ticket activity picks up.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.parking.remindersOn, model.parking.alerts == .denied {
                HStack {
                    Text("Notifications are off for CurbWatch.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    }
                    .font(.footnote.weight(.semibold))
                }
            }
        }
        .padding(14)
        .background(Color.panelCard)
        .clipShape(.rect(cornerRadius: 20))
    }
}

// MARK: - Time

/// Time left on the stay, ticking down; red once it's over.
struct TimeLeftPill: View {
    let end: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = end.timeIntervalSince(context.date)
            ValuePill(text: StayRing.clockText(left), color: StayRing.color(left))
                .accessibilityLabel(left <= 0 ? "Time over" : "Time left on your stay")
                .accessibilityValue(StayRing.clockText(left))
        }
    }
}

/// A ring that empties as the stay runs down, with the time left in the middle.
struct StayRing: View {
    let start: Date
    let end: Date
    var diameter: CGFloat = 112

    private var lineWidth: CGFloat { diameter * 0.095 }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = end.timeIntervalSince(context.date)
            let total = max(1, end.timeIntervalSince(start))
            let fraction = left <= 0 ? 1 : min(1, max(0.012, left / total))
            let color = Self.color(left)
            ZStack {
                Circle()
                    .inset(by: lineWidth / 2)
                    .stroke(.quaternary, lineWidth: lineWidth)
                Circle()
                    .inset(by: lineWidth / 2)
                    .trim(from: 0, to: fraction)
                    .stroke(color.gradient, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: color.opacity(0.4), radius: lineWidth * 0.6)
                VStack(spacing: 0) {
                    Text(Self.clockText(left))
                        .font(.system(size: diameter * 0.22, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(countsDown: true))
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                    Text(left <= 0 ? "over" : "left")
                        .font(.caption2.weight(.semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, lineWidth * 1.6)
            }
            .frame(width: diameter, height: diameter)
            .animation(.linear(duration: 0.9), value: fraction)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(left <= 0 ? "Time over" : "Time left")
            .accessibilityValue(Self.clockText(left))
        }
    }

    /// Blue while there's time, amber in the last 15 minutes, red once it's over.
    static func color(_ secondsLeft: TimeInterval) -> Color {
        secondsLeft <= 0 ? RiskLevel.high.color : secondsLeft <= 15 * 60 ? RiskLevel.moderate.color : .accentColor
    }

    /// "1:42" with an hour or more to go, "8:05" in the last hour, counting up once over.
    static func clockText(_ secondsLeft: TimeInterval) -> String {
        let seconds = abs(secondsLeft).rounded(.down)
        let pattern: Duration.TimeFormatStyle.Pattern = seconds >= 3600 ? .hourMinute : .minuteSecond
        let text = Duration.seconds(seconds).formatted(.time(pattern: pattern))
        return secondsLeft <= 0 && seconds >= 1 ? "+" + text : text
    }
}


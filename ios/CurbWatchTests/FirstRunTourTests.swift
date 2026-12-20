import SwiftUI
import Testing
@testable import CurbWatch

@MainActor @Suite
struct FirstRunTourTests {
    @Test func onlyTheRequestedControlAndTipReceiveTouches() {
        let tab = TourOverlay.tabFrame(.search, in: CGRect(x: 380, y: 350, width: 52, height: 246),
                                       vertical: true, rtl: false)
        let welcome = TourInteraction.searchTab(tab)
        let search = CGPoint(x: tab.midX, y: tab.midY)
        #expect(welcome.destination(at: search, inCard: false) == .overlay)
        #expect(welcome.destination(at: CGPoint(x: tab.midX, y: tab.minY - 1), inCard: false) == .blocked)
        let ruler = TourInteraction.control(CGRect(x: 30, y: 530, width: 300, height: 36))
        #expect(ruler.destination(at: search, inCard: false) == .blocked)
        #expect(ruler.destination(at: CGPoint(x: 64, y: 540), inCard: false) == .panel)
        for point in [CGPoint(x: 60, y: 425), CGPoint(x: 60, y: 588), CGPoint(x: 400, y: 195)] {
            #expect(ruler.destination(at: point, inCard: false) == .blocked)
            #expect(TourInteraction.cardOnly.destination(at: point, inCard: false) == .blocked)
        }
        for guide in [welcome, ruler, .cardOnly] {
            #expect(guide.destination(at: .zero, inCard: true) == .overlay)
            #expect(guide.destination(at: .zero, inCard: false) == .blocked)
        }
        #expect(TourInteraction.cardOnly.destination(at: search, inCard: false) == .blocked)
    }

    @Test func visibleTipPinsSheetAndClearsOldTargetsBetweenSteps() {
        let panel = PanelModel()
        let tour = panel.tour
        tour.start()
        tour.enter(.detail)
        tour.enter(.home)
        tour.measure(CGRect(x: 20, y: 500, width: 240, height: 40), for: .risk)
        tour.measure(CGRect(x: 20, y: 380, width: 240, height: 190), for: .risk, context: true)
        #expect(tour.target?.minY == 500 && tour.contextFrame?.minY == 380)
        tour.isSpotlit = true
        #expect(panel.detents == [panel.detent])
        #expect(panel.size == .summary)
        panel.advanceTour(from: .risk, model: RiskModel())
        #expect(tour.step == .hourly && tour.contextFrame == nil && tour.target == nil)
        #expect(panel.size == .full)
        #expect(panel.detents == [.large])
        tour.finish()
        tour.isSpotlit = false
        #expect(panel.detents.count >= 3)
    }

    @Test func navigationIsRealAndTheTourCannotDriveIt() {
        let panel = PanelModel()
        let model = RiskModel()
        let tour = panel.tour
        tour.start()
        #expect(tour.step == .welcome)
        #expect(PanelTab(panel: panel) == .risk)
        #expect(panel.tourPage == .home)
        PanelTab.discover.open(in: panel, carCount: 0)
        tour.enter(panel.tourPage)
        #expect(tour.step == .discover)
        #expect(panel.section == .discover && panel.discoverPage == nil)
        tour.presented(.discover, model: model)
        panel.showDiscoverPage(.facts)
        tour.enter(panel.tourPage)
        #expect(tour.step == nil && panel.discoverPage == .facts)
        panel.showDiscoverPage(nil)
        tour.enter(panel.tourPage)
        #expect(tour.step == nil)
        PanelTab.vehicles.open(in: panel, carCount: 0)
        tour.enter(panel.tourPage)
        #expect(tour.step == .vehicles && panel.vehiclePage == .list)
        tour.presented(.vehicles, model: model)
        tour.finish()
        #expect(panel.vehiclePage == .list && panel.section == .vehicles)
        #expect(!tour.seen.contains(.parked))
        #expect(!tour.seen.contains(.search))
    }

    @Test func onlyNextAdvancesTheRiskLesson() {
        let model = RiskModel()
        let panel = PanelModel()
        let tour = panel.tour
        tour.start()
        panel.advanceTour(from: .risk, model: model)
        #expect(tour.step == .welcome && panel.size == .summary)
        tour.enter(.search)
        #expect(tour.step == .broadway)
        tour.presented(.broadway, model: model)
        tour.finish()
        tour.enter(.detail)
        #expect(tour.step == nil)
        tour.enter(.home)
        #expect(tour.step == .risk)
        tour.presented(.risk, model: model)
        #expect(tour.cardButton(for: .risk, model: model) == .next)
        model.stayHours = 4
        #expect(tour.step == .risk && panel.size == .summary)
        panel.advanceTour(from: .risk, model: model)
        #expect(tour.step == .hourly && panel.size == .full)
        #expect(model.stayHours == 4)
        panel.advanceTour(from: .risk, model: model)
        panel.advanceTour(from: .hourly, model: model)
        #expect(tour.step == .hourly)
        let hour = HourWindow(weekday: 2, startHour: 10, hourCount: 1)
        tour.inspect(RiskResult(window: hour, ticketedDays: 0, comparableDays: 52))
        #expect(tour.cardButton(for: .hourly, model: model) == .next)
        panel.advanceTour(from: .hourly, model: model)
        #expect(tour.step == .history)
        panel.advanceTour(from: .history, model: model)
        #expect(tour.step == nil)
        #expect(model.parking.session == nil)
        tour.enter(.detail)
        tour.enter(.home)
        #expect(tour.step == nil)
        tour.enter(.search)
        #expect(tour.step == nil)
    }

    @Test func pageTipsCloseWithoutTakingAnActionOnThePage() {
        let model = RiskModel()
        let panel = PanelModel()
        let tour = panel.tour
        tour.start()
        let originalHours = model.stayHours
        let pages: [(PanelTab, FirstRunTour.Step, FirstRunTour.CardButton)] = [
            (.parked, .parked, .next), (.vehicles, .vehicles, .done), (.discover, .discover, .done)
        ]
        for (tab, tip, button) in pages {
            tab.open(in: panel, carCount: 0)
            tour.enter(panel.tourPage)
            #expect(tour.step == tip)
            #expect(tour.cardButton(for: tip, model: model) == button)
            tour.presented(tip, model: model)
            panel.advanceTour(from: tip, model: model)
            #expect(tour.step == nil && PanelTab(panel: panel) == tab)
            #expect(panel.size == .summary && panel.discoverPage == nil && panel.vehiclePage == .list)
            #expect(model.parking.session == nil && model.stayHours == originalHours)
        }
    }

    @Test func broadwayUsesTheRealStreetAndItsBusiestBlock() async throws {
        let panel = PanelModel()
        let model = RiskModel()
        let tour = panel.tour
        tour.start(replay: true)
        panel.openSearch()
        try await Task.sleep(for: .milliseconds(30))
        tour.enter(panel.tourPage)
        #expect(tour.step == .broadway)
        #expect(model.focusedBlock == nil)
        let preview = try #require(try StreetPreview(index: MapFixture.index(), match: StreetIndex.Example.broadway.match))
        panel.open(preview.street, preview: preview)
        try await Task.sleep(for: .milliseconds(30))
        tour.enter(panel.tourPage)
        #expect(tour.step == .busyBlock)
        tour.presented(.busyBlock, model: model)
        let block = try #require(panel.practiceBlock)
        #expect(block.streetName == "BROADWAY · Manhattan")
        #expect(block.ticketCount == preview.map.blocks.map(\.ticketCount).max())
        #expect(!block.from.isEmpty && !block.to.isEmpty)
        #expect(model.focusedBlock == nil)
        model.select(block, from: preview)
        panel.returnHome()
        try await Task.sleep(for: .milliseconds(30))
        tour.enter(panel.tourPage)
        #expect(tour.step == .risk)
        #expect(panel.practiceBlock == nil)
        #expect(model.focusedBlock == block)
        let window = try #require(model.stayWindow)
        let risk = try #require(model.risk(for: block))
        #expect(risk == preview.map.activity(for: block, in: window))
        let originalHours = model.stayHours
        panel.advanceTour(from: .risk, model: model)
        #expect(panel.size == .full && tour.step == .hourly)
        #expect(model.stayHours == originalHours)
        let hours = model.hourlyRisk(for: block)
        let quiet = try #require(hours.min { $0.chance < $1.chance })
        let peak = try #require(hours.max { $0.chance < $1.chance })
        #expect(peak.hour == 12 && quiet.chance < peak.chance)
        #expect(tour.targetHour == peak.hour)
        tour.inspect(quiet.result)
        #expect(!tour.foundPeak)
        #expect(tour.cardButton(for: .hourly, model: model) == nil)
        panel.advanceTour(from: .hourly, model: model)
        #expect(tour.step == .hourly)
        #expect(tour.targetHour == peak.hour)
        for hour in hours where hour.chance == peak.chance {
            tour.inspect(hour.result)
            #expect(tour.foundPeak && tour.targetHour == nil)
        }
        #expect(tour.cardButton(for: .hourly, model: model) == .next)
        panel.advanceTour(from: .hourly, model: model)
        #expect(panel.size == .full && tour.step == .history)
        #expect(tour.cardButton(for: .history, model: model) == .done)
        tour.presented(.history, model: model)
        #expect(tour.seen.contains(.hourly))
        panel.advanceTour(from: .history, model: model)
        tour.inspect(peak.result)
        #expect(tour.inspected == nil && tour.targetHour == nil && tour.step == nil)
        #expect(model.parking.session == nil)
        #expect(model.seenTips.isEmpty)
    }

    @Test func ordinaryBroadwaySearchKeepsNormalOrderAndTips() async throws {
        let panel = PanelModel()
        let tour = panel.tour
        tour.start()
        tour.finish()
        panel.openSearch()
        try await Task.sleep(for: .milliseconds(30))
        tour.enter(panel.tourPage)
        #expect(tour.step == .search)
        let preview = try #require(try StreetPreview(index: MapFixture.index(), match: StreetIndex.Example.broadway.match))
        panel.open(preview.street, preview: preview)
        try await Task.sleep(for: .milliseconds(30))
        tour.enter(panel.tourPage)
        #expect(panel.practiceBlock == nil && panel.openStreet == preview.street)
        #expect(tour.step == nil)
        #expect(Set(FirstRunTour.Step.allCases.map(\.accountTip)) ==
                [.welcome, .search, .risk, .hourly, .parked, .vehicles, .discover])
    }

    @Test func returningDriversGetNoPageTipsUntilTheyRequestAReplay() {
        let tour = FirstRunTour()
        tour.pickedBlock()
        #expect(tour.step == nil)
        for page in [FirstRunTour.Page.search, .practiceStreet, .home, .parked, .vehicles, .discover] {
            tour.enter(page)
            #expect(tour.step == nil)
        }
        #expect(tour.seen.isEmpty)
        tour.start(replay: true)
        #expect(tour.step == .welcome)
        tour.enter(.search)
        #expect(tour.step == .broadway)
    }

    @Test func restoredTipsSkipAndReplay() {
        let model = RiskModel()
        let tour = FirstRunTour()
        tour.start(seen: [.vehicles, .discover])
        tour.enter(.discover)
        #expect(tour.step == nil)
        tour.enter(.vehicles)
        #expect(tour.step == nil)
        tour.start(replay: true)
        tour.enter(.discover)
        #expect(tour.step == .discover)
        tour.skip(model: model)
        tour.enter(.vehicles)
        #expect(tour.step == nil)
        tour.start(replay: true)
        #expect(tour.step == .welcome)
        tour.enter(.vehicles)
        #expect(tour.step == .vehicles)
        #expect(model.seenTips.isEmpty)
    }

    @Test func offscreenAndStaleTargetsDoNotCountAsVisits() {
        let tour = FirstRunTour()
        tour.start()
        tour.finish()
        tour.enter(.search)
        tour.measure(CGRect(x: 10, y: 20, width: 94, height: 44), for: .search)
        #expect(tour.target != nil)
        tour.enter(.parked)
        tour.measure(CGRect(x: 10, y: 20, width: 94, height: 44), for: .search)
        #expect(tour.target == nil)
        tour.enter(.search)
        #expect(tour.step == .search)
        #expect(tour.seen.isEmpty)
    }

    @Test func closedDuoLeavesStatusColumnClearEvenInAnEdgeToEdgeWindow() {
        let room = TourOverlay.cardSpace(window: CGSize(width: 466, height: 678), safe: EdgeInsets(),
                                        target: CGRect(x: 30, y: 380, width: 112, height: 112),
                                        column: CGSize(width: 84, height: 174))
        #expect(room.maxX <= 466 - 84 - 12)
    }

    @Test func shortCoverageSummaryFitsDiscoverReportsAndShortcuts() {
        let panel = PanelModel()
        panel.headerHeight = 82
        for vertical in [true, false] {
            panel.verticalTabs = vertical
            panel.summaryContentHeight = panel.minimumBodyHeight
            let tabSpace = vertical ? PanelMetrics.cornerInset : panel.bottomTabInset
            let room = panel.summaryHeight - panel.headerHeight - PanelMetrics.contentTop - tabSpace
            #expect(room >= PanelMetrics.reportHeight + PanelMetrics.reportGap + PanelMetrics.communityButtonHeight)
        }
    }

    @Test func openMenuAndTabsStayTappableAcrossDisplays() {
        for (size, safe, vertical) in [
            (CGSize(width: 466, height: 678), EdgeInsets(top: 0, leading: 0, bottom: 34, trailing: 84), true),
            (CGSize(width: 951, height: 669), EdgeInsets(top: 30, leading: 0, bottom: 20, trailing: 0), true),
            (CGSize(width: 393, height: 852), EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0), false),
            (CGSize(width: 320, height: 568), EdgeInsets(), false)
        ] {
            let window = CGRect(origin: .zero, size: size)
            let rail = RailLayer.railFrame(window: size, inPanel: size.width < 700, vertical: vertical, trailing: 24, bottom: 24)
            let buttons = MapButtonFrames(profile: CGRect(x: size.width - 68, y: 174, width: 48, height: 48))
            let targets = [
                TourOverlay.tabFrame(.search, in: rail, vertical: vertical, rtl: false),
                TourOverlay.tabFrame(.search, in: rail, vertical: vertical, rtl: true),
                CGRect(x: 22, y: size.height * 0.48, width: min(size.width - 90, 300), height: 46)
            ]
            for target in targets {
                let card = TourOverlay.cardSpace(window: size, safe: safe, target: target, rail: rail,
                                                vertical: vertical, profile: buttons.profile, panelTop: size.height * 0.38)
                #expect(window.contains(card) && !card.intersects(target))
                #expect(!card.intersects(rail) && !card.intersects(buttons.profile) && !card.intersects(buttons.locate))
                #expect(card.width >= 220 && card.height > 142)
            }
        }
    }
}

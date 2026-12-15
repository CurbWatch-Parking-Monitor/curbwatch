import SwiftUI
import Testing
import UIKit
@testable import CurbWatch

@MainActor
@Suite struct PanelMotionTests {
    @Test(arguments: [CGFloat(44), CGFloat(48)])
    func onlyProfileAndLocateInterceptMapTouches(_ diameter: CGFloat) {
        let profile = CGRect(x: 320, y: 90, width: diameter, height: diameter)
        let frames = MapButtonFrames(profile: profile, railTop: 480)
        #expect(frames.profile == profile)
        #expect(frames.locate == profile.offsetBy(dx: 0, dy: diameter + 9))
        #expect(frames.contains(CGPoint(x: profile.midX, y: profile.midY)))
        #expect(frames.contains(CGPoint(x: profile.midX, y: frames.locate.midY)))
        #expect(!frames.contains(CGPoint(x: profile.midX, y: (profile.maxY + frames.locate.minY) / 2)))
        for slot in [2, 3] {
            let y = profile.midY + CGFloat(slot) * (diameter + 9)
            #expect(!frames.contains(CGPoint(x: profile.midX, y: y)))
        }
    }

    @Test func mapButtonsMoveTogetherOnlyWhenLocateWouldOverlapTheRail() {
        let profile = CGRect(x: 720, y: 16, width: 44, height: 44)
        let frames = MapButtonFrames(profile: profile, railTop: 100)
        #expect(frames.profile.maxX < profile.midX - PanelRail.width / 2)
        #expect(frames.locate.midX == frames.profile.midX)
        #expect(frames.locate.maxY > 100)
        #expect(MapButtonFrames(profile: profile, railTop: 130).profile == profile)
    }

    @Test func foldedDuoUsesWindowEdgesOnFirstFrame() {
        let screen = CGSize(width: 466, height: 678)
        let frame = RailLayer.railFrame(window: screen, inPanel: true, vertical: true, trailing: 84, bottom: 34)
        #expect(frame.maxX == 438)
        #expect(frame.maxY == 650)
        let profile = CGRect(x: 394, y: 174, width: 48, height: 48)
        let buttons = MapButtonFrames(profile: profile, railTop: frame.minY)
        #expect(frame.minY >= buttons.locate.maxY + 10)
        let expanded = RailLayer.railFrame(window: screen, inPanel: true, vertical: true, trailing: 0, bottom: 0)
        #expect(expanded == frame)
        let inner = RailLayer.railFrame(window: CGSize(width: 951, height: 669),
                                        inPanel: false, vertical: true, trailing: 16, bottom: 42)
        #expect(inner.maxX == 935)
        #expect(inner.maxY == 627)
    }

    @Test(arguments: [true, false])
    func fiveNativeTabsKeepIdentityAndFollowSearch(vertical: Bool) async throws {
        let size = vertical ? CGSize(width: 52, height: 246) : CGSize(width: 358, height: 62)
        let host = NavigationTabBar(frame: CGRect(origin: .zero, size: size))
        let panel = PanelModel()
        host.update(selection: .risk, vertical: vertical, parked: false, hasCars: false, balanceDue: false)
        host.layoutIfNeeded()
        let items = try #require(host.bar.items)
        try #require(items.count == 5)
        #expect(host.bar.selectedItem === items.first)
        host.onSelection = { $0.open(in: panel, carCount: 1) }
        for tab in [PanelTab.discover, .parked, .vehicles, .search, .risk] {
            let item = items[tab.rawValue]
            host.tabBar(host.bar, didSelect: item)
            if tab == .risk { await Task.yield() }
            #expect(PanelTab(panel: panel) == tab)
            host.update(selection: tab, vertical: vertical, parked: true, hasCars: true, balanceDue: true)
            #expect(host.bar.selectedItem === item)
            #expect(item.image != nil)
            #expect(item.accessibilityLabel?.isEmpty == false)
            #expect((item.title == nil) == vertical)
        }
    }

    @Test func normalPhoneLeavesRoomBelowTheContentAndRevealsDuringThePull() {
        let panel = PanelModel()
        panel.size = .full
        panel.noteBottomInset(34, atHeight: 636)
        panel.size = .peek
        #expect(!panel.hasRail && panel.hasBottomTabs)
        let window = CGSize(width: 402, height: 874)
        let bar = RailLayer.railFrame(window: window, inPanel: true, vertical: false, trailing: 16, bottom: 42)
        #expect(bar.midX == window.width / 2)
        #expect(bar.maxY == 846)
        #expect(bar.height == PanelRail.bottomHeight)
        let sheetTop = window.height - panel.summaryHeight - panel.bottomInset - 8
        let contentBottom = sheetTop + panel.headerHeight + PanelMetrics.contentTop + panel.summaryContentHeight
        #expect(bar.minY - contentBottom == PanelRail.bottomGap)
        func position(_ top: CGFloat) -> CGFloat {
            RailLayer.revealedFrame(bar, windowHeight: window.height, sheetTop: top,
                                    inPanel: true, peekHeight: panel.peekHeight, vertical: false).minY
        }
        #expect(position(770) >= window.height)
        #expect(position(700) > bar.minY && position(700) < window.height)
        #expect(position(sheetTop) == bar.minY)
        #expect(position(0) == bar.minY)
        var buttons = MapButtonFrames(profile: CGRect(x: 320, y: 90, width: 44, height: 44))
        buttons.visibleBottom = buttons.locate.minY
        #expect(!buttons.contains(CGPoint(x: buttons.locate.midX, y: buttons.locate.midY)))
    }

    @Test func landscapeDoesNotTurnStandardPhoneTabsIntoARail() {
        let panel = PanelModel()
        panel.isBottomPanel = false
        #expect(!panel.verticalTabs && panel.bottomTabInset == 0)
        for window in [CGSize(width: 667, height: 375), CGSize(width: 874, height: 402)] {
            let frame = RailLayer.railFrame(window: window, inPanel: false, vertical: false,
                                            trailing: 16, bottom: 29, panelEdge: 398)
            #expect(frame.minX > 398)
            #expect(frame.width >= 44 * 5)
            #expect(frame.maxY == window.height - 29)
            #expect(frame.height == PanelRail.bottomHeight)
        }
    }

    @Test func foldedBarMovesAsOnePieceBeforeReachingMedium() {
        let window = CGSize(width: 466, height: 678)
        let anchor = RailLayer.railFrame(window: window, inPanel: true, vertical: true, trailing: 84, bottom: 34)
        var previous = CGFloat.infinity
        for top in stride(from: 564, through: 0, by: -4) {
            let rect = RailLayer.revealedFrame(anchor, windowHeight: window.height, sheetTop: CGFloat(top),
                                                inPanel: true, peekHeight: 92, vertical: true)
            #expect(rect.minY <= previous)
            #expect(rect.minX == anchor.minX && rect.size == anchor.size)
            if top == 564 { #expect(rect.minY >= window.height) }
            if top == 460 { #expect(rect.minY > anchor.minY && rect.minY < window.height) }
            if top <= 340 { #expect(rect == anchor) }
            previous = rect.minY
        }
    }

    @Test func discoveryFitsBesideTheHeaderWithoutRaisingTheSummary() {
        let panel = PanelModel()
        panel.verticalTabs = true
        panel.noteBottomInset(34, atHeight: 636)
        let height = panel.summaryHeight + panel.bottomInset
        #expect(height == panel.headerHeight + PanelMetrics.contentTop + panel.summaryContentHeight + PanelMetrics.cornerInset)
        #expect(height >= PanelRail.height + 2 * PanelMetrics.cornerInset)
        panel.showSection(.discover)
        #expect(height == panel.summaryHeight + panel.bottomInset)
    }

    @Test func firstPullFromFullAlreadyKnowsTheMediumHeight() {
        let panel = PanelModel()
        panel.size = .full
        let unmeasured = panel.summaryHeight
        panel.noteBottomInset(34, atHeight: 636)
        let resting = panel.summaryHeight
        #expect(abs(resting - (unmeasured - 34)) < 1)

        // The margin contracts below medium while the finger is still down.
        panel.noteBottomInset(18, atHeight: 231)
        panel.noteBottomInset(0, atHeight: panel.peekHeight)
        #expect(panel.summaryHeight == resting)
        panel.detent = PanelDetents.summary
        panel.noteBottomInset(34, atHeight: resting)
        #expect(panel.summaryHeight == resting)
    }

    @Test func directCollapseKeepsTheRestingHeights() {
        let panel = PanelModel()
        panel.size = .full
        panel.noteBottomInset(34, atHeight: 636)
        let resting = panel.summaryHeight
        panel.detent = PanelDetents.peek
        panel.noteBottomInset(0, atHeight: panel.peekHeight)
        #expect(panel.size == .peek)
        #expect(panel.summaryHeight == resting)
        #expect(panel.bottomInset == 34)
    }

    @Test func fastReleaseKeepsTheSpringAndGentleReleaseIsUnchanged() throws {
        for (key, velocity, expected): (String, CGFloat, CGFloat) in [
            ("bounds.size", 34, 10), ("position", -338, -10),
            ("transform", 9, 9), ("opacity", 34, 34)
        ] {
            let layer = CALayer()
            let spring = CASpringAnimation(keyPath: key)
            spring.isAdditive = true
            spring.duration = 0.55
            spring.damping = 29
            spring.initialVelocity = velocity
            layer.add(spring, forKey: key)
            PanelSheetGlass.Probe.limitLandingVelocity(on: layer)
            let result = try #require(layer.animation(forKey: key) as? CASpringAnimation)
            #expect(result.initialVelocity == expected)
            #expect(result.duration == spring.duration)
            #expect(result.damping == spring.damping)
        }
    }

    @Test func capsuleMaskTracksTheResize() throws {
        let layer = CALayer()
        let mask = CALayer()
        layer.mask = mask
        let resize = CASpringAnimation(keyPath: "bounds.size")
        resize.isAdditive = true
        resize.duration = 0.62
        resize.initialVelocity = 97
        layer.add(resize, forKey: "resize")
        let clip = CASpringAnimation(keyPath: "cornerRadius")
        clip.duration = resize.duration
        clip.initialVelocity = resize.initialVelocity
        mask.add(clip, forKey: "clip")

        PanelSheetGlass.Probe.limitLandingVelocity(on: layer)
        let result = try #require(mask.animation(forKey: "clip") as? CASpringAnimation)
        #expect(result.initialVelocity == 10)
    }
}

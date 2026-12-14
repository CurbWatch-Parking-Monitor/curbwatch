import SwiftUI
import Testing
import UIKit
@testable import CurbWatch

@MainActor
@Suite struct PanelMotionTests {
    @Test(arguments: [CGFloat(44), CGFloat(48)])
    func bugButtonMatchesProfileAndLeavesMapGap(_ diameter: CGFloat) {
        let profile = CGRect(x: 320, y: 90, width: diameter, height: diameter)
        let frames = MapButtonFrames(profile: profile, railTop: 480)
        #expect(frames.profile == profile)
        #expect(frames.report.size == profile.size)
        #expect(frames.report.midX == profile.midX)
        #expect(frames.report.minY > profile.maxY)
        #expect(frames.contains(CGPoint(x: profile.midX, y: profile.midY)))
        #expect(frames.contains(CGPoint(x: frames.report.midX, y: frames.report.midY)))
        #expect(!frames.contains(CGPoint(x: profile.midX, y: (profile.maxY + frames.report.minY) / 2)))
    }

    @Test func mapButtonsMoveTogetherWhenOnlyTheBugButtonWouldOverlapTheRail() {
        let profile = CGRect(x: 720, y: 16, width: 44, height: 44)
        let frames = MapButtonFrames(profile: profile, railTop: 100)
        #expect(frames.profile.maxX < profile.midX - PanelRail.width / 2)
        #expect(frames.report.midX == frames.profile.midX)
        #expect(frames.report.maxY > 100)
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

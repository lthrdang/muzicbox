import Foundation
import Testing
@testable import MuzicBox

@Suite(.serialized) @MainActor struct TourGuideTests {
    private static let suiteName = "local.muzicbox.tour-tests"

    private func freshDefaults() -> UserDefaults {
        let d = UserDefaults(suiteName: Self.suiteName)!
        d.removePersistentDomain(forName: Self.suiteName)
        return d
    }

    @Test func showsOnceAtFirstLaunch() {
        let defaults = freshDefaults()
        let guide = TourGuide(defaults: defaults)
        #expect(guide.showsAtLaunch)
        guide.start()
        #expect(guide.index == 0)
        #expect(!TourGuide(defaults: defaults).showsAtLaunch)
    }

    @Test func showingAStepDoesNotMarkTheTourSeen() {
        let defaults = freshDefaults()
        TourGuide(defaults: defaults).show(3)
        #expect(TourGuide(defaults: defaults).showsAtLaunch)
    }

    @Test func walksForwardAndBackThenFinishes() {
        let guide = TourGuide(defaults: freshDefaults())
        guide.start()
        guide.back()
        #expect(guide.index == 0)
        guide.next()
        guide.next()
        guide.back()
        #expect(guide.index == 1)
        for _ in 0..<TourGuide.steps.count { guide.next() }
        #expect(guide.index == nil)
    }

    @Test func skipEndsTheTour() {
        let guide = TourGuide(defaults: freshDefaults())
        guide.start()
        guide.finish()
        #expect(guide.step == nil)
    }

    @Test func everyTargetIsUsedOnceAndTheTourOpensWithoutOne() {
        let targets = TourGuide.steps.compactMap(\.target)
        #expect(TourGuide.steps.first?.target == nil)
        #expect(Set(targets).count == targets.count)
        #expect(Set(targets) == Set(TourTarget.allCases))
    }
}

@Suite struct TourPlacementTests {
    let area = CGSize(width: 1440, height: 860)
    let card = CGSize(width: 380, height: 200)

    @Test func noTargetCentresTheCard() {
        let o = TourPlacement.cardOrigin(hole: nil, card: card, in: area)
        #expect(o == CGPoint(x: 530, y: 330))
    }

    @Test func cardGoesUnderATopBarControl() {
        let hole = CGRect(x: 170, y: 8, width: 90, height: 36)
        let o = TourPlacement.cardOrigin(hole: hole, card: card, in: area)
        #expect(o.y == hole.maxY + TourPlacement.gap)
    }

    @Test func cardGoesAboveATallStrip() {
        let hole = CGRect(x: 1220, y: 400, width: 210, height: 450)
        let o = TourPlacement.cardOrigin(hole: hole, card: card, in: area)
        #expect(o.y == hole.minY - TourPlacement.gap - card.height)
        #expect(o.x + card.width <= area.width - TourPlacement.margin)
    }

    @Test func cardStaysInsideTheWindowAtTheLeftEdge() {
        let hole = CGRect(x: 0, y: 8, width: 40, height: 30)
        let o = TourPlacement.cardOrigin(hole: hole, card: card, in: area)
        #expect(o.x == TourPlacement.margin)
    }

    @Test func fullHeightStripGetsTheCardBesideIt() {
        let hole = CGRect(x: 270, y: 90, width: 270, height: 750)
        let o = TourPlacement.cardOrigin(hole: hole, card: card, in: area)
        #expect(o.x == hole.maxX + TourPlacement.gap)
    }

    @Test func fullHeightStripAtTheRightEdgeGetsTheCardOnItsLeft() {
        let hole = CGRect(x: 1220, y: 90, width: 210, height: 750)
        let o = TourPlacement.cardOrigin(hole: hole, card: card, in: area)
        #expect(o.x == hole.minX - TourPlacement.gap - card.width)
    }

    @Test func targetFillingTheWindowFallsBackToTheCentre() {
        let hole = CGRect(x: 0, y: 0, width: 1440, height: 860)
        let o = TourPlacement.cardOrigin(hole: hole, card: card, in: area)
        #expect(o == CGPoint(x: 530, y: 330))
    }
}

import AppKit
import Testing
@testable import MuzicBox

@MainActor
@Suite struct EdgeBadgeTests {
    private let area = CGRect(x: 100, y: 50, width: 1000, height: 800)
    private let size = CGSize(width: 42, height: 120)

    @Test func docksToTheNearestSide() {
        let left = EdgeBadgePlacement.docked(center: CGPoint(x: 400, y: 450), in: area, displayUUID: "A")
        #expect(left == EdgeBadgePlacement(side: .left, height: 0.5, displayUUID: "A"))
        #expect(left.frame(size: size, in: area).minX == area.minX)
        let right = EdgeBadgePlacement.docked(center: CGPoint(x: 700, y: 450), in: area, displayUUID: nil)
        #expect(right.side == .right)
        #expect(right.frame(size: size, in: area).maxX == area.maxX)
    }

    @Test(arguments: [-5000.0, 50, 450, 850, 5000])
    func staysOnScreenAtEveryHeightAndSize(y: Double) {
        let p = EdgeBadgePlacement.docked(center: CGPoint(x: 5000, y: y), in: area, displayUUID: nil)
        for s in [size, CGSize(width: 310, height: 260)] {
            #expect(area.contains(p.frame(size: s, in: area)))
        }
    }

    @Test func expandingKeepsTheDockedEdgeAndCentre() {
        let p = EdgeBadgePlacement(side: .right, height: 0.5)
        let tab = p.frame(size: size, in: area), open = p.frame(size: CGSize(width: 310, height: 260), in: area)
        #expect(tab.maxX == open.maxX)
        #expect(tab.midY == open.midY)
    }

    @Test func reachesTheScreenEdgeOnceTheDockIsHidden() {
        let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080), visible = CGRect(x: 60, y: 0, width: 1860, height: 1050)
        let p = EdgeBadgePlacement(side: .left, height: 0.5)
        let beside = p.frame(size: size, in: EdgeBadgePlacement.area(screen: screen, visible: visible, dockShown: true))
        let hidden = p.frame(size: size, in: EdgeBadgePlacement.area(screen: screen, visible: visible, dockShown: false))
        #expect(beside.minX == 60)
        #expect(hidden.minX == 0)
        #expect(hidden.minY == beside.minY)
    }

    @Test func placementSurvivesRelaunch() {
        let name = "EdgeBadgeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(EdgeBadgePlacement.load(from: defaults) == EdgeBadgePlacement())
        let p = EdgeBadgePlacement(side: .left, height: 0.25, displayUUID: "B")
        p.save(to: defaults)
        #expect(EdgeBadgePlacement.load(from: defaults) == p)
    }

    @Test func panelFloatsOverFullScreenAppsAndTakesClicksWithoutFocus() {
        _ = NSApplication.shared
        let p = EdgeBadgeControl.makePanel()
        #expect(p.styleMask.contains(.nonactivatingPanel))
        #expect(p.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]))
        #expect(p.level.rawValue > NSWindow.Level.floating.rawValue)
        #expect(!p.hidesOnDeactivate && !p.ignoresMouseEvents)
        #expect(!p.canBecomeKey && !p.canBecomeMain)
    }

    @Test func collapsedBadgeDoesNotAskForFastMeters() {
        _ = NSApplication.shared
        let p = EdgeBadgeControl.makePanel()
        #expect(!AppModel.canShowMeters(p))
        p.showsMeters = true
        #expect(AppModel.canShowMeters(p))
        #expect(AppModel.canShowMeters(NSPanel()))
    }
}

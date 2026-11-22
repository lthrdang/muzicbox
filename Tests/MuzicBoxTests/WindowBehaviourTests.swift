import AppKit
import Testing
@testable import MuzicBox

@MainActor
@Suite struct WindowBehaviourTests {
    @Test func volumeHUDShowsOverFullScreenAppsWithoutTakingFocus() {
        _ = NSApplication.shared
        let p = VolumeHUD.makePanel()
        #expect(p.styleMask.contains(.nonactivatingPanel))
        #expect(p.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]))
        #expect(!p.collectionBehavior.contains(.moveToActiveSpace))
        #expect(p.level.rawValue >= NSWindow.Level.screenSaver.rawValue)
        #expect(!p.hidesOnDeactivate)
        #expect(p.ignoresMouseEvents)
        #expect(!p.canBecomeMain)
    }

    @Test func menuBarPanelFilterMatchesOnlyTheMenuBarExtraPanel() {
        #expect(AppModel.isMenuBarPanel(className: "MenuBarExtraWindow"))
        #expect(AppModel.isMenuBarPanel(className: "SwiftUI.MenuBarExtraWindow"))
        #expect(!AppModel.isMenuBarPanel(className: "NSStatusBarWindow"))
        #expect(!AppModel.isMenuBarPanel(className: "MenuBarExtraStatusBarWindow"))
        #expect(!AppModel.isMenuBarPanel(className: "SwiftUI.AppKitWindow"))
        #expect(!AppModel.isMenuBarPanel(className: "NSPanel"))
    }

    @Test func mixerWindowIDIsReadableOffTheMainActor() async {
        let id = await Task.detached { AppModel.mixerWindowID }.value
        #expect(id == "mixer")
    }
}

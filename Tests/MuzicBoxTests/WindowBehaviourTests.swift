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

    @Test func firstDescendantFindsANestedViewOfTheType() {
        let root = NSView()
        let middle = NSView()
        let button = NSButton()
        root.addSubview(NSView())
        root.addSubview(middle)
        middle.addSubview(button)
        #expect(root.firstDescendant(of: NSButton.self) === button)
        #expect(root.firstDescendant(of: NSTextField.self) == nil)
        #expect(button.firstDescendant(of: NSButton.self) === button)
    }

    @Test func mixerWindowIDIsReadableOffTheMainActor() async {
        let id = await Task.detached { AppModel.mixerWindowID }.value
        #expect(id == "mixer")
    }
}

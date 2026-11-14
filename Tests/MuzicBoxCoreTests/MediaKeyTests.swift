import Testing
@testable import MuzicBoxCore

@Suite struct MediaKeyTests {
    @Test func decodesSystemDefinedData1() {
        // Volume up, key down: type 0 << 16 | 0x0A << 8
        #expect(MediaKey.decode(data1: 0x0000_0A00)! == (MediaKey.volumeUp, true, false))
        // Volume down, key up
        #expect(MediaKey.decode(data1: 0x0001_0B00)! == (MediaKey.volumeDown, false, false))
        // Mute, down, repeat
        #expect(MediaKey.decode(data1: 0x0007_0A01)! == (MediaKey.mute, true, true))
        // Play/pause (16) is not ours
        #expect(MediaKey.decode(data1: 0x0010_0A00) == nil)
    }

    @Test func masterSteps() {
        #expect(MediaKey.nextMaster(-30, up: true, fine: false) == -28)
        #expect(MediaKey.nextMaster(-30, up: false, fine: false) == -32)
        #expect(MediaKey.nextMaster(-23.3, up: true, fine: false) == -22)
        #expect(MediaKey.nextMaster(-23.3, up: false, fine: false) == -24)
        #expect(MediaKey.nextMaster(-1, up: true, fine: false) == 0)
        #expect(MediaKey.nextMaster(0, up: true, fine: false) == 0, "never above 0 dB")
        #expect(MediaKey.nextMaster(-59, up: false, fine: false) == -60)
        #expect(MediaKey.nextMaster(-60, up: false, fine: false) == -60)
        #expect(MediaKey.nextMaster(-30, up: true, fine: true) == -29.5)
        #expect(MediaKey.nextMaster(-.infinity, up: true, fine: false) == -58)
    }
}

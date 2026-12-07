import Foundation
import JavaScriptCore
import Testing
@testable import MuzicBox

@Suite struct RemotePageTests {
    private var script: String {
        let html = RemotePage.html
        guard let start = html.range(of: "<script>"), let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex) else {
            return ""
        }
        return String(html[start.upperBound..<end.lowerBound])
    }

    @Test func scriptParses() {
        let ctx = JSGlobalContextCreate(nil)
        defer { JSGlobalContextRelease(ctx) }
        let source = JSStringCreateWithUTF8CString(script)
        defer { JSStringRelease(source) }
        var exception: JSValueRef?
        #expect(!script.isEmpty)
        #expect(JSCheckScriptSyntax(ctx, source, nil, 1, &exception), "remote page script has a syntax error")
    }

    @Test func usesTheSplitBuses() {
        let s = script
        #expect(s.contains("{reverb: nest(") && s.contains("{echo: nest("))
        #expect(s.contains("\"revDb\"") && s.contains("\"echoDb\""))
        #expect(!s.contains("s.fx") && !s.contains("fxSet") && !s.contains("\"fxDb\""))
    }
}

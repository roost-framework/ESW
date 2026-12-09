import Foundation
import Testing
import ESW

private struct Money: CustomStringConvertible, ESWRenderable {
    var description: String { "<€5>" }
}

private struct User: ESWRenderable {
    let name: String
    let passwordHash = "secret"
    var eswValue: ESWValue { .unsafe(name) }
}

@Suite("ESWRenderable output")
struct RenderableTests {
    /// Typed output must match the `ESW.escape(Any?)` rules it replaces, in both buffers.
    private func check<T: ESWRenderable>(_ value: T, _ expected: String, matchesEscape: Bool = true, sourceLocation: SourceLocation = #_sourceLocation) {
        var buffer = ESWBuffer(), live = ESWLiveBuffer()
        buffer.appendEscaped(value)
        live.appendEscaped(value)
        #expect(buffer.finalize() == expected, sourceLocation: sourceLocation)
        #expect(live.finalize().dynamics == [expected], sourceLocation: sourceLocation)
        if matchesEscape { #expect(ESW.escape(value) == expected, sourceLocation: sourceLocation) }
    }

    @Test func supportedTypesMatchEscape() throws {
        check("a<b" as Substring, "a&lt;b")
        check("'" as Character, "&#39;")
        check(Int8(-8), "-8"); check(Int16(16), "16"); check(Int32(32), "32"); check(Int64(-64), "-64")
        check(UInt(1), "1"); check(UInt8(8), "8"); check(UInt16(16), "16"); check(UInt32(32), "32"); check(UInt64(64), "64")
        check(Float(1.5), "1.5"); check(3.14, "3.14"); check(Double.infinity, "inf")
        check(true, "true"); check(false, "false")
        check(ESWValue.safe("<b>"), "<b>"); check(ESWValue.unsafe("<b>"), "&lt;b&gt;")
        let uuid = try #require(UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F"))
        check(uuid, "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")
    }

    @Test func optionalsUnwrapAndNilIsEmpty() {
        check(Int?.none, ""); check(Int?.some(7), "7")
        check(Double??.some(nil), ""); check(Character???.some("&"), "&amp;")
        check(ESWValue?.some(.safe("<i>")), "<i>")
    }

    @Test func applicationTypesOptIn() {
        check(Money(), "&lt;€5&gt;")
        // A custom `eswValue` is template-only; `ESW.escape(Any?)` keeps its old description fallback.
        check(User(name: "<Ada>"), "&lt;Ada&gt;", matchesEscape: false)
        let user = User(name: "Ada")
        #expect(#hesw("<p>{user}</p><p>{render(\"<b>x</b>\")}</p>") == "<p>Ada</p><p><b>x</b></p>")
    }
}

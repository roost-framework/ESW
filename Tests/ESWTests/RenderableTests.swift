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
        check(Decimal(string: "19.99")!, "19.99"); check(Decimal?.none, "")
    }

    /// Typed attributes must match the `ESW.attribute(_:Any?)` rules they replace.
    private func attribute<T: ESWRenderable>(_ name: String, _ value: T, _ expected: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(ESW.attribute(name, value) == expected, sourceLocation: sourceLocation)
        #expect(ESW.attributes([name: value]) == expected, sourceLocation: sourceLocation)
    }

    @Test func attributeTypesMatchUntypedRules() {
        attribute("title", "a\"<b" as Substring, " title=\"a&quot;&lt;b\"")
        attribute("tabindex", -1, " tabindex=\"-1\""); attribute("value", 2.5, " value=\"2.5\"")
        attribute("value", Decimal(string: "19.99")!, " value=\"19.99\"")
        attribute("hidden", true, " hidden"); attribute("hidden", false, "")
        attribute("aria-expanded", false, " aria-expanded=\"false\""); attribute("data-on", true, " data-on=\"true\"")
        attribute("title", String?.none, ""); attribute("title", String??.some(nil), "")
        attribute("title", Int??.some(4), " title=\"4\""); attribute("hidden", Bool?.some(true), " hidden")
        attribute("title", ESWValue.safe("<b>"), " title=\"&lt;b&gt;\""); attribute("title", ESWValue.unsafe("<b>"), " title=\"&lt;b&gt;\"")
        attribute("bad name", 1, "")
        attribute("title", Money(), " title=\"&lt;€5&gt;\"")
        // A custom `eswValue` renders in attributes too, never the stored properties.
        #expect(ESW.attribute("title", User(name: "<Ada>")) == " title=\"&lt;Ada&gt;\"")
        let user = User(name: "Ada"), price = Decimal(string: "5")!, count: Int? = nil
        #expect(#hesw("<p title={user} data-price={price} data-count={count}>{price}</p>") == "<p title=\"Ada\" data-price=\"5\">5</p>")
    }

    @Test func classListsMixTypes() {
        let active = true, inactive = false, extra: String? = nil, user = User(name: "<u>")
        #expect(#hesw(#"<p class={["button", active ? "active" : nil]}></p>"#) == "<p class=\"button active\"></p>")
        #expect(#hesw(#"<p class={["a", inactive, nil, "", extra, 3, user, render("<b>")]}></p>"#) == "<p class=\"a 3 &lt;u&gt; &lt;b&gt;\"></p>")
        let names = ["x", "y"], optionals: [String?] = ["x", nil, "z"], empty: [String] = []
        #expect(#hesw("<p class={names}></p><p class={optionals}></p><p class={empty}></p>") == "<p class=\"x y\"></p><p class=\"x z\"></p><p class=\"\"></p>")
        // Arrays outside `class` keep their old (debug) rendering.
        #expect(ESW.attribute("title", ["a"]) == " title=\"[&quot;a&quot;]\"")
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

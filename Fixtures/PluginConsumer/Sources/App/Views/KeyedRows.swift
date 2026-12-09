import ESW
import Foundation

struct KeyedRow {
    let id: Int
    let name: String
}

@ESWTemplate("keyed-rows.live.hesw")
struct KeyedRows {
    let rows: [KeyedRow]
}

// Shared wire fixtures exercise the real Swift compiler and JSON encoder in Node
// and in the browser, without requiring a particular HTTP framework adapter.
struct KeyedWireUpdate: Encodable {
    let revision: Int
    let baseRevision: Int?
    let render: ESWLivePatch
    let expectedHTML: String
}

func keyedWireFixture() throws -> String {
    let states: [[(Int, String)]] = [
        [(1, "One"), (2, "Two")],
        [(3, "Three"), (1, "One"), (2, "Two")],
        [(2, "Two"), (3, "Three"), (1, "One")],
        [(2, "<Changed>"), (3, "Three"), (1, "One")],
        [(2, "<Changed>"), (1, "One")],
        [],
        [(1, "Restored"), (2, "Two")],
        [(1, "First"), (1, "Second")],
        [(1, "First"), (2, "Two")],
    ]
    let renders = states.map { state in
        KeyedRows(rows: state.map { KeyedRow(id: $0.0, name: $0.1) }).render()
    }
    let updates = renders.enumerated().map { index, render in
        KeyedWireUpdate(revision: index + 1, baseRevision: index == 0 ? nil : index,
                        render: index == 0 ? render.snapshot : renders[index - 1].diff(to: render),
                        expectedHTML: render.html)
    }
    return String(decoding: try JSONEncoder().encode(updates), as: UTF8.self)
}

struct NestedGroup {
    let name: String
    let items: [String]
}

@ESWTemplate("nested-rows.live.hesw")
struct NestedRows {
    let title: String
    let showCount: Bool
    let groups: [NestedGroup]
}

/// Unkeyed `:for` and `:if` occupy stable slots, so every update after the first is incremental.
func nestedWireFixture() throws -> String {
    let a = NestedGroup(name: "A", items: ["1", "2"]), b = NestedGroup(name: "B", items: [])
    let c = NestedGroup(name: "C", items: ["3"])
    let states: [(Bool, [NestedGroup])] = [
        (false, [a, b]),
        (true, [a, b]),
        (true, [a, b, c]),
        (true, [a, c]),
        (true, [NestedGroup(name: "A", items: ["1", "<2>"]), c]),
        (false, [NestedGroup(name: "A", items: []), c]),
        (false, []),
        (false, [a, b]),
    ]
    let renders = states.map { NestedRows(title: "Groups", showCount: $0.0, groups: $0.1).render() }
    let updates = renders.enumerated().map { index, render in
        KeyedWireUpdate(revision: index + 1, baseRevision: index == 0 ? nil : index,
                        render: index == 0 ? render.snapshot : renders[index - 1].diff(to: render),
                        expectedHTML: render.html)
    }
    return String(decoding: try JSONEncoder().encode(updates), as: UTF8.self)
}

@ESWTemplate("live-card.live.hesw")
struct LiveCardPage {
    let title: String
    let note: String
    let showNote: Bool
    let rows: [String]
}

/// A live component and the content passed to it patch value by value: title, branch,
/// slot value, row append, row removal, empty list.
func componentWireFixture() throws -> String {
    let states = [
        LiveCardPage(title: "Card", note: "n", showNote: false, rows: ["a"]),
        LiveCardPage(title: "<Card>", note: "n", showNote: false, rows: ["a"]),
        LiveCardPage(title: "<Card>", note: "n", showNote: true, rows: ["a"]),
        LiveCardPage(title: "<Card>", note: "<m>", showNote: true, rows: ["a"]),
        LiveCardPage(title: "<Card>", note: "<m>", showNote: true, rows: ["a", "b"]),
        LiveCardPage(title: "<Card>", note: "<m>", showNote: true, rows: ["b"]),
        LiveCardPage(title: "<Card>", note: "<m>", showNote: true, rows: []),
    ]
    let renders = states.map { $0.render() }
    let updates = renders.enumerated().map { index, render in
        KeyedWireUpdate(revision: index + 1, baseRevision: index == 0 ? nil : index,
                        render: index == 0 ? render.snapshot : renders[index - 1].diff(to: render),
                        expectedHTML: render.html)
    }
    return String(decoding: try JSONEncoder().encode(updates), as: UTF8.self)
}

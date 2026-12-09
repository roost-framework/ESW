import ESW

struct Person { let name: String }
struct PersonColumn { let label: String }

struct PersonTable: ESWComponent {
    static func render(people: [Person], column: [ESWSlot<PersonColumn, Person>]) -> String {
        let header = column.map { "<th>\(ESW.escape($0.attributes.label))</th>" }.joined()
        let rows = people.map { person in
            "<tr>" + column.map { "<td>\($0.render(person))</td>" }.joined() + "</tr>"
        }.joined()
        return "<table><thead>\(header)</thead><tbody>\(rows)</tbody></table>"
    }
}

// Declared outside the old "attributes, slots alphabetically, content last" order;
// notice.hesw passes the arguments in yet another order.
struct Notice: ESWComponent {
    static func render(content: String, tone: String, footer: String = "", label: String) -> String {
        "<aside class=\"\(tone)\"><b>\(ESW.escape(label))</b>\(content)<small>\(footer)</small></aside>"
    }
}

struct Pill: ESWComponent {
    static func render(text: String, active: Bool = false) -> String {
        "<span\(active ? " class=\"active\"" : "")>\(ESW.escape(text))</span>"
    }
}

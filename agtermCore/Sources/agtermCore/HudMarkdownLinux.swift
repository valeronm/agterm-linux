#if canImport(Glibc)
import Foundation

/// Swift's Foundation markdown intents are unavailable on Linux. Keep the same HUD row model and render
/// the supported markdown subset here, before the shared wrapping and SGR encoding in HudMarkdown.
extension HudMarkdown {
    static func lines(_ source: String) -> [Line] {
        let input = source.precomposedStringWithCanonicalMapping
            .components(separatedBy: "\n")
        var parser = LinuxParser(input: input)
        return parser.parse()
    }
}

private struct LinuxParser {
    typealias Line = HudMarkdown.Line
    typealias Run = HudMarkdown.Run
    typealias Style = HudMarkdown.Style

    let input: [String]
    var index = 0
    var blocks: [[Line]] = []

    mutating func parse(tight: Bool = false) -> [Line] {
        while index < input.count {
            if input[index].trimmingCharacters(in: .whitespaces).isEmpty {
                index += 1
                continue
            }
            if isFence(input[index]) {
                blocks.append(codeBlock())
            } else if isQuote(input[index]) {
                blocks.append(quoteBlock())
            } else if listMarker(input[index]) != nil {
                blocks.append(listBlock())
            } else if isTableStart(index) {
                blocks.append(tableBlock())
            } else if isRule(input[index]) {
                index += 1
                blocks.append([Line(lead: "", hang: "", runs: [], kind: .rule)])
            } else if let heading = heading(input[index]) {
                index += 1
                blocks.append([Line(lead: "", hang: "", runs: inline(heading, base: .bold))])
            } else if isRawHTML(input[index]) {
                blocks.append(htmlBlock())
            } else if isLinkDefinition(input[index]) {
                index += 1
            } else {
                blocks.append(paragraph())
            }
        }
        return blocks.enumerated().flatMap { offset, block in
            offset > 0 && !tight ? [Line.blank] + block : block
        }
    }

    private mutating func codeBlock() -> [Line] {
        index += 1
        var rows: [Line] = []
        while index < input.count, !isFence(input[index]) {
            let text = HudMarkdown.sanitized(HudMarkdown.expandTabs(input[index]))
            rows.append(Line(lead: HudMarkdown.codeIndent, hang: HudMarkdown.codeIndent,
                             runs: [Run(text: text, style: [])], kind: .code))
            index += 1
        }
        if index < input.count { index += 1 }
        return rows
    }

    private mutating func quoteBlock() -> [Line] {
        var body: [String] = []
        while index < input.count, isQuote(input[index]) {
            var line = String(input[index].dropFirst())
            if line.first == " " { line.removeFirst() }
            body.append(line)
            index += 1
        }
        var child = LinuxParser(input: body)
        return child.parse().map { line in
            Line(lead: HudMarkdown.quoteBar + line.lead, hang: HudMarkdown.quoteBar + line.hang,
                 runs: line.runs, kind: line.kind)
        }
    }

    private mutating func listBlock() -> [Line] {
        guard let first = listMarker(input[index]) else { return [] }
        let base = first.indent
        var rendered: [Line] = []
        while index < input.count, let item = listMarker(input[index]), item.indent == base {
            index += 1
            var body = [item.content]
            while index < input.count {
                let next = input[index]
                if next.trimmingCharacters(in: .whitespaces).isEmpty {
                    let following = index + 1 < input.count ? input[index + 1] : ""
                    if let marker = listMarker(following), marker.indent == base {
                        index += 1
                        break
                    }
                    if indentation(following) > base {
                        body.append("")
                        index += 1
                        continue
                    }
                    break
                }
                guard indentation(next) > base else { break }
                body.append(String(next.dropFirst(min(indentation(next), base + 2))))
                index += 1
            }
            var child = LinuxParser(input: body)
            let rows = child.parse(tight: true)
            let pad = String(repeating: " ", count: base + item.marker.count)
            for (offset, row) in rows.enumerated() {
                let lead = offset == 0 ? String(repeating: " ", count: base) + item.marker : pad
                rendered.append(Line(lead: lead + row.lead, hang: pad + row.hang,
                                     runs: row.runs, kind: row.kind))
            }
        }
        return rendered
    }

    private mutating func tableBlock() -> [Line] {
        let header = tableCells(input[index])
        index += 2 // header and separator
        var body: [[[Run]]] = []
        while index < input.count, input[index].contains("|"),
              !input[index].trimmingCharacters(in: .whitespaces).isEmpty {
            body.append(tableCells(input[index]).map { inline($0) })
            index += 1
        }
        let columns = header.count
        let headingRuns = header.map { inline($0, base: .bold) }
        let hasHeader = headingRuns.contains { !$0.isEmpty }
        let rows = (hasHeader ? [headingRuns] : []) + body
        var widths = [Int](repeating: 0, count: columns)
        for row in rows {
            for column in 0..<columns {
                widths[column] = max(widths[column], HudMarkdown.width(column < row.count ? row[column] : []))
            }
        }
        func border(_ left: String, _ join: String, _ right: String) -> Line {
            let spans = widths.map { String(repeating: "─", count: $0 + 2) }
            return Line(lead: "", hang: "", runs: [Run(text: left + spans.joined(separator: join) + right, style: [])],
                        kind: .table)
        }
        func framed(_ cells: [[Run]]) -> Line {
            var runs = [Run(text: "│ ", style: [])]
            for column in 0..<columns {
                if column > 0 { runs.append(Run(text: " ", style: [])) }
                let cell = column < cells.count ? cells[column] : []
                runs += cell
                let padding = widths[column] - HudMarkdown.width(cell) + 1
                runs.append(Run(text: String(repeating: " ", count: padding) + "│", style: []))
            }
            return Line(lead: "", hang: "", runs: runs, kind: .table)
        }
        var output = [border("┌", "┬", "┐")]
        for (offset, row) in rows.enumerated() {
            output.append(framed(row))
            if offset == 0 && hasHeader { output.append(border("├", "┼", "┤")) }
        }
        output.append(border("└", "┴", "┘"))
        return output
    }

    private mutating func htmlBlock() -> [Line] {
        let start = input[index]
        var rows: [Line] = []
        let closing = start.hasPrefix("<div") ? "</div>" : nil
        repeat {
            rows.append(Line(lead: "", hang: "", runs: [Run(text: HudMarkdown.sanitized(input[index]), style: [])]))
            index += 1
        } while index < input.count && closing != nil && !input[index - 1].contains(closing!)
        return rows
    }

    private mutating func paragraph() -> [Line] {
        var source: [String] = []
        while index < input.count {
            let line = input[index]
            if line.trimmingCharacters(in: .whitespaces).isEmpty { break }
            if !source.isEmpty && (isFence(line) || isQuote(line) || listMarker(line) != nil
                || isTableStart(index) || isRule(line) || heading(line) != nil || isRawHTML(line)) { break }
            source.append(line)
            index += 1
        }
        var rows: [Line] = []
        var current = ""
        for (offset, line) in source.enumerated() {
            let hard = line.hasSuffix("  ") || line.hasSuffix("\\")
            let body = hard && line.hasSuffix("\\") ? String(line.dropLast()) : line
            current += body.trimmingCharacters(in: .whitespaces)
            if hard || offset == source.count - 1 {
                rows.append(Line(lead: "", hang: "", runs: inline(current)))
                current = ""
            } else {
                current += " "
            }
        }
        return rows
    }

    private func inline(_ source: String, base: Style = []) -> [Run] {
        let chars = Array(source)
        var runs: [Run] = []
        var style = base
        var index = 0
        var mayMerge = true
        func append(_ value: String, style: Style, separate: Bool = false, link: String? = nil) {
            guard !value.isEmpty else { return }
            let value = HudMarkdown.sanitized(value)
            if !separate && mayMerge && runs.last?.style == style && runs.last?.link == link {
                runs[runs.count - 1].text += value
            } else {
                runs.append(Run(text: value, style: style, link: link))
            }
            mayMerge = !separate
        }
        while index < chars.count {
            let rest = String(chars[index...])
            if rest.hasPrefix("**") {
                if !base.contains(.bold) {
                    if style.contains(.bold) { style.remove(.bold) } else { style.insert(.bold) }
                }
                mayMerge = false
                index += 2
            } else if rest.hasPrefix("~~") {
                if style.contains(.strikethrough) {
                    style.remove(.strikethrough)
                } else {
                    style.insert(.strikethrough)
                }
                index += 2
            } else if chars[index] == "*" {
                if style.contains(.italic) { style.remove(.italic) } else { style.insert(.italic) }
                index += 1
            } else if chars[index] == "`", let end = chars[(index + 1)...].firstIndex(of: "`") {
                append(String(chars[(index + 1)..<end]), style: base, separate: true)
                index = end + 1
            } else if let link = linkText(chars, at: index) ?? bareLink(chars, at: index) {
                append(link.text, style: link.target == nil ? style : style.union(.underline), separate: true, link: link.target)
                index = link.next
            } else if let entity = numericEntity(chars, at: index) {
                append(entity.text, style: style)
                index = entity.next
            } else {
                append(String(chars[index]), style: style)
                index += 1
            }
        }
        return runs
    }

    private func linkText(_ chars: [Character], at start: Int) -> (text: String, next: Int, target: String?)? {
        if chars[start] == "<", let end = chars[(start + 1)...].firstIndex(of: ">") {
            let text = String(chars[(start + 1)..<end])
            guard let url = URL(string: text), url.scheme != nil,
                  let target = HudMarkdown.linkTarget(url) else { return nil }
            return (text, end + 1, target)
        }
        let image = chars[start] == "!"
        let open = image ? start + 1 : start
        guard open < chars.count, chars[open] == "[",
              let close = chars[(open + 1)...].firstIndex(of: "]"), close + 1 < chars.count,
              chars[close + 1] == "(" else { return nil }
        var depth = 1
        var end = close + 2
        while end < chars.count {
            if chars[end] == "(" { depth += 1 }
            if chars[end] == ")" { depth -= 1 }
            if depth == 0 { break }
            end += 1
        }
        guard depth == 0 else { return nil }
        let destination = String(chars[(close + 2)..<end])
        let target = image ? nil : URL(string: destination).flatMap(HudMarkdown.linkTarget)
        return (String(chars[(open + 1)..<close]), end + 1, target)
    }

    private static let bareLinkPattern = try? NSRegularExpression(
        pattern: #"^(?:((?i:https?|ftp)://)[\p{L}\p{N}].*|(www\.)[\p{L}\p{N}\-_].*"#
            + #"|(?:mailto:)?[A-Za-z0-9.+\-_]+@(?:[A-Za-z0-9\-_]+\.)+[A-Za-z0-9\-_]*[A-Za-z](?![A-Za-z0-9\-_]))"#)

    /// The bare URLs, `www.` hosts and mail addresses that Foundation's parser links on Darwin, by the rules of
    /// cmark-gfm's autolink extension. The extension links no URL inside open brackets; here a URL ends at an unmatched `]`.
    private func bareLink(_ chars: [Character], at start: Int) -> (text: String, next: Int, target: String?)? {
        func isWord(_ char: Character) -> Bool { char.isASCII && (char.isLetter || char.isNumber) }
        let previous = start > 0 ? chars[start - 1] : " "
        guard isWord(chars[start]) || ".+-_".contains(chars[start]), !(previous.isASCII && previous.isLetter) else { return nil }
        let rest = String(chars[start...].prefix { !$0.isWhitespace && $0 != "<" })
        guard let match = Self.bareLinkPattern?.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
              let range = Range(match.range, in: rest) else { return nil }
        let text = trimmedBareLink(rest[range])
        var address = String(text)
        if let scheme = Range(match.range(at: 1), in: rest) {
            guard linksHost(rest[scheme.upperBound...]) else { return nil }
        } else if match.range(at: 2).location != NSNotFound {
            guard previous.isWhitespace || "*_~(".contains(previous), linksHost(rest[...]) else { return nil }
            address = "http://" + address
        } else {
            guard !isWord(previous), !".+-_".contains(previous) else { return nil }
            if !address.hasPrefix("mailto:") { address = "mailto:" + address }
        }
        guard let target = URL(string: address).flatMap(HudMarkdown.linkTarget) else { return nil }
        return (String(text), start + text.count, target)
    }

    /// A host has no underscore in its last two labels.
    private func linksHost(_ text: Substring) -> Bool {
        let host = text.prefix { $0.isLetter || $0.isNumber || "-_.".contains($0) }
        return !host.split(separator: ".", omittingEmptySubsequences: false).suffix(2).contains { $0.contains("_") }
    }

    private func trimmedBareLink(_ match: Substring) -> Substring {
        var depth = 0
        var link = match.prefix {
            if $0 == "[" { depth += 1 }
            if $0 == "]" { depth -= 1 }
            return depth >= 0
        }
        while let last = link.last {
            if "?!.,:*_~'\"".contains(last) {
                link.removeLast()
            } else if last == ")", link.filter({ $0 == ")" }).count > link.filter({ $0 == "(" }).count {
                link.removeLast()
            } else if last == ";" {
                let name = link.dropLast().reversed().prefix { $0.isASCII && $0.isLetter }
                let entity = link.dropLast(1 + name.count)
                link = !name.isEmpty && entity.last == "&" ? entity.dropLast() : link.dropLast()
            } else {
                break
            }
        }
        return link
    }

    private func numericEntity(_ chars: [Character], at start: Int) -> (text: String, next: Int)? {
        guard chars[start] == "&", start + 2 < chars.count, chars[start + 1] == "#",
              let end = chars[(start + 2)...].firstIndex(of: ";") else { return nil }
        let body = String(chars[(start + 2)..<end])
        let hex = body.lowercased().hasPrefix("x")
        let digits = hex ? String(body.dropFirst()) : body
        guard let value = UInt32(digits, radix: hex ? 16 : 10), let scalar = Unicode.Scalar(value) else { return nil }
        return (String(scalar), end + 1)
    }

    private func tableCells(_ line: String) -> [String] {
        var cells = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        if line.hasPrefix("|") { cells.removeFirst() }
        if line.hasSuffix("|") { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private func isTableStart(_ at: Int) -> Bool {
        guard at + 1 < input.count, input[at].contains("|") else { return false }
        let cells = tableCells(input[at + 1])
        return !cells.isEmpty && cells.allSatisfy { cell in
            let trimmed = cell.trimmingCharacters(in: CharacterSet(charactersIn: " :-"))
            return trimmed.isEmpty && cell.contains("-")
        }
    }

    private func listMarker(_ line: String) -> (indent: Int, marker: String, content: String)? {
        let indent = indentation(line)
        let body = String(line.dropFirst(indent))
        if body.hasPrefix("- ") { return (indent, HudMarkdown.bullet, String(body.dropFirst(2))) }
        let digits = body.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, body.dropFirst(digits.count).hasPrefix(". ") else { return nil }
        return (indent, "\(digits). ", String(body.dropFirst(digits.count + 2)))
    }

    private func indentation(_ line: String) -> Int { line.prefix(while: { $0 == " " }).count }
    private func isFence(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
    private func isQuote(_ line: String) -> Bool { line.hasPrefix(">") }
    private func isRawHTML(_ line: String) -> Bool {
        line.hasPrefix("<!--") || line.hasPrefix("<div") || line.hasPrefix("</div")
    }
    private func isLinkDefinition(_ line: String) -> Bool {
        guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return false }
        return line[line.index(after: close)...].hasPrefix(": ")
    }
    private func heading(_ line: String) -> String? {
        let marks = line.prefix(while: { $0 == "#" })
        guard (1...6).contains(marks.count), line.dropFirst(marks.count).first == " " else { return nil }
        return String(line.dropFirst(marks.count + 1))
    }
    private func isRule(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        return text.count >= 3 && text.allSatisfy { $0 == "-" || $0 == "*" || $0 == "_" }
    }
}
#endif

extension HudMarkdown {
    /// sgr encodes `row` for the painter, closing every style and OSC 8 link by the end of the row. Styles are closed
    /// with their own resets, since SGR 0 would also drop the header's text color.
    static func sgr(_ row: [Run], links: HudLinkSettings) -> String {
        var out = ""
        var current: Style = []
        var link: String?
        for run in row where !run.text.isEmpty {
            let target = links.target(of: run)
            if target != link { out += hyperlink(target) }
            out += transition(from: current, to: run.style) + sanitized(run.text)
            current = run.style
            link = target
        }
        return out + transition(from: current, to: []) + (link == nil ? "" : hyperlink(nil))
    }

    private static func hyperlink(_ target: String?) -> String {
        "\u{1B}]8;;" + (target ?? "") + "\u{1B}\\"
    }

    private static func transition(from current: Style, to next: Style) -> String {
        var codes: [String] = []
        var open = current
        // SGR 22 is the only reset for bold and dim, and it ends both
        if open.contains(.bold) && !next.contains(.bold) || open.contains(.dim) && !next.contains(.dim) {
            codes.append("22")
            open.subtract([.bold, .dim])
        }
        if open.contains(.italic) && !next.contains(.italic) {
            codes.append("23")
            open.remove(.italic)
        }
        if open.contains(.underline) && !next.contains(.underline) {
            codes.append("24")
            open.remove(.underline)
        }
        if open.contains(.strikethrough) && !next.contains(.strikethrough) {
            codes.append("29")
            open.remove(.strikethrough)
        }
        let on: [(Style, String)] = [(.bold, "1"), (.dim, "2"), (.italic, "3"), (.underline, "4"), (.strikethrough, "9")]
        for (flag, code) in on where next.contains(flag) && !open.contains(flag) { codes.append(code) }
        return codes.isEmpty ? "" : "\u{1B}[" + codes.joined(separator: ";") + "m"
    }
}

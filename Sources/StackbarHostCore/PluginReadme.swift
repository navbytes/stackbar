import Foundation

/// Canonical parser for store plugin `README.md` files, shared by
/// `stackbarctl readme`, `stackbar-plugins/scripts/publish.sh`, the website,
/// and the in-app Store window.
public enum PluginReadme {
    /// Splits a store README into description, `- **Label:**` facts,
    /// `## What's new in <version>` notes, `## Highlights`, and `## FAQ`.
    public static func parse(_ markdown: String, version: String? = nil) -> StoreSite.About {
        var lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if let first = lines.first, first.hasPrefix("# ") {
            lines.removeFirst()
        }
        var facts: [StoreSite.Fact] = []
        var rest: [String] = []
        var changes: [StoreSite.Change] = []
        var highlights: [StoreSite.Highlight] = []
        var faq: [StoreSite.FAQ] = []

        var i = 0
        while i < lines.count {
            let line = lines[i]
            if isSection(line, named: ["Highlights"]) {
                i += 1
                while i < lines.count, !lines[i].hasPrefix("## ") {
                    let itemLine = lines[i]
                    if let title = h3Title(itemLine) {
                        highlights.append(StoreSite.Highlight(title: title, text: ""))
                    } else if !highlights.isEmpty {
                        if let preview = previewMarker(itemLine) {
                            highlights[highlights.count - 1].preview = preview
                        } else {
                            let existing = highlights[highlights.count - 1].text
                            highlights[highlights.count - 1].text = (existing.isEmpty ? itemLine : "\(existing)\n\(itemLine)")
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                    i += 1
                }
                continue
            }
            if isSection(line, named: ["FAQ", "Questions"]) {
                i += 1
                while i < lines.count, !lines[i].hasPrefix("## ") {
                    let itemLine = lines[i]
                    if let question = h3Title(itemLine) {
                        faq.append(StoreSite.FAQ(question: question, answer: ""))
                    } else if !faq.isEmpty {
                        let existing = faq[faq.count - 1].answer
                        faq[faq.count - 1].answer = (existing.isEmpty ? itemLine : "\(existing)\n\(itemLine)")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    i += 1
                }
                continue
            }
            if let releaseVersion = whatsNewVersion(line) {
                var notes: [String] = []
                i += 1
                while i < lines.count, !lines[i].hasPrefix("#") {
                    let itemLine = lines[i]
                    if itemLine.hasPrefix("- ") {
                        notes.append(itemLine.dropFirst(2).trimmingCharacters(in: .whitespaces))
                    } else if isContinuation(itemLine), !notes.isEmpty {
                        notes[notes.count - 1] += " " + itemLine.trimmingCharacters(in: .whitespaces)
                    }
                    i += 1
                }
                changes.append(StoreSite.Change(version: releaseVersion, notes: notes))
                continue
            }
            if let fact = parseFact(line) {
                var text = fact.text
                while i + 1 < lines.count, isContinuation(lines[i + 1]) {
                    i += 1
                    text += " " + lines[i].trimmingCharacters(in: .whitespaces)
                }
                facts.append(StoreSite.Fact(label: fact.label, text: text))
                i += 1
                continue
            }
            rest.append(line)
            i += 1
        }
        return StoreSite.About(
            version: version,
            description: rest.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
            facts: facts,
            changes: changes,
            highlights: highlights,
            faq: faq
        )
    }

    private static func isSection(_ line: String, named names: [String]) -> Bool {
        guard line.hasPrefix("## ") else { return false }
        let title = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
        return names.contains(title)
    }

    private static func h3Title(_ line: String) -> String? {
        guard line.hasPrefix("### ") else { return nil }
        let title = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? nil : title
    }

    private static func previewMarker(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("<!--"), trimmed.hasSuffix("-->") else { return nil }
        let inner = trimmed.dropFirst(4).dropLast(3).trimmingCharacters(in: .whitespaces)
        guard inner.hasPrefix("preview:") else { return nil }
        let name = inner.dropFirst("preview:".count).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }) else { return nil }
        return name
    }

    private static func whatsNewVersion(_ line: String) -> String? {
        let prefix = "## What's new in "
        guard line.hasPrefix(prefix) else { return nil }
        let version = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        guard !version.isEmpty, !version.contains(where: \.isWhitespace) else { return nil }
        return version
    }

    private static func parseFact(_ line: String) -> (label: String, text: String)? {
        guard line.hasPrefix("- **") else { return nil }
        let after = line.dropFirst(4)
        guard let close = after.range(of: ":**") else { return nil }
        let label = String(after[..<close.lowerBound])
        guard !label.isEmpty else { return nil }
        let text = after[close.upperBound...].trimmingCharacters(in: .whitespaces)
        return (label, text)
    }

    private static func isContinuation(_ line: String) -> Bool {
        guard line.count >= 3 else { return false }
        let prefix = line.prefix(2)
        return prefix.allSatisfy(\.isWhitespace) && line.dropFirst(2).contains(where: { !$0.isWhitespace })
    }
}

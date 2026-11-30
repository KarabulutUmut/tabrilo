import Foundation

enum OfficeLinkPolicy {
    static func permits(_ address: String) -> Bool {
        guard address.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              !address.contains("\\"), let url = URLComponents(string: address, encodingInvalidCharacters: false),
              ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.url != nil else { return false }
        return true
    }
}

// Word may split one complex field across many runs. Validate the entire instruction
// before accepting its cached display text, including every nested field independently.
struct OfficeWordFields {
    private struct Field {
        var instruction = ""
        var collecting = true
    }
    private var stack: [Field] = []
    private static let byteLimit = 16_384
    var isCollecting: Bool { stack.last?.collecting == true }
    var finished: Bool { stack.isEmpty }

    mutating func append(_ text: String) -> Bool {
        guard isCollecting, stack[stack.count - 1].instruction.utf8.count + text.utf8.count <= Self.byteLimit else { return false }
        stack[stack.count - 1].instruction += text
        return true
    }
    mutating func simple(_ instruction: String?) -> Bool {
        guard let instruction, Self.permits(instruction) else { return false }
        return !isCollecting || append(" {field} ")
    }
    mutating func boundary(_ kind: String?) -> Bool {
        switch kind {
        case "begin":
            guard stack.count < 32, !isCollecting || append(" {field} ") else { return false }
            stack.append(Field())
        case "separate":
            guard isCollecting, Self.permits(stack[stack.count - 1].instruction) else { return false }
            stack[stack.count - 1].collecting = false
        case "end":
            guard let field = stack.popLast(), !field.collecting || Self.permits(field.instruction) else { return false }
        default: return false
        }
        return true
    }

    private static let local: Set<String> = [
        "PAGE", "NUMPAGES", "SECTION", "SECTIONPAGES", "DATE", "TIME", "CREATEDATE", "SAVEDATE", "PRINTDATE",
        "TITLE", "AUTHOR", "SUBJECT", "KEYWORDS", "COMMENTS", "LASTSAVEDBY", "REVNUM", "NUMCHARS", "NUMWORDS",
        "FILENAME", "FILESIZE", "DOCPROPERTY", "REF", "PAGEREF", "NOTEREF", "STYLEREF", "SEQ", "TOC", "TC",
        "INDEX", "XE", "TOA", "TA", "IF", "QUOTE", "SYMBOL", "LISTNUM", "AUTONUM", "MERGEFIELD", "="
    ]
    private static func permits(_ instruction: String) -> Bool {
        guard instruction.utf8.count <= byteLimit else { return false }
        let pieces = instruction.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let first = pieces.first else { return false }
        let command = first.uppercased()
        if local.contains(command) { return true }
        guard command == "HYPERLINK", pieces.count == 2 else { return false }
        var target = pieces[1].trimmingCharacters(in: .whitespacesAndNewlines)
        if target.hasPrefix("\""), target.hasSuffix("\""), target.count >= 2 {
            target.removeFirst()
            target.removeLast()
        }
        // An ordinary address is unambiguous. Complex field switches and calculated
        // destinations can instead use Word's native hyperlink relationship.
        return !target.contains("\"") && OfficeLinkPolicy.permits(target)
    }
}

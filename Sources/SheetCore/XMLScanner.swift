import Foundation

/// A small, forgiving pull scanner for the XML inside .xlsx files.
///
/// It reports byte positions as well as names, which `XMLParser` can't, so a sheet can be saved by splicing new
/// cell XML into the original file and leaving everything around it exactly as it was.
struct XMLScanner {
    struct Tag {
        var name: String  // as written, with any prefix ("x:c")
        var attributes: [XMLAttribute]
        var isEnd: Bool
        var selfClosing: Bool
        var start: Int  // index of "<"
        var end: Int  // index after ">"

        var localName: Substring {
            if let colon = name.lastIndex(of: ":") { return name[name.index(after: colon)...] }
            return name[...]
        }

        var prefix: String {
            if let colon = name.lastIndex(of: ":") { return String(name[...colon]) }
            return ""
        }

        /// Value of the attribute with this local name, whatever its prefix.
        func attr(_ local: String) -> String? {
            for a in attributes {
                if a.name == local { return a.value }
                if let colon = a.name.lastIndex(of: ":"), a.name[a.name.index(after: colon)...] == local {
                    return a.value
                }
            }
            return nil
        }
    }

    enum Event {
        case tag(Tag)
        case text(Range<Int>)  // raw bytes between tags (entities not decoded)
        case cdata(Range<Int>)
    }

    let bytes: [UInt8]
    var pos: Int

    init(_ bytes: [UInt8], from: Int = 0) {
        self.bytes = bytes
        pos = from
    }

    mutating func next() -> Event? {
        guard pos < bytes.count else { return nil }
        if bytes[pos] != 60 {  // "<"
            let start = pos
            while pos < bytes.count && bytes[pos] != 60 { pos += 1 }
            return .text(start..<pos)
        }
        let start = pos
        // Comments, processing instructions, doctype and CDATA.
        if pos + 1 < bytes.count {
            let c = bytes[pos + 1]
            if c == 33 {  // "!"
                if matches("<!--", at: pos) {
                    pos = find("-->", from: pos + 4).map { $0 + 3 } ?? bytes.count
                    return next()
                }
                if matches("<![CDATA[", at: pos) {
                    let contentStart = pos + 9
                    let close = find("]]>", from: contentStart) ?? bytes.count
                    pos = min(bytes.count, close + 3)
                    return .cdata(contentStart..<close)
                }
                pos = find(">", from: pos).map { $0 + 1 } ?? bytes.count
                return next()
            }
            if c == 63 {  // "?"
                pos = find("?>", from: pos).map { $0 + 2 } ?? bytes.count
                return next()
            }
        }

        pos += 1
        var isEnd = false
        if pos < bytes.count && bytes[pos] == 47 { isEnd = true; pos += 1 }
        let nameStart = pos
        while pos < bytes.count && !isSpace(bytes[pos]) && bytes[pos] != 62 && bytes[pos] != 47 { pos += 1 }
        let name = String(decoding: bytes[nameStart..<pos], as: UTF8.self)
        var attributes: [XMLAttribute] = []
        var selfClosing = false

        while pos < bytes.count {
            let c = bytes[pos]
            if isSpace(c) { pos += 1; continue }
            if c == 62 { pos += 1; break }
            if c == 47 { selfClosing = true; pos += 1; continue }
            let attrStart = pos
            while pos < bytes.count && bytes[pos] != 61 && !isSpace(bytes[pos]) && bytes[pos] != 62 && bytes[pos] != 47 { pos += 1 }
            let attrName = String(decoding: bytes[attrStart..<pos], as: UTF8.self)
            while pos < bytes.count && isSpace(bytes[pos]) { pos += 1 }
            guard pos < bytes.count, bytes[pos] == 61 else { continue }
            pos += 1
            while pos < bytes.count && isSpace(bytes[pos]) { pos += 1 }
            guard pos < bytes.count else { break }
            let quote = bytes[pos]
            guard quote == 34 || quote == 39 else { continue }
            pos += 1
            let valueStart = pos
            while pos < bytes.count && bytes[pos] != quote { pos += 1 }
            let value = XMLScanner.decode(bytes[valueStart..<min(pos, bytes.count)])
            pos += 1
            attributes.append(XMLAttribute(name: attrName, value: value))
        }
        return .tag(Tag(name: name, attributes: attributes, isEnd: isEnd, selfClosing: selfClosing, start: start, end: pos))
    }

    /// The next start or end tag, skipping text.
    mutating func nextTag() -> Tag? {
        while let event = next() {
            if case .tag(let t) = event { return t }
        }
        return nil
    }

    /// Decoded text up to the end tag closing the element that just opened (nested markup is dropped).
    mutating func textUntilEnd(of name: String) -> String {
        var out = ""
        var depth = 0
        while let event = next() {
            switch event {
            case .text(let r): out += XMLScanner.decode(bytes[r])
            case .cdata(let r): out += String(decoding: bytes[r], as: UTF8.self)
            case .tag(let t):
                if t.isEnd {
                    if depth == 0 && t.name == name { return out }
                    depth -= 1
                } else if !t.selfClosing {
                    depth += 1
                }
            }
        }
        return out
    }

    /// Skips to just after the end tag that closes `name` (for an element that just opened).
    mutating func skipElement(_ name: String) -> Int {
        var depth = 0
        while let event = next() {
            if case .tag(let t) = event {
                if t.isEnd {
                    if depth == 0 && t.name == name { return t.start }
                    depth -= 1
                } else if !t.selfClosing {
                    depth += 1
                }
            }
        }
        return bytes.count
    }

    private func isSpace(_ c: UInt8) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 }

    func matches(_ s: String, at i: Int) -> Bool {
        let u = Array(s.utf8)
        guard i + u.count <= bytes.count else { return false }
        for k in 0..<u.count where bytes[i + k] != u[k] { return false }
        return true
    }

    func find(_ s: String, from: Int) -> Int? {
        let u = Array(s.utf8)
        guard !u.isEmpty, bytes.count >= u.count else { return nil }
        var i = from
        let last = bytes.count - u.count
        while i <= last {
            if bytes[i] == u[0] {
                var ok = true
                for k in 1..<u.count where bytes[i + k] != u[k] { ok = false; break }
                if ok { return i }
            }
            i += 1
        }
        return nil
    }

    static func decode(_ raw: ArraySlice<UInt8>) -> String {
        guard raw.contains(38) else { return String(decoding: raw, as: UTF8.self) }  // "&"
        var out = [UInt8]()
        out.reserveCapacity(raw.count)
        var i = raw.startIndex
        while i < raw.endIndex {
            let c = raw[i]
            if c == 38, let semi = raw[i..<raw.endIndex].firstIndex(of: 59), semi - i <= 10 {
                let entity = String(decoding: raw[(i + 1)..<semi], as: UTF8.self)
                var replacement: String?
                switch entity {
                case "amp": replacement = "&"
                case "lt": replacement = "<"
                case "gt": replacement = ">"
                case "quot": replacement = "\""
                case "apos": replacement = "'"
                default:
                    if entity.hasPrefix("#x") || entity.hasPrefix("#X"), let v = UInt32(entity.dropFirst(2), radix: 16),
                       let s = UnicodeScalar(v) {
                        replacement = String(Character(s))
                    } else if entity.hasPrefix("#"), let v = UInt32(entity.dropFirst()), let s = UnicodeScalar(v) {
                        replacement = String(Character(s))
                    }
                }
                if let r = replacement {
                    out.append(contentsOf: Array(r.utf8))
                    i = semi + 1
                    continue
                }
            }
            out.append(c)
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func escape(_ s: String, attribute: Bool = false) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        for scalar in s.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"" where attribute: out += "&quot;"
            case "\n" where attribute: out += "&#10;"
            case "\t" where attribute: out += "&#9;"
            case "\r": out += "&#13;"
            default:
                // Control characters other than tab and newline aren't allowed in XML 1.0.
                if scalar.value < 32 && scalar != "\n" && scalar != "\t" { continue }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

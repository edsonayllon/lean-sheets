import Foundation

/// How a cell's text is set in an .xlsx: weight, slant, lines, typeface, size and colour. A CSV has no place for
/// any of this, so only workbooks carry it.
public struct CellFont: Hashable {
    public var bold = false
    public var italic = false
    public var underline = false
    public var strike = false
    /// Typeface family, e.g. "Calibri". nil means the workbook's default.
    public var name: String?
    /// Size in points. nil means the workbook's default.
    public var size: Double?
    /// "FFRRGGBB" when the file gives a plain colour (theme colours aren't resolved).
    public var color: String?
    /// The parts of the original <font> Lean Sheets doesn't model (family, charset, theme colour), kept verbatim.
    var extra: String = ""

    public init(bold: Bool = false, italic: Bool = false, underline: Bool = false, strike: Bool = false,
                name: String? = nil, size: Double? = nil, color: String? = nil) {
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strike = strike
        self.name = name
        self.size = size
        self.color = color
    }

    /// The same look, ignoring what only matters for writing the file back.
    public func looksLike(_ other: CellFont) -> Bool {
        bold == other.bold && italic == other.italic && underline == other.underline && strike == other.strike
            && name == other.name && size == other.size && color?.uppercased() == other.color?.uppercased()
    }

    /// Reads one <font>…</font> (or <font/>) element from styles.xml.
    static func parse(_ xml: String) -> CellFont {
        var f = CellFont()
        var scanner = XMLScanner(Array(xml.utf8))
        var extra = ""
        func on(_ tag: XMLScanner.Tag) -> Bool {
            guard let v = tag.attr("val") else { return true }
            return v != "0" && v != "false" && v != "none"
        }
        while let tag = scanner.nextTag() {
            guard !tag.isEnd, tag.localName != "font" else { continue }
            switch tag.localName {
            case "b": f.bold = on(tag)
            case "i": f.italic = on(tag)
            case "u": f.underline = on(tag)
            case "strike": f.strike = on(tag)
            case "sz": f.size = tag.attr("val").flatMap(Double.init)
            case "name": f.name = tag.attr("val")
            case "color":
                if let rgb = tag.attr("rgb"), tag.attr("tint") == nil { f.color = rgb } else { extra += raw(tag, xml) }
            default:
                extra += raw(tag, xml)
            }
        }
        f.extra = extra
        return f
    }

    private static func raw(_ tag: XMLScanner.Tag, _ xml: String) -> String {
        let bytes = Array(xml.utf8)
        guard tag.start < tag.end, tag.end <= bytes.count else { return "" }
        return tag.selfClosing ? String(decoding: bytes[tag.start..<tag.end], as: UTF8.self) : ""
    }

    /// The <font> element for styles.xml, keeping `base`'s untouched parts. `p` is the element prefix.
    func xml(base: CellFont, prefix p: String = "") -> String {
        var out = "<\(p)font>"
        if bold { out += "<\(p)b/>" }
        if italic { out += "<\(p)i/>" }
        if strike { out += "<\(p)strike/>" }
        if underline { out += "<\(p)u/>" }
        if let size { out += "<\(p)sz val=\"\(XLSXReader.plain(size))\"/>" }
        var extra = base.extra
        if let color, !color.isEmpty {
            out += "<\(p)color rgb=\"\(XMLScanner.escape(color, attribute: true))\"/>"
            extra = extra.replacingOccurrences(of: #"<([\w]+:)?color\b[^>]*/>"#, with: "", options: .regularExpression)
        }
        if name != base.name {
            // A theme font (scheme="minor") would override the new name, so it goes.
            extra = extra.replacingOccurrences(of: #"<([\w]+:)?(scheme|family|charset)\b[^>]*/>"#, with: "", options: .regularExpression)
        }
        // Colour and size come before name in Excel's order; family, charset and scheme follow it.
        let colorPart = extra.matches(#"<([\w]+:)?color\b[^>]*/>"#)
        let rest = extra.replacingOccurrences(of: #"<([\w]+:)?color\b[^>]*/>"#, with: "", options: .regularExpression)
        out += colorPart
        if let name { out += "<\(p)name val=\"\(XMLScanner.escape(name, attribute: true))\"/>" }
        out += rest
        return out + "</\(p)font>"
    }
}

private extension String {
    func matches(_ pattern: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return "" }
        let ns = self as NSString
        return re.matches(in: self, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }.joined()
    }
}

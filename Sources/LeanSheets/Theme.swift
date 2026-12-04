import AppKit

/// The app's whole visual vocabulary in one place: a 4 pt spacing scale, one accent (the system's), one typeface
/// family, and three motion speeds. See DESIGN.md.
enum Theme {
    // Spacing (multiples of 4)
    static let rowHeight: CGFloat = 24
    static let headerHeight: CGFloat = 24
    static let bottomBarHeight: CGFloat = 32
    static let cellPadding: CGFloat = 8
    static let defaultColumnWidth: CGFloat = 104
    static let minColumnWidth: CGFloat = 24

    // Type
    static func cellFont(_ zoom: CGFloat, bold: Bool = false) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: 13 * zoom, weight: bold ? .semibold : .regular)
    }
    static func headerFont(_ zoom: CGFloat) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: 11 * zoom, weight: .medium)
    }
    // The bars' text is one size (12 pt), and weight sets its rank: regular for figures, medium for sheet tabs,
    // semibold for the cell reference.
    static let barFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    static let tabFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let refFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)

    // Color roles. All dynamic, so light and dark mode both work.
    static var accent: NSColor { .controlAccentColor }
    static var canvas: NSColor { .textBackgroundColor }
    static var chrome: NSColor { .windowBackgroundColor }
    // Two rules, clearly apart: a faint one between cells, and one about twice as strong where the headers and
    // the pinned title row end. `withAlphaComponent` sets the alpha, it doesn't scale it, so both start from the label
    // colour, which is black in light mode and white in dark.
    static var gridLine: NSColor { NSColor.labelColor.withAlphaComponent(0.10) }
    static var headerLine: NSColor { NSColor.labelColor.withAlphaComponent(0.22) }
    static var text: NSColor { .labelColor }
    static var secondaryText: NSColor { .secondaryLabelColor }
    static var tertiaryText: NSColor { .tertiaryLabelColor }
    static var errorText: NSColor { .systemRed }
    static var hover: NSColor { NSColor.labelColor.withAlphaComponent(0.035) }
    // A button answers the pointer more strongly than a row does: a plate under the pointer, and a deeper one
    // while it's pressed or its menu is open.
    static var controlHover: NSColor { NSColor.labelColor.withAlphaComponent(0.10) }
    static var controlPressed: NSColor { NSColor.labelColor.withAlphaComponent(0.18) }
    // The accent at three strengths: a soft wash for what's selected, a strong one for a whole row or column,
    // the chosen sheet tab and a cell that just changed, and a line around the selected range.
    static var selectionFill: NSColor { accent.withAlphaComponent(0.12) }
    static var headerSelected: NSColor { selectionFill }
    static var selectionStrong: NSColor { accent.withAlphaComponent(0.28) }
    static var selectionBorder: NSColor { accent.withAlphaComponent(0.55) }
    static var findHighlight: NSColor { NSColor.findHighlightColor.withAlphaComponent(0.45) }

    // Motion: quick for following the hand, medium for things appearing, slow for afterglow.
    static let fast: CFTimeInterval = 0.12
    static let medium: CFTimeInterval = 0.24
    static let slow: CFTimeInterval = 0.7
    static let ease = CAMediaTimingFunction(name: .easeOut)
}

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
    static let barFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)

    // Color roles. All dynamic, so light and dark mode both work.
    static var accent: NSColor { .controlAccentColor }
    static var canvas: NSColor { .textBackgroundColor }
    static var chrome: NSColor { .windowBackgroundColor }
    static var gridLine: NSColor { NSColor.separatorColor.withAlphaComponent(0.45) }
    static var headerLine: NSColor { .separatorColor }
    static var text: NSColor { .labelColor }
    static var secondaryText: NSColor { .secondaryLabelColor }
    static var tertiaryText: NSColor { .tertiaryLabelColor }
    static var errorText: NSColor { .systemRed }
    static var hover: NSColor { NSColor.labelColor.withAlphaComponent(0.035) }
    static var selectionFill: NSColor { accent.withAlphaComponent(0.12) }
    static var headerSelected: NSColor { accent.withAlphaComponent(0.16) }
    static var findHighlight: NSColor { NSColor.findHighlightColor.withAlphaComponent(0.45) }

    // Motion: quick for following the hand, medium for things appearing, slow for afterglow.
    static let fast: CFTimeInterval = 0.12
    static let medium: CFTimeInterval = 0.24
    static let slow: CFTimeInterval = 0.7
    static let ease = CAMediaTimingFunction(name: .easeOut)
}

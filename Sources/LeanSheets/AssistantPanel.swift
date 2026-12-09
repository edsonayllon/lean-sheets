import AppKit

/// The assistant's panel, down the right edge of the window: what was asked, what the assistant did to the
/// sheet, and what it said, with a field to ask from at the bottom. It's a view only; `AssistantController`
/// decides what goes in it.
final class AssistantPanel: NSView, NSTextFieldDelegate {
    var onSend: ((String) -> Void)?
    var onStop: (() -> Void)?
    /// The line under the field (how many questions are left) was clicked.
    var onLeft: (() -> Void)?

    private let scroll = NSScrollView()
    private let list = FlippedStack()
    private let field = NSTextField()
    private let send = NSButton()
    private let left = NSButton()
    private lazy var capsule: NSView = SheetContentView.makeGlass(around: inputRow, cornerRadius: 16)
    private let inputRow = NSView()
    /// The chips of the answer being worked on, and the spinner after them.
    private var chips: FlowView?
    private var working: NSView?
    private var hint: NSView?
    private(set) var isBusy = false

    static let inset: CGFloat = 16

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 12
        list.edgeInsets = NSEdgeInsets(top: 12, left: AssistantPanel.inset, bottom: 12, right: AssistantPanel.inset)
        list.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        NSLayoutConstraint.activate([
            list.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        ])

        field.placeholderString = "Ask about this sheet"
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.usesSingleLineMode = true
        field.delegate = self
        field.setAccessibilityLabel("Question for the assistant")
        send.isBordered = false
        send.target = self
        send.action = #selector(sendOrStop)
        send.contentTintColor = Theme.accent
        for v in [field, send] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            inputRow.addSubview(v)
        }
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: inputRow.leadingAnchor, constant: 14),
            field.centerYAnchor.constraint(equalTo: inputRow.centerYAnchor),
            field.trailingAnchor.constraint(equalTo: send.leadingAnchor, constant: -8),
            send.trailingAnchor.constraint(equalTo: inputRow.trailingAnchor, constant: -6),
            send.centerYAnchor.constraint(equalTo: inputRow.centerYAnchor),
            send.widthAnchor.constraint(equalToConstant: 22),
        ])

        left.isBordered = false
        left.alignment = .left
        left.target = self
        left.action = #selector(leftClicked)
        left.isHidden = true

        for v in [scroll, capsule, left] as [NSView] { addSubview(v) }
        setBusy(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        // The panel begins under the toolbar, which keeps one ground across the window.
        let top = safeAreaInsets.top
        Theme.chrome.setFill()
        NSRect(x: 0, y: top, width: bounds.width, height: bounds.height - top).fill()
        // The same rule that ends the headers divides the panel from the sheet.
        Theme.headerLine.setFill()
        NSRect(x: 0, y: top, width: 1, height: bounds.height - top).fill()
    }

    override func layout() {
        super.layout()
        let inset = AssistantPanel.inset
        let w = bounds.width, h = bounds.height
        // The window's content runs under the toolbar; the conversation starts below it.
        let top = safeAreaInsets.top
        let leftHeight: CGFloat = left.isHidden ? 0 : 16
        let bottom = h - 12 - leftHeight
        left.frame = NSRect(x: inset + 6, y: h - 12 - 14, width: w - inset * 2 - 12, height: 16)
        capsule.frame = NSRect(x: inset - 4, y: bottom - (leftHeight > 0 ? 6 : 0) - 32, width: w - inset * 2 + 8, height: 32)
        if !(capsule is NSVisualEffectView) { inputRow.frame = capsule.bounds }
        scroll.frame = NSRect(x: 1, y: top, width: w - 1, height: max(0, capsule.frame.minY - 8 - top))
    }

    // MARK: What it shows

    /// What the person asked, as on the website: their words on the accent colour.
    func addQuestion(_ text: String) {
        // The opening hint has done its work once there's a question.
        hint?.removeFromSuperview()
        hint = nil
        let label = AssistantPanel.label(text, size: 13)
        label.textColor = .alternateSelectedControlTextColor
        let bubble = Bubble(around: label)
        add(bubble)
        chips = nil
    }

    /// One thing the assistant did to the sheet, in the tool's own words (`write_cells D2 = 8`).
    func addChip(_ text: String) {
        if chips == nil {
            let flow = FlowView()
            add(flow, before: working)
            chips = flow
        }
        chips?.add(Chip(text))
        list.layoutSubtreeIfNeeded()
        scrollToEnd()
    }

    /// What the assistant said.
    func addAnswer(_ text: String) {
        let label = AssistantPanel.label(text, size: 13)
        // A model marks a cell or a figure with **bold** or `code` even when asked for plain text; show it as meant.
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let marked = try? NSMutableAttributedString(AttributedString(markdown: text, options: options)) {
            let whole = NSRange(location: 0, length: marked.length)
            marked.enumerateAttribute(.inlinePresentationIntent, in: whole) { value, range, _ in
                let intent = (value as? NSNumber).map { InlinePresentationIntent(rawValue: $0.uintValue) } ?? []
                let font: NSFont = intent.contains(.code) ? .monospacedSystemFont(ofSize: 12, weight: .regular)
                    : intent.contains(.stronglyEmphasized) ? .systemFont(ofSize: 13, weight: .semibold) : .systemFont(ofSize: 13)
                marked.addAttribute(.font, value: font, range: range)
            }
            marked.addAttribute(.foregroundColor, value: Theme.text, range: whole)
            label.attributedStringValue = marked
        }
        add(label)
        chips = nil
    }

    /// Something the app says itself (out of questions, no connection), with what can be done about it.
    func addNotice(_ text: String, actions: [(title: String, run: () -> Void)] = []) {
        let label = AssistantPanel.label(text, size: 12)
        label.textColor = Theme.secondaryText
        guard !actions.isEmpty else { return add(label) }
        let buttons = actions.map { action -> NSButton in
            let button = ActionButton(title: action.title, run: action.run)
            button.bezelStyle = .rounded
            button.controlSize = .regular
            return button
        }
        let row = NSStackView(views: buttons)
        row.spacing = 8
        let box = NSStackView(views: [label, row])
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 8
        add(box)
        label.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true
        chips = nil
    }

    /// The line under the field. Nil hides it; `canBuy` makes it a link to the packs.
    func setLeft(_ text: String?, canBuy: Bool) {
        left.isHidden = text == nil
        left.isEnabled = canBuy
        left.attributedTitle = NSAttributedString(string: text ?? "", attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: Theme.secondaryText,
        ])
        left.toolTip = canBuy ? "Get more questions" : nil
        needsLayout = true
    }

    /// While a question is being answered the send button stops it, and a spinner ends the conversation.
    func setBusy(_ busy: Bool) {
        isBusy = busy
        let name = busy ? "stop.circle.fill" : "arrow.up.circle.fill"
        send.image = NSImage(systemSymbolName: name, accessibilityDescription: busy ? "Stop" : "Ask")?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
        send.toolTip = busy ? "Stop" : "Ask"
        working?.removeFromSuperview()
        working = nil
        if busy {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            add(spinner)
            working = spinner
        }
        refreshSend()
    }

    /// A line shown before anything is asked, and gone with the first question.
    func addHint(_ text: String) {
        let label = AssistantPanel.label(text, size: 12)
        label.textColor = Theme.secondaryText
        add(label)
        hint = label
    }

    /// Turns the field off, with why in its place (this copy of the app can't use the assistant).
    func disable(_ why: String) {
        field.isEnabled = false
        field.placeholderString = why
        refreshSend()
    }

    func focus() { window?.makeFirstResponder(field) }

    /// Puts words back in the field (a question that wasn't sent after all).
    func setDraft(_ text: String) {
        field.stringValue = text
        refreshSend()
    }

    var hasConversation: Bool { !list.arrangedSubviews.isEmpty }

    // MARK: Parts

    private func add(_ view: NSView, before other: NSView? = nil) {
        if let other, let index = list.arrangedSubviews.firstIndex(of: other) {
            list.insertArrangedSubview(view, at: index)
        } else if let working, view !== working, let index = list.arrangedSubviews.firstIndex(of: working) {
            // The spinner stays last while the answer is still coming.
            list.insertArrangedSubview(view, at: index)
        } else {
            list.addArrangedSubview(view)
        }
        if !(view is NSProgressIndicator) {
            view.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -AssistantPanel.inset * 2).isActive = true
        }
        list.layoutSubtreeIfNeeded()
        scrollToEnd()
    }

    private func scrollToEnd() {
        layoutSubtreeIfNeeded()
        let end = max(0, list.frame.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: end))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Text that wraps to the panel's width and can be selected and copied.
    static func label(_ text: String, size: CGFloat) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = NSFont.systemFont(ofSize: size)
        label.textColor = Theme.text
        label.isSelectable = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func refreshSend() {
        send.isEnabled = field.isEnabled && (isBusy || !field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func controlTextDidChange(_ obj: Notification) { refreshSend() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            if !isBusy { sendOrStop() }
            return true
        }
        return false
    }

    @objc private func sendOrStop() {
        if isBusy { onStop?(); return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        field.stringValue = ""
        refreshSend()
        onSend?(text)
    }

    @objc private func leftClicked() { onLeft?() }
}

/// A stack whose first item is at the top, so a conversation reads downwards in a scroll view.
private final class FlippedStack: NSStackView {
    override var isFlipped: Bool { true }
}

/// The person's question: a rounded plate of the accent colour, as wide as the panel.
private final class Bubble: NSView {
    init(around label: NSTextField) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() { layer?.backgroundColor = Theme.accent.cgColor }
    override var wantsUpdateLayer: Bool { true }
}

/// One tool call, in a small outlined capsule of fixed-width type.
private final class Chip: NSView {
    private let label: NSTextField

    init(_ text: String) {
        label = NSTextField(labelWithString: text)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        label.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        label.textColor = Theme.secondaryText
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        setAccessibilityLabel(text)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.borderColor = Theme.headerLine.cgColor }

    func size(fitting width: CGFloat) -> NSSize {
        let text = label.intrinsicContentSize
        // A label draws its text a little inside its own edges, so it's given that much more than the text.
        return NSSize(width: min(width, text.width + 22), height: 24)
    }

    override func layout() {
        super.layout()
        label.frame = bounds.insetBy(dx: 8, dy: (bounds.height - label.intrinsicContentSize.height) / 2)
    }
}

/// Chips in rows, wrapping to the next row when one is full.
private final class FlowView: NSView {
    private var items: [Chip] = []
    private var height: CGFloat = 24
    override var isFlipped: Bool { true }

    func add(_ chip: Chip) {
        items.append(chip)
        addSubview(chip)
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }

    override func layout() {
        super.layout()
        var x: CGFloat = 0, y: CGFloat = 0
        for chip in items {
            let size = chip.size(fitting: bounds.width)
            if x > 0, x + size.width > bounds.width { x = 0; y += size.height + 4 }
            chip.frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
            x += size.width + 4
        }
        if height != y + 24 {
            height = y + 24
            invalidateIntrinsicContentSize()
        }
    }
}

/// A push button that runs a closure.
private final class ActionButton: NSButton {
    private var run: (() -> Void)?

    convenience init(title: String, run: @escaping () -> Void) {
        self.init(title: title, target: nil, action: nil)
        self.run = run
        target = self
        action = #selector(pressed)
    }

    @objc private func pressed() { run?() }
}

import AppKit

/// A soft plate behind a borderless control that sits in a glass capsule. It appears under the pointer and
/// deepens while the control's menu is open, so the control answers before it's clicked.
final class HoverPlate: NSView {
    private let control: NSControl
    private var hovering = false { didSet { if hovering != oldValue { refresh(animated: true) } } }
    private var pressed = false { didSet { if pressed != oldValue { refresh(animated: true) } } }

    /// The plate is 24 pt tall, so it sits 4 pt inside a 32 pt capsule and its ends are concentric with it.
    init(around control: NSControl, padding: CGFloat = 8, height: CGFloat = 24) {
        self.control = control
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = height / 2
        toolTip = control.toolTip
        translatesAutoresizingMaskIntoConstraints = false
        control.translatesAutoresizingMaskIntoConstraints = false
        addSubview(control)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            control.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding),
            control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),
            control.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        if let popUp = control as? NSPopUpButton {
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(menuWillOpen), name: NSPopUpButton.willPopUpNotification, object: popUp)
            center.addObserver(self, selector: #selector(menuDidClose), name: NSMenu.didEndTrackingNotification, object: popUp.menu)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    /// A click anywhere on the plate counts, not only on the icon.
    override func mouseDown(with event: NSEvent) { control.performClick(nil) }

    @objc private func menuWillOpen() { pressed = true }

    @objc private func menuDidClose() {
        pressed = false
        // No exit event arrives if the pointer left while the menu was open.
        if let window { hovering = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh(animated: false)
    }

    private func refresh(animated: Bool) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated ? Theme.fast : 0
            context.allowsImplicitAnimation = true
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let fill: NSColor = pressed ? Theme.controlPressed : (hovering ? Theme.controlHover : .clear)
                layer?.backgroundColor = fill.cgColor
            }
        }
    }
}

/// The Find field: a magnifier, plain text and a clear button, laid out to sit in a glass capsule. The capsule is
/// the field's edge, so the text field itself has no bezel.
final class FindField: NSView {
    let field = NSTextField()
    private let clear = NSButton()
    /// Called after the clear button empties the field.
    var onClear: (() -> Void)?

    var text: String {
        get { field.stringValue }
        set {
            field.stringValue = newValue
            clear.isHidden = newValue.isEmpty
        }
    }

    init(placeholder: String) {
        super.init(frame: .zero)
        func symbol(_ name: String, _ label: String, size: CGFloat) -> NSImage {
            NSImage(systemSymbolName: name, accessibilityDescription: label)?
                .withSymbolConfiguration(.init(pointSize: size, weight: .regular)) ?? NSImage()
        }
        let icon = NSImageView(image: symbol("magnifyingglass", "Find", size: 13))
        icon.contentTintColor = Theme.secondaryText
        field.placeholderString = placeholder
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.usesSingleLineMode = true
        clear.image = symbol("xmark.circle.fill", "Clear", size: 12)
        clear.isBordered = false
        clear.contentTintColor = Theme.secondaryText
        clear.target = self
        clear.action = #selector(clearText)
        clear.toolTip = "Clear"
        clear.isHidden = true
        for v in [icon, clear] as [NSView] { v.setContentHuggingPriority(.required, for: .horizontal) }
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [icon, field, clear])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(textChanged), name: NSControl.textDidChangeNotification, object: field)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func textChanged() { clear.isHidden = field.stringValue.isEmpty }

    @objc private func clearText() {
        text = ""
        onClear?()
    }

    /// A click on the magnifier or the capsule's ends starts typing, as a click on the text does.
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }
}

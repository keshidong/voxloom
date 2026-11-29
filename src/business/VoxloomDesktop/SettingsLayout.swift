import AppKit

@MainActor enum SettingsLayout {
    private static let inset: CGFloat = 24
    private static let headerBackground = NSColor(srgbRed: 0.09, green: 0.20, blue: 0.17, alpha: 1)
    private static let keyBackground = NSColor(srgbRed: 0.17, green: 0.29, blue: 0.25, alpha: 1)
    private static let waveformTint = NSColor(srgbRed: 0.60, green: 0.83, blue: 0.72, alpha: 1)
    private static let headerText = NSColor(srgbRed: 0.94, green: 0.97, blue: 0.95, alpha: 1)
    private static let headerDetail = NSColor(srgbRed: 0.76, green: 0.84, blue: 0.80, alpha: 1)

    static func install(shortcut: NSView, sections: [NSView], footer: NSView, in content: NSView) {
        let body = scrollingSections(sections)
        let rule = divider()
        for view in [shortcut, body, rule, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            shortcut.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            shortcut.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            shortcut.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),
            body.topAnchor.constraint(equalTo: shortcut.bottomAnchor, constant: 5),
            body.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: rule.topAnchor),
            rule.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            rule.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),
            footer.topAnchor.constraint(equalTo: rule.bottomAnchor, constant: 12),
            footer.leadingAnchor.constraint(equalTo: rule.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: rule.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12)
        ])
    }

    static func shortcut(key: NSTextField, change: NSButton, reset: NSButton) -> NSView {
        let waveform = NSImageView()
        let image = VoxloomIdentity.brandWaveform()
            ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
        image?.isTemplate = true
        waveform.image = image
        waveform.contentTintColor = waveformTint
        waveform.setAccessibilityElement(false)
        waveform.imageScaling = .scaleProportionallyDown
        NSLayoutConstraint.activate([
            waveform.widthAnchor.constraint(equalToConstant: 26),
            waveform.heightAnchor.constraint(equalToConstant: 26)
        ])

        let title = label("听写快捷键", size: 16, weight: .semibold, color: headerText)
        let detail = label("按住说话，松开结束录音", size: 12, color: headerDetail)
        let description = column([title, detail], spacing: 4)
        key.font = .systemFont(ofSize: 14, weight: .semibold)
        key.textColor = headerText
        key.alignment = .center
        key.lineBreakMode = .byTruncatingTail
        key.setAccessibilityLabel("当前听写快捷键")
        key.widthAnchor.constraint(lessThanOrEqualToConstant: 125).isActive = true
        let keycap = NSStackView(views: [key])
        keycap.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        tint(keycap, with: keyBackground, radius: 7)

        let bar = NSStackView(views: [waveform, description, NSView(), keycap, change, reset])
        bar.appearance = NSAppearance(named: .darkAqua)
        bar.alignment = .centerY
        bar.spacing = 8
        bar.setCustomSpacing(12, after: waveform)
        bar.edgeInsets = NSEdgeInsets(top: 13, left: 16, bottom: 13, right: 16)
        tint(bar, with: headerBackground, radius: 13)
        return bar
    }

    static func section(_ title: String, content: [NSView], fillWidth: [NSView] = []) -> NSStackView {
        let heading = label(title, size: 17, weight: .semibold)
        let section = column([heading] + content, spacing: 10)
        section.setCustomSpacing(12, after: heading)
        for view in fillWidth { view.widthAnchor.constraint(equalTo: section.widthAnchor).isActive = true }
        return section
    }

    static func permissions(status: NSTextField, action: NSButton) -> NSView {
        let title = label("辅助功能", size: 13, weight: .semibold)
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 2
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let summary = column([title, status], spacing: 3)
        status.widthAnchor.constraint(equalTo: summary.widthAnchor).isActive = true
        let row = NSStackView(views: [summary, NSView(), action])
        row.alignment = .centerY
        row.spacing = 12
        return row
    }

    private static func scrollingSections(_ sections: [NSView]) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let document = SettingsDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document

        var rows: [NSView] = []
        for section in sections {
            if !rows.isEmpty { rows.append(divider()) }
            rows.append(section)
        }
        let stack = column(rows, spacing: 17)
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.widthAnchor.constraint(equalTo: clip.widthAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -inset),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -18)
        ] + rows.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
        return scroll
    }

    private static func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    private static func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                              color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        return field
    }

    private static func divider() -> NSBox {
        let rule = NSBox()
        rule.boxType = .separator
        return rule
    }

    private static func tint(_ view: NSView, with color: NSColor, radius: CGFloat) {
        view.wantsLayer = true
        view.layer?.backgroundColor = color.cgColor
        view.layer?.cornerRadius = radius
    }
}

private final class SettingsDocumentView: NSView {
    override var isFlipped: Bool { true }
}

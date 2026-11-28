import AppKit
import SpeechInput

@MainActor final class AccessibilityGuide: NSWindowController, NSWindowDelegate {
    private static let panelSize = NSSize(width: 456, height: 392)

    var onOpenSettings: (() -> Void)?
    var onRequestMicrophone: (() -> Void)?
    var onRevealApplication: (() -> Void)?
    var onClose: (() -> Void)?

    private let accessibilityAction = NSButton(title: "打开系统设置", target: nil, action: nil)
    private let microphoneAction = NSButton(title: "授权麦克风", target: nil, action: nil)
    private let reveal = NSButton(title: "在 Finder 中显示", target: nil, action: nil)
    private let recovery = NSButton(title: "拖入没反应？", target: nil, action: nil)
    private let helpButtons = NSStackView()
    private let dragHint = NSTextField(wrappingLabelWithString: "打开系统设置后，可把「辅助功能」卡片拖进列表，再打开开关。")
    private let recoveryMessage = NSTextField(wrappingLabelWithString: "")

    init(application: URL) {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.panelSize),
                            styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "辅助功能授权"
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.titlebarAppearsTransparent = true
        panel.backgroundColor = NSColor(srgbRed: 0.076, green: 0.105, blue: 0.106, alpha: 1)
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        super.init(window: panel)
        panel.delegate = self
        buildContent(for: application, in: panel.contentView!)

        if let frame = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.minX + 22, y: frame.midY - panel.frame.height / 2))
        } else {
            panel.center()
        }
    }

    required init?(coder: NSCoder) { nil }

    private func buildContent(for application: URL, in content: NSView) {
        let bundle = Bundle(url: application) ?? .main
        let displayName = VoxloomIdentity.displayName(in: bundle)
        let productName = displayName.hasSuffix(" Debug") ? String(displayName.dropLast(" Debug".count)) : displayName
        let header = makeHeader(for: bundle, productName: productName)
        accessibilityAction.target = self
        accessibilityAction.action = #selector(openSettings)
        microphoneAction.target = self
        microphoneAction.action = #selector(requestMicrophone)
        reveal.target = self
        reveal.action = #selector(revealApplication)
        recovery.target = self
        recovery.action = #selector(toggleRecovery)
        recovery.contentTintColor = .systemMint
        recoveryMessage.stringValue = "在辅助功能列表选中「\(productName)」，点「−」，再拖入当前卡片并打开开关。"
        recoveryMessage.preferredMaxLayoutWidth = Self.panelSize.width - 48
        recoveryMessage.font = .systemFont(ofSize: 12)
        let accessibility = AccessibilityAppDragView(application: application, action: accessibilityAction)
        let microphone = permissionRow(icon: "mic", title: "麦克风", detail: "录音和语音转写",
                                       action: microphoneAction)
        dragHint.textColor = .secondaryLabelColor
        dragHint.font = .systemFont(ofSize: 12)
        helpButtons.addArrangedSubview(reveal)
        helpButtons.addArrangedSubview(recovery)
        helpButtons.spacing = 10
        let stack = NSStackView(views: [header, accessibility, microphone, dragHint, helpButtons, recoveryMessage])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.setCustomSpacing(20, after: header)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -20),
            accessibility.widthAnchor.constraint(equalTo: stack.widthAnchor),
            microphone.widthAnchor.constraint(equalTo: stack.widthAnchor),
            dragHint.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        recoveryMessage.isHidden = true
    }

    private func makeHeader(for bundle: Bundle, productName: String) -> NSStackView {
        let brand = VoxloomIdentity.brandWaveform(in: bundle)
            ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
        brand?.isTemplate = true
        let icon = NSImageView()
        icon.image = brand
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.contentTintColor = .systemMint
        icon.translatesAutoresizingMaskIntoConstraints = false
        let mark = NSView()
        mark.wantsLayer = true
        mark.layer?.cornerRadius = 17
        mark.layer?.backgroundColor = NSColor(srgbRed: 0.10, green: 0.24, blue: 0.23, alpha: 1).cgColor
        mark.layer?.borderColor = NSColor.systemMint.withAlphaComponent(0.21).cgColor
        mark.layer?.borderWidth = 1
        mark.addSubview(icon)
        NSLayoutConstraint.activate([
            mark.widthAnchor.constraint(equalToConstant: 60),
            mark.heightAnchor.constraint(equalTo: mark.widthAnchor),
            icon.widthAnchor.constraint(equalToConstant: 38),
            icon.heightAnchor.constraint(equalToConstant: 38),
            icon.centerXAnchor.constraint(equalTo: mark.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: mark.centerYAnchor)
        ])
        let heading = NSTextField(labelWithString: "开启 \(productName) 听写")
        heading.font = .systemFont(ofSize: 23, weight: .bold)
        let subtitle = NSTextField(labelWithString: "授权后即可听写，并把文字插入当前输入框。")
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor
        let header = NSStackView(views: [mark, heading, subtitle])
        header.orientation = .vertical
        header.alignment = .centerX
        header.spacing = 7
        header.setCustomSpacing(12, after: mark)
        return header
    }

    func present() { window?.orderFrontRegardless() }
    func hide() { window?.orderOut(nil) }

    func update(accessibilityGranted: Bool, microphone: MicrophoneCapture.Authorization, requestingMicrophone: Bool) {
        accessibilityAction.title = accessibilityGranted ? "已开启 ✓" : "打开系统设置"
        accessibilityAction.setAccessibilityLabel(accessibilityGranted ? "已开启辅助功能" : "打开系统设置")
        accessibilityAction.isEnabled = !accessibilityGranted
        accessibilityAction.isBordered = !accessibilityGranted
        dragHint.isHidden = accessibilityGranted
        helpButtons.isHidden = accessibilityGranted
        if accessibilityGranted, !recoveryMessage.isHidden { setRecoveryExpanded(false) }
        microphoneAction.title = switch (microphone, requestingMicrophone) {
        case (.authorized, _): "已开启 ✓"
        case (.restricted, _): "系统限制"
        case (_, true): "等待确认"
        case (.denied, false): "打开设置"
        case (.notDetermined, false): "授权"
        }
        microphoneAction.setAccessibilityLabel(microphone == .authorized ? "已开启麦克风" : "授权麦克风")
        microphoneAction.isBordered = microphone != .authorized
        microphoneAction.isEnabled = !requestingMicrophone && microphone != .authorized && microphone != .restricted
    }

    @objc private func openSettings() { onOpenSettings?() }
    @objc private func requestMicrophone() { onRequestMicrophone?() }
    @objc private func revealApplication() { onRevealApplication?() }
    @objc private func toggleRecovery() { setRecoveryExpanded(recoveryMessage.isHidden) }

    private func setRecoveryExpanded(_ expanded: Bool) {
        recoveryMessage.isHidden = !expanded
        recovery.title = expanded ? "收起重新授权步骤" : "拖入没反应？"
        guard let window else { return }
        let bounds = NSRect(origin: .zero, size: NSSize(width: Self.panelSize.width,
            height: Self.panelSize.height + (expanded ? 58 : 0)))
        let size = window.frameRect(forContentRect: bounds).size
        let frame = NSRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height)
        window.setFrame(frame, display: true)
    }

    func windowWillClose(_ notification: Notification) { onClose?() }
}

@MainActor final class AccessibilityAppDragView: NSView, NSDraggingSource {
    private let application: URL
    private let action: NSButton
    private var mouseDownEvent: NSEvent?

    init(application: URL, action: NSButton) {
        self.application = application
        self.action = action
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("辅助功能，可拖拽")
        setAccessibilityIdentifier("accessibility-app-drag")

        let row = permissionRow(icon: "accessibility", title: "辅助功能", detail: "全局快捷键和自动插入",
                                action: action)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let target = super.hitTest(point) else { return nil }
        return target === action ? target : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { mouseDownEvent = action.isEnabled ? event : nil }
    override func mouseUp(with event: NSEvent) { mouseDownEvent = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownEvent, action.isEnabled else { return }
        mouseDownEvent = nil
        let session = beginDraggingSession(with: [draggingItem()], event: start, source: self)
        session.draggingFormation = .none
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func draggingItem() -> NSDraggingItem {
        let item = NSDraggingItem(pasteboardWriter: application as NSURL)
        layoutSubtreeIfNeeded()
        if !bounds.isEmpty, let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: bitmap)
            let preview = NSImage(size: bounds.size)
            preview.addRepresentation(bitmap)
            item.setDraggingFrame(bounds, contents: preview)
        }
        return item
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

@MainActor private func permissionRow(icon symbol: String, title: String, detail: String, action: NSButton) -> NSView {
    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 19, weight: .medium)
    icon.contentTintColor = .systemMint
    icon.translatesAutoresizingMaskIntoConstraints = false
    let badge = NSView()
    badge.wantsLayer = true
    badge.layer?.backgroundColor = NSColor.systemMint.withAlphaComponent(0.13).cgColor
    badge.layer?.cornerRadius = 11
    badge.addSubview(icon)
    NSLayoutConstraint.activate([
        badge.widthAnchor.constraint(equalToConstant: 38),
        badge.heightAnchor.constraint(equalTo: badge.widthAnchor),
        icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
        icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor)
    ])
    let label = NSTextField(labelWithString: title)
    label.font = .systemFont(ofSize: 15, weight: .semibold)
    let caption = NSTextField(labelWithString: detail)
    caption.textColor = .secondaryLabelColor
    caption.font = .systemFont(ofSize: 12)
    let description = NSStackView(views: [label, caption])
    description.orientation = .vertical
    description.alignment = .leading
    description.spacing = 3
    action.bezelStyle = .rounded
    action.contentTintColor = .systemMint
    let row = NSView()
    for view in [badge, description, action] {
        view.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(view)
    }
    NSLayoutConstraint.activate([
        badge.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
        badge.topAnchor.constraint(equalTo: row.topAnchor, constant: 11),
        badge.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -11),
        description.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 12),
        description.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        description.trailingAnchor.constraint(lessThanOrEqualTo: action.leadingAnchor, constant: -12),
        action.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
        action.centerYAnchor.constraint(equalTo: row.centerYAnchor)
    ])
    row.wantsLayer = true
    row.layer?.cornerRadius = 13
    row.layer?.backgroundColor = NSColor(srgbRed: 0.107, green: 0.146, blue: 0.148, alpha: 1).cgColor
    row.layer?.borderColor = NSColor.white.withAlphaComponent(0.07).cgColor
    row.layer?.borderWidth = 1
    return row
}

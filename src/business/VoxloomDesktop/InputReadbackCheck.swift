#if DEBUG
import AppKit
import ApplicationServices

@MainActor final class InputReadbackCheck: NSObject, NSWindowDelegate {
    private let expected = NSTextField()
    private let outcome = NSTextField(wrappingLabelWithString: "等待检测")
    private lazy var output = NSTextView.scrollableTextView()
    private lazy var toggle = NSButton(title: "开始自动读回", target: self, action: #selector(toggleReading))
    private let monitor = InputReadbackMonitor(foregroundTarget: SystemPaste.foregroundTarget,
        observe: SystemTextInput.observeFocusedField, read: { pid in
            guard let field = SystemTextInput.captureLearningField(pid) else {
                return .failure(.init(detail: "未找到聚焦的可读编辑区"))
            }
            return field.snapshot()
        })
    private lazy var window = makeWindow()

    override init() {
        super.init()
        monitor.onUpdate = { [weak self] update in self?.display(update) }
    }

    func show() { window.makeKeyAndOrderFront(nil) }
    func inputChanged() { monitor.inputChanged() }
    func frontmostChanged() { monitor.frontmostChanged() }

    func stop() {
        guard monitor.isRunning else { return }
        monitor.stop()
        toggle.title = "开始自动读回"
        outcome.stringValue = "已停止"
    }

    func windowWillClose(_ notification: Notification) {
        stop()
        textView.string = ""
    }

    private var textView: NSTextView { output.documentView as! NSTextView }

    private func makeWindow() -> NSPanel {
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 490, height: 310),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "输入框读回验证"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.contentMinSize = NSSize(width: 380, height: 260)
        window.center()

        expected.setAccessibilityLabel("预期正文")
        expected.placeholderString = "预期正文（可选）"
        outcome.setAccessibilityLabel("读回结果")
        textView.isEditable = false
        textView.isRichText = false
        textView.allowsUndo = false
        textView.setAccessibilityLabel("实际读回正文")
        output.borderType = .bezelBorder
        let description = NSTextField(wrappingLabelWithString: "开启后切到目标输入框。按键或文本变化停止 1 秒后刷新。")
        let form = NSStackView(views: [description, expected, toggle, outcome, output])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 12
        form.translatesAutoresizingMaskIntoConstraints = false
        let content = window.contentView!
        content.addSubview(form)
        NSLayoutConstraint.activate([
            form.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            form.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            form.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            form.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            description.widthAnchor.constraint(equalTo: form.widthAnchor),
            expected.widthAnchor.constraint(equalTo: form.widthAnchor),
            outcome.widthAnchor.constraint(equalTo: form.widthAnchor),
            output.widthAnchor.constraint(equalTo: form.widthAnchor),
            output.heightAnchor.constraint(greaterThanOrEqualToConstant: 95)
        ])
        return window
    }

    @objc private func toggleReading() {
        if monitor.isRunning { stop(); return }
        guard AXIsProcessTrusted() else { outcome.stringValue = "Voxloom 当前没有辅助功能权限"; return }
        textView.string = ""
        outcome.stringValue = "等待切到目标输入框"
        toggle.title = "停止自动读回"
        monitor.start()
    }

    private func display(_ update: InputReadbackMonitor.Update) {
        switch update {
        case .waiting(let pid):
            textView.string = ""
            outcome.stringValue = "\(targetName(pid)) · 等待读回"
        case .read(let pid, .success(let snapshot)):
            textView.string = snapshot.text
            let selection = snapshot.selection.map { NSStringFromRange($0) } ?? "未提供"
            let comparison = if expected.stringValue.isEmpty { "" }
                else { snapshot.text == expected.stringValue ? " · 精确匹配" : " · 正文与预期不同" }
            outcome.stringValue = "\(targetName(pid)) · \(snapshot.text.utf8.count) 字节 · 选区 \(selection)\(comparison)"
        case .read(let pid, .failure(let error)):
            textView.string = ""
            outcome.stringValue = "\(targetName(pid)) · 读回失败 · \(error.detail)"
        }
    }

    private func targetName(_ pid: pid_t) -> String {
        NSRunningApplication(processIdentifier: pid)?.localizedName ?? "进程 \(pid)"
    }
}
#endif

import AppKit
import SpeechInput

@MainActor final class VocabularyDataWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    enum Page { case vocabulary, activity }

    private let page: Page
    private let presentHistory: (NSWindowController) -> Void
    private let summary = NSTextField(wrappingLabelWithString: "")
    private let table = NSTableView()
    private let comparisonViews: ComparisonViews?
    private lazy var deleteWordButton = NSButton(title: "删除所选词", target: self, action: #selector(deleteSelectedWord))
    private lazy var historyButton = NSButton(title: "查看记录…", target: self, action: #selector(showSelectedHistory))
    private weak var vocabularyLearning: DictationVocabularyLearning?
    private var deletingWord = false
    private var vocabularyEntries: [DictationVocabularyEntry] = []
    private var historyWindow: (term: String, controller: NSWindowController)?
    private var activities: [DictationVocabularyLearning.Activity] = []
    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        return formatter
    }()
    private(set) var rows: [[String]] = []
    var displayedComparison: (before: String, after: String)? {
        comparisonViews.map { ($0.before.string, $0.after.string) }
    }

    init(page: Page, presentHistory: @escaping (NSWindowController) -> Void = { $0.showWindow(nil) }) {
        self.page = page
        self.presentHistory = presentHistory
        comparisonViews = page == .activity ? ComparisonViews() : nil
        let size = page == .activity ? NSSize(width: 750, height: 540) : NSSize(width: 630, height: 400)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = page == .vocabulary ? "自动词库" : "后台学习活动"
        window.contentMinSize = NSSize(width: 480, height: page == .activity ? 410 : 260)
        window.isReleasedWhenClosed = false
        super.init(window: window)

        let columns: [(String, CGFloat)] = page == .vocabulary
            ? [("误识别", 178), ("纠正词", 178), ("次数", 62), ("最近纠正", 162)]
            : [("时间", 142), ("来源", 105), ("触发", 124), ("事件", 325)]
        for (index, column) in columns.enumerated() {
            let item = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
            item.title = column.0
            item.width = column.1
            table.addTableColumn(item)
        }
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 26
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(window.title)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder
        summary.textColor = .secondaryLabelColor

        let content = window.contentView!
        summary.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(summary)
        content.addSubview(scroll)
        var layout = [
            summary.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            summary.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            summary.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            scroll.leadingAnchor.constraint(equalTo: summary.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: summary.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: summary.bottomAnchor, constant: 12),
        ]
        if let comparisonViews {
            let comparison = comparisonViews.view
            comparison.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(comparison)
            layout += [comparison.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
                       comparison.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
                       comparison.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 14),
                       comparison.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
                       comparison.heightAnchor.constraint(equalToConstant: 175)]
        } else {
            historyButton.translatesAutoresizingMaskIntoConstraints = false
            historyButton.isEnabled = false
            deleteWordButton.translatesAutoresizingMaskIntoConstraints = false
            deleteWordButton.isEnabled = false
            content.addSubview(historyButton)
            content.addSubview(deleteWordButton)
            layout += [historyButton.trailingAnchor.constraint(equalTo: deleteWordButton.leadingAnchor, constant: -10),
                       historyButton.centerYAnchor.constraint(equalTo: deleteWordButton.centerYAnchor),
                       deleteWordButton.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
                       deleteWordButton.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 12),
                       deleteWordButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)]
        }
        NSLayoutConstraint.activate(layout)
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    func render(_ learning: DictationVocabularyLearning) {
        let selected = activities.indices.contains(table.selectedRow) ? activities[table.selectedRow].id : nil
        let selectedWord = selectedVocabularyEntry?.candidate
        switch page {
        case .vocabulary:
            vocabularyLearning = learning
            vocabularyEntries = learning.entries
            if let historyWindow, !vocabularyEntries.contains(where: { $0.candidate.preferred == historyWindow.term }) {
                historyWindow.controller.close()
                self.historyWindow = nil
            }
            rows = vocabularyEntries.map { entry in
                [entry.candidate.heard, entry.candidate.preferred, String(entry.count), dateFormatter.string(from: entry.lastLearnedAt)]
            }
            summary.stringValue = rows.isEmpty ? "还没有学到词汇。已确认的听写纠正会在这里显示。" : "\(rows.count) 个纠正词对 · 保存在本机"
        case .activity:
            let status = learning.status
            summary.stringValue = "\(status.phase.label) · 队列 \(status.queued) · 已学词对 \(learning.entries.count)"
            activities = learning.activities
            rows = activities.map { entry in
                [dateFormatter.string(from: entry.timestamp), entry.source == .draft ? "Voxloom 草稿" : "目标输入框",
                 entry.trigger?.label ?? "—", entry.event.label]
            }
        }
        table.reloadData()
        if page == .activity {
            if !activities.isEmpty {
                let row = activities.firstIndex { $0.id == selected } ?? 0
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
            updateComparison()
        } else {
            if let selectedWord, let row = vocabularyEntries.firstIndex(where: {
                $0.candidate.heard == selectedWord.heard && $0.candidate.preferred == selectedWord.preferred
            }) {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            } else {
                table.deselectAll(nil)
            }
            updateWordActions()
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if page == .vocabulary { updateWordActions() }
        else { updateComparison() }
    }

    private var selectedVocabularyEntry: DictationVocabularyEntry? {
        guard vocabularyEntries.indices.contains(table.selectedRow) else { return nil }
        return vocabularyEntries[table.selectedRow]
    }

    private func updateWordActions() {
        let entry = selectedVocabularyEntry
        deleteWordButton.isEnabled = !deletingWord && entry != nil
        historyButton.isEnabled = !deletingWord && entry?.occurrences.contains { $0.context != nil } == true
    }

    @objc private func showSelectedHistory() {
        guard let entry = selectedVocabularyEntry else { return }
        let occurrences = entry.occurrences.filter { $0.context != nil }.sorted { $0.editedAt > $1.editedAt }
        guard !occurrences.isEmpty else { return }

        let content = VocabularyHistoryView(occurrences: occurrences, dateFormatter: dateFormatter)
        let reader = NSWindow(contentRect: content.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        reader.title = "「\(entry.candidate.preferred)」的学习记录"
        reader.isReleasedWhenClosed = false
        reader.contentView = content
        reader.center()
        let controller = NSWindowController(window: reader)
        historyWindow?.controller.close()
        historyWindow = (entry.candidate.preferred, controller)
        presentHistory(controller)
    }

    @objc private func deleteSelectedWord() {
        guard !deletingWord, let term = selectedVocabularyEntry?.candidate.preferred, let vocabularyLearning else { return }
        deletingWord = true
        updateWordActions()
        Task { [weak self] in
            defer {
                self?.deletingWord = false
                self?.updateWordActions()
            }
            do {
                try await vocabularyLearning.removeLearnedTerm(term)
            } catch {
                self?.summary.stringValue = "无法删除所选词，请重试。"
            }
        }
    }

    private func updateComparison() {
        guard let views = comparisonViews else { return }
        #if DEBUG
        if activities.indices.contains(table.selectedRow) {
            let activity = activities[table.selectedRow]
            if let comparison = activity.comparison {
                views.before.string = comparison.inserted
                views.after.string = comparison.edited
                return
            }
            if let diagnostic = activity.diagnostic {
                views.before.string = "读回诊断\n\(diagnostic)"
                views.after.string = "此事件没有可比较的后文。"
                return
            }
        }
        #endif
        views.before.string = "此事件没有可比较的前文。"
        views.after.string = "此事件没有可比较的后文。"
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let key = tableColumn?.identifier.rawValue, let column = Int(key), rows.indices.contains(row),
              rows[row].indices.contains(column) else { return nil }
        let label = NSTextField(labelWithString: rows[row][column])
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = label.stringValue
        return label
    }
}

@MainActor private final class VocabularyHistoryView: NSStackView {
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let comparison = ComparisonViews()
    private let occurrences: [DictationVocabularyOccurrence]

    init(occurrences: [DictationVocabularyOccurrence], dateFormatter: DateFormatter) {
        self.occurrences = occurrences
        super.init(frame: NSRect(x: 0, y: 0, width: 580, height: 246))
        orientation = .vertical
        alignment = .leading
        spacing = 12
        edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        picker.setAccessibilityLabel("纠正时间")
        var dates = Set<String>()
        for (index, occurrence) in occurrences.enumerated() {
            let date = dateFormatter.string(from: occurrence.editedAt)
            picker.addItem(withTitle: dates.insert(date).inserted ? date : "\(date)（\(index + 1)）")
        }
        picker.target = self
        picker.action = #selector(showSelectedRecord)
        addArrangedSubview(picker)
        addArrangedSubview(comparison.view)
        comparison.view.widthAnchor.constraint(equalTo: widthAnchor, constant: -40).isActive = true
        picker.selectItem(at: 0)
        showSelectedRecord()
    }

    required init?(coder: NSCoder) { nil }

    @objc private func showSelectedRecord() {
        let row = picker.indexOfSelectedItem
        guard occurrences.indices.contains(row), let context = occurrences[row].context else { return }
        comparison.before.string = context.inserted
        comparison.after.string = context.edited
    }
}

@MainActor private struct ComparisonViews {
    let view: NSStackView
    let before: NSTextView
    let after: NSTextView

    init() {
        let left = Self.makePane(title: "比较前")
        let right = Self.makePane(title: "编辑后")
        before = left.text
        after = right.text
        view = NSStackView(views: [left.stack, right.stack])
        view.distribution = .fillEqually
        view.alignment = .top
        view.spacing = 12
    }

    private static func makePane(title: String) -> (stack: NSStackView, text: NSTextView) {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        let scroll = NSTextView.scrollableTextView()
        scroll.borderType = .bezelBorder
        let text = scroll.documentView as! NSTextView
        text.isEditable = false
        text.font = .systemFont(ofSize: 13)
        text.setAccessibilityLabel(title)
        let stack = NSStackView(views: [titleLabel, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 148).isActive = true
        return (stack, text)
    }
}

private extension DictationVocabularyLearning.Trigger {
    var label: String {
        switch self {
        case .draftInsertion: "确认插入"
        case .keyboardIdle: "停键 1.5 秒"
        case .returnKey: "Enter"
        case .appSwitch: "切换 App"
        }
    }
}

private extension DictationVocabularyLearning.Phase {
    var label: String {
        switch self {
        case .disabled: "自动学习已关闭"
        case .idle: "等待取样"
        case .paused: "听写优先 · 学习已暂停"
        case .waitingForModel: "等待 Omni 就绪"
        case .analyzing: "正在后台分析"
        }
    }
}

private extension DictationVocabularyLearning.Event {
    var label: String {
        switch self {
        case .waitingForEdit: "已确认插入，等待编辑"
        case .sampled: "已读取编辑快照"
        case .discarded(let reason): "跳过 · \(reason.label)"
        case .queued: "样本已排队"
        case .paused: "为本轮听写暂停学习"
        case .analyzing: "正在比较文本并筛选词汇"
        case .learned(let count): "已记下 \(count) 个词对"
        case .noTerms: "没有需要记住的词汇"
        case .failed(let reason): "学习失败 · \(reason)"
        }
    }
}

private extension DictationVocabularyLearning.SkipReason {
    var label: String {
        switch self {
        case .insertionFieldUnavailable: "粘贴前未能确认目标输入框"
        case .insertionTextUnreadable: "粘贴前无法读取目标文本"
        case .pasteUnconfirmed: "粘贴后无法唯一确认插入范围"
        case .fieldUnreadable: "当前输入框文本已无法读取"
        case .fieldChanged: "已经切换目标 App"
        case .replacedRegion: "原插入段被重写或无法定位"
        case .unchangedRegion: "原插入段未修改"
        case .emptyField: "输入框已清空"
        case .unsupportedEdit: "当前编辑无法形成有效样本"
        case .expired: "本轮取样窗口已结束"
        case .queueFull: "等待队列已满"
        }
    }
}

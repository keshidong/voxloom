import AppKit
import Carbon
import SpeechFoundation

@MainActor final class SettingsWindow: NSWindowController, NSTextFieldDelegate, NSWindowDelegate {
    let correction = NSPopUpButton()
    let language = NSPopUpButton()
    let vocabulary = NSTextField()
    let automaticVocabulary = NSButton(checkboxWithTitle: "自动学习词汇", target: nil, action: nil)
    let gpu = NSButton(checkboxWithTitle: "使用 GPU 加速 Omni", target: nil, action: nil)
    let voiceIsolation = NSButton(checkboxWithTitle: "只保留我的声音（实验）", target: nil, action: nil)
    let enableAccessibility = NSButton(title: "启用辅助功能", target: nil, action: nil)
    private let changeTrigger = NSButton(title: "更改…", target: nil, action: nil)
    private let resetTrigger = NSButton(title: "恢复 Fn", target: nil, action: nil)
    private let triggerLabel = NSTextField(labelWithString: "")
    private var trigger: DictationTrigger = .fn
    private var triggerCapture = DictationTrigger.Capture()
    private var triggerMonitor: Any?
    private let permissionStatus = NSTextField(labelWithString: "")
    private let voiceStatus = NSTextField(labelWithString: "")
    private let recognitionDownload = ModelDownloadRow()
    private let correctionDownload = ModelDownloadRow()
    private let isolationDownload = ModelDownloadRow()
    private let correctionModels: [DictationCorrectionModel]
    private var voiceRows: [(kind: VoiceSampleKind, label: NSTextField, record: NSButton,
                             play: NSButton, remove: NSButton)] = []
    var onChange: ((DictationSettings) -> Void)?
    var onRecordVoice: ((VoiceSampleKind) -> Void)?
    var onPlayVoice: ((VoiceSampleKind) -> Void)?
    var onRemoveVoice: ((VoiceSampleKind) -> Void)?
    var onClose: (() -> Void)?
    var onRetryModel: ((String) -> Void)?
    var onTriggerCapture: ((Bool) -> Void)?
    var onShowVocabulary: (() -> Void)?
    @objc private func showVocabulary() { onShowVocabulary?() }
    #if DEBUG
    private let correctionContext = NSButton(title: "查看纠错模型上下文", target: nil, action: nil)
    var onShowOmniContext: (() -> Void)?
    var onShowLearningActivity: (() -> Void)?
    var onShowInputReadbackCheck: (() -> Void)?

    @objc private func showOmniContext() {
        guard !correctionContext.isHidden else { return }
        onShowOmniContext?()
    }
    @objc private func showLearningActivity() { onShowLearningActivity?() }
    @objc private func showInputReadbackCheck() { onShowInputReadbackCheck?() }
    #endif

    init(settings: DictationSettings, hasModelDownloads: Bool = false, supportsOmni: Bool = false) {
        correctionModels = supportsOmni ? DictationCorrectionModel.allCases : [.off]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: hasModelDownloads ? 822 : 722),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "\(VoxloomIdentity.displayName()) 设置"
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
        build()
        load(settings)
    }

    required init?(coder: NSCoder) { nil }

    func updatePermissions(_ availability: DictationAvailability) {
        permissionStatus.stringValue = switch (availability.globalShortcut, availability.canInsert) {
        case (true, true): "全局快捷键和自动插入已启用"
        case (false, true): "全局快捷键暂不可用"
        case (_, false): "在系统设置的「辅助功能」中允许 \(VoxloomIdentity.displayName())"
        }
        enableAccessibility.isEnabled = !availability.canInsert
    }

    private func build() {
        let heading = NSTextField(labelWithString: "识别与纠错")
        heading.font = .systemFont(ofSize: 22, weight: .semibold)
        let hint = NSTextField(labelWithString: "模型与词汇设置在下一次录音时生效。")
        hint.textColor = .secondaryLabelColor
        let recognition = NSTextField(labelWithString: RecognitionModel.qwen.title)
        correction.addItems(withTitles: correctionModels.map(\.title))
        correction.item(withTitle: DictationCorrectionModel.omni.title)?.toolTip = "约 20 GB。仅在松开听写键后本地复核录音。"
        language.addItems(withTitles: ["自动", "中文", "English"])
        vocabulary.placeholderString = "术语、人名或产品名"
        vocabulary.delegate = self
        for (control, label) in [(recognition, "转写模型"), (correction, "纠错模型"),
                                  (language, "语言"), (vocabulary, "词汇提示")] {
            control.setAccessibilityLabel(label)
        }
        for control in [correction, language, gpu, voiceIsolation, automaticVocabulary] {
            control.target = self
            control.action = #selector(changed)
        }
        let models = NSGridView(views: [
            [NSTextField(labelWithString: "转写模型"), recognition],
            [NSTextField(labelWithString: "纠错模型"), correction],
            [NSTextField(labelWithString: "语言"), language],
            [NSTextField(labelWithString: "词汇提示"), vocabulary]
        ])
        models.columnSpacing = 18
        models.rowSpacing = 9
        models.column(at: 0).xPlacement = .trailing
        models.column(at: 1).xPlacement = .fill
        vocabulary.widthAnchor.constraint(greaterThanOrEqualToConstant: 236).isActive = true
        let permissionHeading = NSTextField(labelWithString: "快捷键与插入")
        permissionHeading.font = .systemFont(ofSize: 17, weight: .semibold)
        changeTrigger.target = self
        changeTrigger.action = #selector(beginTriggerCapture)
        changeTrigger.setAccessibilityLabel("更改按住说话键")
        resetTrigger.target = self
        resetTrigger.action = #selector(useFunctionKey)
        let keyboard = NSStackView(views: [NSTextField(labelWithString: "按住说话键"),
                                           triggerLabel, changeTrigger, resetTrigger])
        keyboard.alignment = .centerY
        keyboard.spacing = 8
        permissionStatus.textColor = .secondaryLabelColor
        let permissions = NSStackView(views: [enableAccessibility, permissionStatus])
        permissions.alignment = .centerY
        permissions.spacing = 10
        let separator = NSBox()
        separator.boxType = .separator
        let voiceSection = makeVoiceSection()
        automaticVocabulary.toolTip = "使用本地 Omni 在空闲时从已确认的编辑学习词汇。"
        let vocabularyControls = NSStackView(views: [automaticVocabulary,
            NSButton(title: "查看词库…", target: self, action: #selector(showVocabulary))])
        vocabularyControls.alignment = .centerY
        vocabularyControls.spacing = 9
        #if DEBUG
        vocabularyControls.addArrangedSubview(NSButton(title: "学习活动…", target: self, action: #selector(showLearningActivity)))
        vocabularyControls.addArrangedSubview(NSButton(title: "测试读回…", target: self, action: #selector(showInputReadbackCheck)))
        #endif
        let stack = NSStackView(views: [heading, hint, models, recognitionDownload, correctionDownload,
                                       gpu, vocabularyControls,
                                       separator, voiceSection, permissionHeading, keyboard, permissions])
        #if DEBUG
        if correctionModels.contains(.omni) {
            correctionContext.target = self
            correctionContext.action = #selector(showOmniContext)
            stack.insertArrangedSubview(correctionContext, at: 5)
        }
        #endif
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = window!.contentView!
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -16),
            separator.widthAnchor.constraint(equalTo: stack.widthAnchor),
            voiceSection.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    private func makeVoiceSection() -> NSView {
        let heading = NSTextField(labelWithString: "人声分离")
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        let prompt = NSTextField(labelWithString: "录制时可以读这句")
        prompt.textColor = .secondaryLabelColor
        let example = NSTextField(wrappingLabelWithString: "今天我想试试语音输入。Can you hear me clearly?")
        voiceStatus.textColor = .secondaryLabelColor
        voiceRows = VoiceSampleKind.allCases.enumerated().map { index, kind in
            let label = NSTextField(labelWithString: kind.label)
            let record = NSButton(title: "录制", target: self, action: #selector(recordVoice(_:)))
            let play = NSButton(title: "试听", target: self, action: #selector(playVoice(_:)))
            let remove = NSButton(title: "删除", target: self, action: #selector(removeVoice(_:)))
            record.tag = index
            play.tag = index
            remove.tag = index
            record.setAccessibilityLabel("录制\(kind.label)样本")
            remove.setAccessibilityLabel("删除\(kind.label)样本")
            return (kind, label, record, play, remove)
        }
        let rows = NSGridView(views: voiceRows.map { [$0.label, $0.record, $0.play, $0.remove] })
        rows.rowSpacing = 4
        rows.columnSpacing = 12
        let section = NSStackView(views: [heading, voiceIsolation, isolationDownload, prompt, example, rows, voiceStatus])
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 6
        example.widthAnchor.constraint(lessThanOrEqualTo: section.widthAnchor).isActive = true
        return section
    }

    func updateModelDownloads(_ setup: ModelPreparation, settings: DictationSettings) {
        let model = settings.model
        let recognitionStatus = setup.status(for: model.rawValue)
        let activityGroup = LocalModels.qwenVoiceActivityGroup
        if recognitionStatus == .ready,
           let activityStatus = setup.statusIfAvailable(for: activityGroup), activityStatus != .ready {
            recognitionDownload.render("Qwen 人声检测", status: activityStatus)
            recognitionDownload.onRetry = { [weak self] in self?.onRetryModel?(activityGroup) }
        } else {
            recognitionDownload.render(model.title, status: recognitionStatus)
            recognitionDownload.onRetry = { [weak self] in self?.onRetryModel?(model.rawValue) }
        }
        let correctionGroup = settings.omniDownloadGroup
        correctionDownload.render(DictationCorrectionModel.omni.title, status: correctionGroup.flatMap(setup.statusIfAvailable))
        isolationDownload.render("人声分离模型", status: settings.usesVoiceIsolation ? setup.status(for: "voiceIsolation") : nil)
        correctionDownload.onRetry = correctionGroup.map { group in { [weak self] in self?.onRetryModel?(group) } }
        isolationDownload.onRetry = { [weak self] in self?.onRetryModel?("voiceIsolation") }
    }

    func updateVoiceEnrollment(_ enrollment: VoiceEnrollment, modelAvailable: Bool) {
        voiceIsolation.isEnabled = modelAvailable || voiceIsolation.state == .on
        voiceStatus.stringValue = enrollment.notice ?? (modelAvailable
            ? "每段录 3～8 秒。样本保存在本机。"
            : "此安装包未包含人声分离模型")
        for row in voiceRows {
            let saved = enrollment.store.contains(row.kind)
            let active = enrollment.active == row.kind
            let playing = enrollment.playing == row.kind
            row.label.stringValue = row.kind.label + (saved ? " · 已录" : "")
            row.record.title = active ? (enrollment.isRecording ? "保存" : "取消") : (saved ? "重录" : "录制")
            row.record.isEnabled = active || enrollment.active == nil
            row.play.title = playing ? "停止" : "试听"
            row.play.setAccessibilityLabel((playing ? "停止试听" : "试听") + row.kind.label + "样本")
            row.play.isEnabled = saved && enrollment.active == nil
            row.remove.isEnabled = saved && enrollment.active == nil
        }
    }

    func windowWillClose(_ notification: Notification) {
        stopTriggerCapture()
        onClose?()
    }

    func windowDidResignKey(_ notification: Notification) { stopTriggerCapture() }

    @objc private func beginTriggerCapture() {
        if triggerMonitor != nil { stopTriggerCapture(); return }
        changeTrigger.title = "取消"
        triggerLabel.stringValue = "按下单键或组合键"
        resetTrigger.isEnabled = false
        onTriggerCapture?(true)
        triggerMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            let captured = MainActor.assumeIsolated { self?.captureTrigger(event) == true }
            return captured ? nil : event
        }
        if triggerMonitor == nil {
            onTriggerCapture?(false)
            refreshTriggerControls()
        }
    }

    private func captureTrigger(_ event: NSEvent) -> Bool {
        guard window?.isKeyWindow == true else { return false }
        if event.type == .keyDown, Int(event.keyCode) == kVK_Escape {
            stopTriggerCapture()
        } else if let captured = triggerCapture.receive(event) {
            trigger = captured
            stopTriggerCapture()
            changed()
        } else if event.type == .keyDown, !event.isARepeat {
            triggerLabel.stringValue = "请试另一个快捷键"
        }
        return true
    }

    func stopTriggerCapture() {
        guard let triggerMonitor else { return }
        NSEvent.removeMonitor(triggerMonitor)
        self.triggerMonitor = nil
        triggerCapture = .init()
        onTriggerCapture?(false)
        refreshTriggerControls()
    }

    @objc private func useFunctionKey() {
        trigger = .fn
        refreshTriggerControls()
        changed()
    }

    private func refreshTriggerControls() {
        triggerLabel.stringValue = trigger.name
        changeTrigger.title = "更改…"
        triggerLabel.toolTip = "按住 \(trigger.name) 时听写"
        resetTrigger.isEnabled = trigger != .fn
    }
    @objc private func recordVoice(_ sender: NSButton) { onRecordVoice?(VoiceSampleKind.allCases[sender.tag]) }
    @objc private func playVoice(_ sender: NSButton) { onPlayVoice?(VoiceSampleKind.allCases[sender.tag]) }
    @objc private func removeVoice(_ sender: NSButton) { onRemoveVoice?(VoiceSampleKind.allCases[sender.tag]) }

    private func load(_ settings: DictationSettings) {
        trigger = settings.trigger
        refreshTriggerControls()
        correction.selectItem(withTitle: correctionModels.contains(settings.correctionModel)
            ? settings.correctionModel.title : DictationCorrectionModel.off.title)
        language.selectItem(at: RecognitionLanguage.allCases.firstIndex(of: settings.language) ?? 0)
        vocabulary.stringValue = settings.vocabulary
        automaticVocabulary.state = settings.learnsVocabulary ? .on : .off
        automaticVocabulary.isEnabled = correctionModels.contains(.omni) || settings.learnsVocabulary
        gpu.state = settings.usesGPU ? .on : .off
        voiceIsolation.state = settings.usesVoiceIsolation ? .on : .off
        updateOmniControls(settings)
    }

    private func updateOmniControls(_ settings: DictationSettings) {
        let supportsOmni = correctionModels.contains(.omni)
        gpu.isHidden = !supportsOmni || settings.omniDownloadGroup == nil
        #if DEBUG
        correctionContext.isHidden = !supportsOmni || settings.correctionModel != .omni
        #endif
    }

    func controlTextDidChange(_ notification: Notification) { changed() }

    @objc private func changed() {
        guard language.indexOfSelectedItem >= 0,
              correctionModels.indices.contains(correction.indexOfSelectedItem) else { return }
        var selected = DictationSettings()
        selected.trigger = trigger
        selected.language = RecognitionLanguage.allCases[language.indexOfSelectedItem]
        selected.correctionModel = correctionModels[correction.indexOfSelectedItem]
        selected.vocabulary = String(vocabulary.stringValue.prefix(240))
        selected.learnsVocabulary = automaticVocabulary.state == .on
        selected.usesGPU = gpu.state == .on
        selected.usesVoiceIsolation = voiceIsolation.state == .on
        updateOmniControls(selected)
        onChange?(selected)
    }
}

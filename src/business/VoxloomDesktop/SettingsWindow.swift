import AppKit
import Carbon
import SpeechFoundation

@MainActor final class SettingsWindow: NSWindowController, NSTextFieldDelegate, NSWindowDelegate {
    private let recognition = NSPopUpButton()
    let correction = NSPopUpButton()
    let language = NSPopUpButton()
    let vocabulary = NSTextField()
    let automaticVocabulary = NSButton(checkboxWithTitle: "自动学习词汇", target: nil, action: nil)
    let voiceIsolation = NSButton(checkboxWithTitle: "只保留我的声音（实验）", target: nil, action: nil)
    let enableAccessibility = NSButton(title: "启用辅助功能", target: nil, action: nil)
    private let changeTrigger = NSButton(title: "更改…", target: nil, action: nil)
    private let resetTrigger = NSButton(title: "恢复 Fn", target: nil, action: nil)
    private let triggerLabel = NSTextField(labelWithString: "")
    private var trigger: DictationTrigger = .fn
    private var preferredLanguage: RecognitionLanguage = .chinese
    private var triggerCapture = DictationTrigger.Capture()
    private var triggerMonitor: Any?
    private let permissionStatus = NSTextField(wrappingLabelWithString: "")
    private let voiceStatus = NSTextField(labelWithString: "")
    private let recognitionHint = NSTextField(labelWithString: "")
    private let recognitionDownload = ModelDownloadRow()
    private let recognitionModels: [RecognitionModel]
    private let optionalRecognitionDownloads: [(model: RecognitionModel, row: ModelDownloadRow)]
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
    var onCancelRecognitionDownload: ((RecognitionModel) -> Void)?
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

    init(settings: DictationSettings, hasModelDownloads: Bool = false, supportsOmni: Bool = false,
         recognitionModels: [RecognitionModel] = [.qwen]) {
        self.recognitionModels = recognitionModels
        optionalRecognitionDownloads = recognitionModels.filter { $0 != .qwen }.map { ($0, ModelDownloadRow()) }
        correctionModels = supportsOmni ? DictationCorrectionModel.allCases : [.off]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: hasModelDownloads ? 700 : 650),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.contentMinSize = NSSize(width: 560, height: 440)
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
        enableAccessibility.isHidden = availability.canInsert
    }

    private func build() {
        guard let content = window?.contentView else { return }
        changeTrigger.target = self
        changeTrigger.action = #selector(beginTriggerCapture)
        changeTrigger.setAccessibilityLabel("更改按住说话键")
        resetTrigger.target = self
        resetTrigger.action = #selector(useFunctionKey)
        let shortcut = SettingsLayout.shortcut(key: triggerLabel, change: changeTrigger, reset: resetTrigger)
        let footer = SettingsLayout.permissions(status: permissionStatus, action: enableAccessibility)
        SettingsLayout.install(shortcut: shortcut,
                               sections: [makeRecognitionSection(), makeVocabularySection(), makeVoiceSection()],
                               footer: footer, in: content)
    }

    private func makeRecognitionSection() -> NSView {
        recognitionHint.font = .systemFont(ofSize: 12)
        recognitionHint.textColor = .secondaryLabelColor
        recognition.addItems(withTitles: recognitionModels.map(\.title))
        let recognitionControl: NSView = recognitionModels.count > 1
            ? recognition : NSTextField(labelWithString: RecognitionModel.qwen.title)
        correction.addItems(withTitles: correctionModels.map(\.title))
        correction.item(withTitle: DictationCorrectionModel.omni.title)?.toolTip = "约 20 GB。仅在松开听写键后本地复核录音。"
        language.addItems(withTitles: ["自动", "中文", "English"])
        for (control, label) in [(recognitionControl, "转写模型"), (correction, "纠错模型"), (language, "语言")] {
            control.setAccessibilityLabel(label)
        }
        for control in [recognition, correction, language] {
            control.target = self
            control.action = #selector(changed)
        }
        let models = NSGridView(views: [
            [NSTextField(labelWithString: "转写模型"), recognitionControl],
            [NSTextField(labelWithString: "纠错模型"), correction],
            [NSTextField(labelWithString: "语言"), language]
        ])
        models.columnSpacing = 12
        models.rowSpacing = 9
        models.column(at: 0).xPlacement = .leading
        models.column(at: 0).width = 96
        models.column(at: 1).xPlacement = .leading
        correction.widthAnchor.constraint(greaterThanOrEqualToConstant: 236).isActive = true
        language.widthAnchor.constraint(greaterThanOrEqualToConstant: 236).isActive = true

        var rows: [NSView] = [recognitionHint, models, recognitionDownload]
        rows += optionalRecognitionDownloads.map(\.row)
        rows.append(correctionDownload)
        #if DEBUG
        if correctionModels.contains(.omni) {
            correctionContext.target = self
            correctionContext.action = #selector(showOmniContext)
            rows.append(correctionContext)
        }
        #endif
        return SettingsLayout.section("识别与纠错", content: rows, fillWidth: [models])
    }

    private func makeVocabularySection() -> NSView {
        let hint = NSTextField(wrappingLabelWithString: "多个词汇用中文或英文逗号分隔，词组内保留空格。")
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        vocabulary.placeholderString = "飞书文档，Core Audio，Voxloom"
        vocabulary.setAccessibilityLabel("词汇提示")
        vocabulary.setAccessibilityHelp(hint.stringValue)
        vocabulary.delegate = self
        automaticVocabulary.target = self
        automaticVocabulary.action = #selector(changed)
        automaticVocabulary.toolTip = "使用本地 Omni 在空闲时从已确认的编辑学习词汇。"
        let controls = NSStackView(views: [automaticVocabulary,
            NSButton(title: "查看词库…", target: self, action: #selector(showVocabulary))])
        controls.alignment = .centerY
        controls.spacing = 9
        #if DEBUG
        controls.addArrangedSubview(NSButton(title: "学习活动…", target: self, action: #selector(showLearningActivity)))
        controls.addArrangedSubview(NSButton(title: "测试读回…", target: self, action: #selector(showInputReadbackCheck)))
        #endif
        let section = SettingsLayout.section("词汇", content: [vocabulary, hint, controls], fillWidth: [vocabulary, hint])
        section.setCustomSpacing(5, after: vocabulary)
        return section
    }

    private func makeVoiceSection() -> NSView {
        voiceIsolation.target = self
        voiceIsolation.action = #selector(changed)
        let prompt = NSTextField(labelWithString: "录制时可以读这句")
        prompt.font = .systemFont(ofSize: 12)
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
        return SettingsLayout.section("人声分离",
            content: [voiceIsolation, isolationDownload, prompt, example, rows, voiceStatus], fillWidth: [example])
    }

    func updateRecognitionSelection(requested: RecognitionModel, active: RecognitionModel) {
        recognition.selectItem(withTitle: requested.title)
        language.isEnabled = requested.supportsLanguageSelection
        let languageSelection: RecognitionLanguage = language.isEnabled ? preferredLanguage : .automatic
        language.selectItem(at: RecognitionLanguage.allCases.firstIndex(of: languageSelection) ?? 0)
        recognitionHint.stringValue = requested == active
            ? "模型与语言设置在下一次录音时生效。"
            : "当前使用 \(active.title)，新模型就绪后切换。"
    }

    func updateModelDownloads(_ setup: ModelPreparation, settings: DictationSettings, requested: RecognitionModel) {
        let model = RecognitionModel.qwen
        let recognitionStatus = setup.status(for: model.rawValue)
        let activityGroup = LocalModels.qwenVoiceActivityGroup
        if recognitionStatus == .ready,
           let activityStatus = setup.statusIfAvailable(for: activityGroup), activityStatus != .ready {
            recognitionDownload.render("人声检测", status: activityStatus)
            recognitionDownload.onRetry = { [weak self] in self?.onRetryModel?(activityGroup) }
        } else {
            let showDefault = settings.model == model || requested == model
            recognitionDownload.render(model.title, status: showDefault ? recognitionStatus : nil)
            recognitionDownload.onRetry = { [weak self] in self?.onRetryModel?(model.rawValue) }
        }
        for (model, row) in optionalRecognitionDownloads {
            let status = setup.status(for: model.rawValue)
            let visible: Bool
            switch status {
            case .downloading, .failed: visible = true
            case .missing, .ready: visible = model == requested
            }
            row.onCancel = { [weak self] in self?.onCancelRecognitionDownload?(model) }
            row.onRetry = { [weak self] in self?.onRetryModel?(model.rawValue) }
            row.render(model.title, status: visible ? status : nil)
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
        resetTrigger.isHidden = trigger == .fn
    }
    @objc private func recordVoice(_ sender: NSButton) { onRecordVoice?(VoiceSampleKind.allCases[sender.tag]) }
    @objc private func playVoice(_ sender: NSButton) { onPlayVoice?(VoiceSampleKind.allCases[sender.tag]) }
    @objc private func removeVoice(_ sender: NSButton) { onRemoveVoice?(VoiceSampleKind.allCases[sender.tag]) }

    private func load(_ settings: DictationSettings) {
        trigger = settings.trigger
        preferredLanguage = settings.language
        updateRecognitionSelection(requested: settings.model, active: settings.model)
        refreshTriggerControls()
        correction.selectItem(withTitle: correctionModels.contains(settings.correctionModel)
            ? settings.correctionModel.title : DictationCorrectionModel.off.title)
        vocabulary.stringValue = settings.vocabulary
        automaticVocabulary.state = settings.learnsVocabulary ? .on : .off
        automaticVocabulary.isEnabled = correctionModels.contains(.omni) || settings.learnsVocabulary
        voiceIsolation.state = settings.usesVoiceIsolation ? .on : .off
        updateCorrectionContext(settings.correctionModel)
    }

    private func updateCorrectionContext(_ model: DictationCorrectionModel) {
        #if DEBUG
        correctionContext.isHidden = !correctionModels.contains(.omni) || model != .omni
        #endif
    }

    func controlTextDidChange(_ notification: Notification) { changed() }

    @objc private func changed() {
        guard language.indexOfSelectedItem >= 0,
              correctionModels.indices.contains(correction.indexOfSelectedItem) else { return }
        var selected = DictationSettings()
        if recognitionModels.indices.contains(recognition.indexOfSelectedItem) {
            selected.model = recognitionModels[recognition.indexOfSelectedItem]
        }
        selected.trigger = trigger
        if language.isEnabled {
            preferredLanguage = RecognitionLanguage.allCases[language.indexOfSelectedItem]
        }
        selected.language = preferredLanguage
        selected.correctionModel = correctionModels[correction.indexOfSelectedItem]
        selected.vocabulary = String(vocabulary.stringValue.prefix(240))
        selected.learnsVocabulary = automaticVocabulary.state == .on
        selected.usesVoiceIsolation = voiceIsolation.state == .on
        updateCorrectionContext(selected.correctionModel)
        onChange?(selected)
    }
}

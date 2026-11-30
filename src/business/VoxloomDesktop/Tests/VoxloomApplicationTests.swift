import AppKit
import ApplicationServices
import Carbon
import RxSwift
import SpeechFoundation
import SpeechInput
import Testing
@testable import VoxloomDesktop

@MainActor @Suite(.serialized) struct VoxloomApplicationTests {
    @Test(arguments: [true, false])
    func correctionMenuOffersOnlySupportedOmniAndOff(supportsOmni: Bool) {
        _ = NSApplication.shared
        var settings = DictationSettings()
        settings.correctionModel = .omni
        let window = SettingsWindow(settings: settings, supportsOmni: supportsOmni)

        let expected: [DictationCorrectionModel] = supportsOmni ? [.off, .omni] : [.off]
        #expect(window.correction.itemTitles == expected.map(\.title))
        let selected: DictationCorrectionModel = supportsOmni ? .omni : .off
        #expect(window.correction.titleOfSelectedItem == selected.title)
    }

    @Test func aCompactSettingsWindowKeepsTheShortcutAndPermissionWithinReach() throws {
        _ = NSApplication.shared
        var values = DictationSettings()
        values.correctionModel = .omni
        values.learnsVocabulary = true
        let settings = SettingsWindow(settings: values, hasModelDownloads: true, supportsOmni: true)
        let window = try #require(settings.window)
        let content = try #require(window.contentView)
        window.setContentSize(NSSize(width: 560, height: 450))
        content.layoutSubtreeIfNeeded()

        let shortcut = try #require(findButton(labeled: "更改按住说话键", in: content))
        let sample = try #require(findButton(labeled: "录制轻声样本", in: content))
        let scroll = try #require(settings.correction.enclosingScrollView)
        let document = try #require(scroll.documentView)
        let clip = scroll.contentView
        let shortcutFrame = shortcut.convert(shortcut.bounds, to: content)
        let permissionFrame = settings.enableAccessibility.convert(settings.enableAccessibility.bounds, to: content)
        #expect(content.bounds.contains(shortcutFrame))
        #expect(content.bounds.contains(permissionFrame))
        #expect(document.bounds.height > clip.bounds.height)
        #expect(!clip.bounds.contains(sample.convert(sample.bounds, to: clip)))

        clip.scroll(to: NSPoint(x: 0, y: document.bounds.maxY - clip.bounds.height))
        scroll.reflectScrolledClipView(clip)
        #expect(clip.bounds.contains(sample.convert(sample.bounds, to: clip)))
        #expect(shortcut.convert(shortcut.bounds, to: content) == shortcutFrame)
        #expect(settings.enableAccessibility.convert(settings.enableAccessibility.bounds, to: content) == permissionFrame)
    }

    @Test(arguments: [false, true])
    func holdingTheVoiceBarButtonAndReleasingOutsideInsertsAtTheOriginalCaret(overlapsShortcut: Bool) async throws {
        _ = NSApplication.shared
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let capture = FlowCapture()
        let clock = HistoricalScheduler(initialClock: Date(timeIntervalSince1970: 0))
        var inserted: String?
        var keyboard: DictationKeyInput?
        let app = VoxloomCoordinator(root: FileManager.default.temporaryDirectory, defaults: defaults,
            recognizer: { _ in SampleRecognizer(text: "第一段") }, capture: { capture },
            insertion: .init(foregroundTarget: { 101 }, canPost: { true }, paste: { text, pid in
                #expect(pid == 101)
                inserted = text
                return true
            }, captureFocus: { _ in { true } }), activate: { Issue.record("The voice bar must not activate Voxloom") },
            permissions: .init(isTrusted: { true }, canPostEvents: { true },
                microphoneAuthorization: { .authorized }), keyScheduler: clock, makeMonitor: { input in
                    keyboard = input
                    return DictationKeyMonitor(input: input, isTrusted: { false })
                })
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let panel = app.overlay.panel
        defer { panel.orderOut(nil) }
        let content = try #require(panel.contentView)
        let button = try #require(findButton(labeled: "按住说话", in: content))
        content.layoutSubtreeIfNeeded()
        #expect(button.frame.width >= 28 && button.frame.height >= 28)
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let outside = NSPoint(x: content.bounds.maxX + 24, y: center.y)
        func send(_ type: NSEvent.EventType, at point: NSPoint, time: TimeInterval) throws {
            panel.sendEvent(try mouseEvent(type, in: panel, at: point, time: time))
        }

        try send(.leftMouseDown, at: center, time: 0)
        clock.advanceTo(clock.clock.addingTimeInterval(0.1))
        try send(.leftMouseUp, at: center, time: 0.1)
        clock.advanceTo(clock.clock.addingTimeInterval(0.2))
        #expect(app.flow.canStart)
        #expect(capture.receive == nil)

        try send(.leftMouseDown, at: center, time: 0.3)
        clock.advanceTo(clock.clock.addingTimeInterval(0.2))
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while capture.receive == nil && ContinuousClock.now < deadline { await Task.yield() }
        try #require(capture.receive != nil)
        capture.receive?([3000, -3000])
        while app.flow.state?.live.samples.count != 2 && ContinuousClock.now < deadline { await Task.yield() }
        try #require(app.flow.state?.live.samples.count == 2)
        #expect(!panel.isKeyWindow)
        #expect(inserted == nil)
        if overlapsShortcut {
            let input = try #require(keyboard)
            input.changed(down: true)
            input.changed(down: false)
            capture.receive?([5000, -5000])
            while app.flow.state?.live.samples.count != 4 && !app.flow.canStart && ContinuousClock.now < deadline {
                await Task.yield()
            }
            #expect(app.flow.state?.live.samples.count == 4)
            #expect(inserted == nil)
        }
        try send(.leftMouseDragged, at: outside, time: 0.9)
        try send(.leftMouseUp, at: outside, time: 1.0)
        while !app.flow.canStart && ContinuousClock.now < deadline { await Task.yield() }
        #expect(inserted == "第一段")
        #expect(app.flow.canStart)
        await app.stop()
    }

    @Test func theMouseButtonRequestsMicrophoneAndDictatesWithoutAccessibility() async throws {
        _ = NSApplication.shared
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let capture = FlowCapture()
        let clock = HistoricalScheduler(initialClock: Date(timeIntervalSince1970: 0))
        var microphone = MicrophoneCapture.Authorization.notDetermined
        var requests = 0
        let app = VoxloomCoordinator(root: FileManager.default.temporaryDirectory, defaults: defaults,
            recognizer: { _ in SampleRecognizer(text: "保留草稿") }, capture: { capture },
            insertion: .init(foregroundTarget: { 101 }, canPost: { false }, paste: { _, _ in
                Issue.record("Automatic insertion requires Accessibility")
                return false
            }), activate: {}, permissions: .init(isTrusted: { false }, canPostEvents: { false },
                microphoneAuthorization: { microphone }, requestMicrophone: {
                    requests += 1
                    microphone = .authorized
                    return true
                }), keyScheduler: clock)
        app.connectViews()
        let panel = app.overlay.panel
        defer { panel.orderOut(nil) }
        let content = try #require(panel.contentView)
        let button = try #require(findButton(labeled: "按住说话", in: content))
        content.layoutSubtreeIfNeeded()
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)

        button.mouseDown(with: try mouseEvent(.leftMouseDown, in: panel, at: point, time: 0))
        button.mouseUp(with: try mouseEvent(.leftMouseUp, in: panel, at: point, time: 0.05))
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while requests == 0 && ContinuousClock.now < deadline { await Task.yield() }
        try #require(requests == 1)
        #expect(capture.receive == nil)
        #expect(app.overlay.status.stringValue == "按住左侧声波说话")
        try #require(!button.isHighlighted)

        // A system permission dialog can receive the first mouse-up event.
        button.mouseDown(with: try mouseEvent(.leftMouseDown, in: panel, at: point, time: 0.4))
        clock.advanceTo(clock.clock.addingTimeInterval(0.2))
        while capture.receive == nil && ContinuousClock.now < deadline { await Task.yield() }
        try #require(capture.receive != nil)
        capture.receive?([3000, -3000])
        while capture.receive != nil && app.flow.state?.live.samples.count != 2 && ContinuousClock.now < deadline {
            await Task.yield()
        }
        button.mouseUp(with: try mouseEvent(.leftMouseUp, in: panel, at: point, time: 0.7))
        while !app.flow.canStart && ContinuousClock.now < deadline { await Task.yield() }
        #expect(app.flow.state?.text == "保留草稿")
        #expect(app.overlay.status.stringValue == InsertionError.permission.localizedDescription)
        await app.stop()
    }

    @Test func settingsRecordsTheCompleteShortcutAndCanRestoreFn() throws {
        let app = NSApplication.shared
        let settings = SettingsWindow(settings: .init())
        let original = try #require(settings.window)
        let content = try #require(original.contentView)
        let window = ShortcutCaptureTestWindow(contentRect: original.frame, styleMask: .titled,
                                               backing: .buffered, defer: false)
        // Drive the local event monitor without activating the test host.
        original.contentView = nil
        window.contentView = content
        settings.window = window
        defer {
            settings.stopTriggerCapture()
            window.orderOut(nil)
        }
        var selected: [DictationTrigger] = []
        settings.onChange = { selected.append($0.trigger) }
        try #require(findButton(labeled: "更改按住说话键", in: content)).performClick(nil)

        func send(_ type: NSEvent.EventType, key: Int, modifiers: NSEvent.ModifierFlags) throws {
            let event = try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: UInt16(key)))
            app.sendEvent(event)
        }

        try send(.flagsChanged, key: kVK_Command, modifiers: .command)
        try send(.flagsChanged, key: kVK_Shift, modifiers: [.command, .shift])
        #expect(selected.isEmpty)
        try send(.keyDown, key: kVK_Space, modifiers: [.command, .shift])
        #expect(selected.map(\.name) == ["⇧⌘空格"])
        try #require(findButton(labeled: "恢复 Fn", in: content)).performClick(nil)
        #expect(selected.last == .fn)
    }

    @Test func showingTheVoiceBarRestoresItAboveTheDock() throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)
        let bounds = screen.visibleFrame
        let app = VoxloomCoordinator(root: FileManager.default.temporaryDirectory, activate: {})
        let panel = app.overlay.panel
        defer { panel.orderOut(nil) }
        panel.setFrameOrigin(NSPoint(x: bounds.midX - panel.frame.width / 2, y: bounds.minY - panel.frame.height))
        try #require(!bounds.contains(panel.frame))

        app.showOverlay()

        #expect(bounds.contains(panel.frame))
        #expect(panel.frame.minY > bounds.minY)
        #expect(panel.isVisible)
    }

    @Test func qwenVoiceActivityDownloadsSeparatelyFromTheInstalledRecognizer() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = """
        {"qwen":[{"path":"weights","url":"https://example.com/qwen",
        "sha256":"2689367b205c16ce32ed4200942b8b8b1e262dfc70d9bc9fbc77c49699a4f1df","bytes":2}],
        "qwenVoiceActivity":[{"path":"ggml-silero-v5.1.2.bin","url":"https://example.com/vad",
        "sha256":"2689367b205c16ce32ed4200942b8b8b1e262dfc70d9bc9fbc77c49699a4f1df","bytes":2}]}
        """
        try Data(manifest.utf8).write(to: directory.appending(path: "model-downloads.json"))
        let cache = directory.appending(path: "models")
        let downloads = try #require(LocalModels(root: directory, downloadDirectory: cache).downloads)
        let installedQwen = downloads.directory(for: "qwen")
        try FileManager.default.createDirectory(at: installedQwen, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: installedQwen.appending(path: "weights"))

        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let app = VoxloomCoordinator(root: directory, defaults: defaults, activate: {},
            permissions: .init(isTrusted: { false }, microphoneAuthorization: { .authorized }),
            downloadDirectory: cache, downloadModel: { url, progress in
                #expect(url.lastPathComponent == "vad")
                #expect(downloads.isInstalled("qwen"))
                progress(1, 2)
                let file = directory.appending(path: "received")
                try Data("ok".utf8).write(to: file)
                return file
            })
        app.connectViews()
        defer { app.overlay.panel.orderOut(nil) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !downloads.isInstalled("qwenVoiceActivity") && ContinuousClock.now < deadline { await Task.yield() }
        #expect(downloads.isInstalled("qwenVoiceActivity"))
        #expect(downloads.isInstalled("qwen"))
        await app.stop()
    }

    @Test(arguments: [true, false])
    func holdingFnRequestsFirstMicrophoneAuthorization(accessibilityGranted: Bool) async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let clock = HistoricalScheduler(initialClock: Date(timeIntervalSince1970: 0))
        let capture = FlowCapture()
        let requested = AsyncStream<Void>.makeStream()
        let permissionResponse = AsyncStream<Void>.makeStream()
        var authorization = MicrophoneCapture.Authorization.notDetermined
        let app = VoxloomCoordinator(root: FileManager.default.temporaryDirectory, defaults: defaults,
            recognizer: { _ in SampleRecognizer(text: "第一段") }, capture: { capture },
            insertion: .init(foregroundTarget: { 101 }, canPost: { accessibilityGranted }, paste: { _, _ in false }),
            activate: {},
            permissions: .init(isTrusted: { accessibilityGranted }, canPostEvents: { accessibilityGranted },
                microphoneAuthorization: { authorization }, requestMicrophone: {
                    requested.continuation.yield(())
                    var response = permissionResponse.stream.makeAsyncIterator()
                    _ = await response.next()
                    authorization = .authorized
                    return true
                }), keyScheduler: clock, makeMonitor: { DictationKeyMonitor(input: $0, isTrusted: { false }) })
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        app.showSettings()
        let window = try #require(app.settingsWindow.window)
        defer {
            requested.continuation.finish()
            permissionResponse.continuation.finish()
            window.orderOut(nil)
            app.overlay.panel.orderOut(nil)
        }
        func sendFn(down: Bool) throws {
            let event = try #require(NSEvent.keyEvent(with: .flagsChanged, location: .zero,
                modifierFlags: down ? .function : [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                keyCode: UInt16(kVK_Function)))
            NSApp.sendEvent(event)
        }
        #expect(!app.overlay.enableMicrophone.isHiddenOrHasHiddenAncestor)
        try sendFn(down: true)
        let promptsForMicrophone = app.overlay.status.stringValue == "等待麦克风授权"
        #expect(promptsForMicrophone)
        #expect(app.flow.canStart)
        #expect(capture.receive == nil)
        try sendFn(down: false)
        if promptsForMicrophone {
            var requests = requested.stream.makeAsyncIterator()
            _ = await requests.next()
            permissionResponse.continuation.finish()
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while app.overlay.status.stringValue == "等待麦克风授权" && ContinuousClock.now < deadline {
                await Task.yield()
            }
            #expect(app.overlay.status.stringValue == "按住左侧声波说话")
            #expect(app.overlay.enableMicrophone.isHiddenOrHasHiddenAncestor)
            #expect(authorization == .authorized)
            #expect(app.flow.canStart)
            #expect(capture.receive == nil)
            try sendFn(down: true)
            while capture.receive == nil && ContinuousClock.now < deadline { await Task.yield() }
            try #require(capture.receive != nil)
            capture.receive?([3000, -3000])
            while app.flow.state?.live.samples.count != 2 && ContinuousClock.now < deadline { await Task.yield() }
            try sendFn(down: false)
            while !app.flow.canStart && ContinuousClock.now < deadline { await Task.yield() }
            #expect(app.flow.state?.text == "第一段")
        }
        await app.stop()
    }

    @Test func firstLaunchCanAuthorizeAccessibilityBeforeTheMicrophone() async throws {
        try await verifyFirstLaunch(authorizesAccessibility: true)
    }

    @Test func firstLaunchShowsMicrophoneAndDownloadProgressWithoutAccessibility() async throws {
        try await verifyFirstLaunch(authorizesAccessibility: false)
    }

    private func verifyFirstLaunch(authorizesAccessibility: Bool) async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = """
        {"qwen":[{"path":"weights","url":"https://example.com/required",
        "sha256":"2689367b205c16ce32ed4200942b8b8b1e262dfc70d9bc9fbc77c49699a4f1df","bytes":2}],
        "omniCorrection":[{"path":"omni","url":"https://example.com/optional",
        "sha256":"2689367b205c16ce32ed4200942b8b8b1e262dfc70d9bc9fbc77c49699a4f1df","bytes":2}]}
        """
        try Data(manifest.utf8).write(to: directory.appending(path: "model-downloads.json"))
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = AsyncStream<Void>.makeStream()
        let started = AsyncStream<Void>.makeStream()
        let optionalGate = AsyncStream<Void>.makeStream()
        let optionalStart = OptionalModelStart()
        var microphone = MicrophoneCapture.Authorization.notDetermined
        var microphoneRequests = 0
        var accessibilityGranted = false
        var accessibilityRequests = 0
        let cache = directory.appending(path: "models")
        let downloads = try #require(LocalModels(root: directory, downloadDirectory: cache).downloads)
        let capture = FlowCapture()
        let engine = PrewarmTestRecognizer()
        let app = VoxloomCoordinator(root: directory, defaults: defaults, recognizer: { _ in engine },
            capture: { capture },
            insertion: .init(foregroundTarget: { 101 }, canPost: { accessibilityGranted }, paste: { _, _ in false }),
            activate: {}, permissions: .init(isTrusted: { accessibilityGranted },
                canPostEvents: { accessibilityGranted }, requestAccessibility: { accessibilityRequests += 1 },
                microphoneAuthorization: { microphone }, requestMicrophone: {
                    microphoneRequests += 1
                    microphone = .authorized
                    return true
                }),
            downloadDirectory: cache, downloadModel: { url, progress in
                if url.lastPathComponent == "required" {
                    progress(1, 2)
                    started.continuation.yield(())
                    var permit = gate.stream.makeAsyncIterator()
                    _ = await permit.next()
                } else {
                    await optionalStart.record(asrReady: downloads.isInstalled("qwen"))
                    var permit = optionalGate.stream.makeAsyncIterator()
                    _ = await permit.next()
                }
                let file = directory.appending(path: url.lastPathComponent)
                try Data("ok".utf8).write(to: file)
                return file
            }, makeMonitor: { DictationKeyMonitor(input: $0, isTrusted: { false }) })
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer {
            gate.continuation.finish()
            started.continuation.finish()
            optionalGate.continuation.finish()
            app.settingsWindow.window?.orderOut(nil)
            app.overlay.panel.orderOut(nil)
        }
        #expect(app.overlay.panel.isVisible)
        #expect(app.settingsWindow.window?.isVisible == false)
        var transfer = started.stream.makeAsyncIterator()
        _ = await transfer.next()
        #expect(await optionalStart.asrReady == nil)
        #expect(microphoneRequests == 0)
        #expect(!app.overlay.enableAccessibility.isHiddenOrHasHiddenAncestor)
        #expect(!app.overlay.enableMicrophone.isHiddenOrHasHiddenAncestor)
        #expect(app.overlay.downloadProgress.isHiddenOrHasHiddenAncestor)
        if authorizesAccessibility {
            app.overlay.enableAccessibility.performClick(nil)
            #expect(accessibilityRequests == 1)
            accessibilityGranted = true
            app.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        }
        #expect(!app.overlay.enableMicrophone.isHiddenOrHasHiddenAncestor)
        #expect(microphoneRequests == 0)
        #expect(app.overlay.downloadProgress.isHiddenOrHasHiddenAncestor)
        app.flow.handle(.start)
        #expect(capture.receive == nil)
        #expect(await engine.prepares == 0)
        #expect(app.flow.notice?.contains("转写模型尚未就绪") == true)

        app.overlay.enableMicrophone.performClick(nil)
        let progressDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while app.overlay.downloadProgress.doubleValue != 50 && ContinuousClock.now < progressDeadline {
            await Task.yield()
        }
        #expect(microphoneRequests == 1)
        #expect(app.overlay.enableMicrophone.isHiddenOrHasHiddenAncestor)
        #expect(!app.overlay.downloadProgress.isHiddenOrHasHiddenAncestor)
        #expect(app.overlay.downloadProgress.doubleValue == 50)
        #expect(app.overlay.status.stringValue.contains("50%"))

        gate.continuation.yield(())
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await engine.prepares == 0 && ContinuousClock.now < deadline { await Task.yield() }
        #expect(await engine.prepares == 1)
        #expect(await optionalStart.asrReady == nil)
        #expect(app.overlay.downloadProgress.isHiddenOrHasHiddenAncestor)
        app.flow.handle(.start)
        while capture.receive == nil && ContinuousClock.now < deadline { await Task.yield() }
        #expect(capture.receive != nil)
        #expect(!downloads.isInstalled("omniCorrection"))
        capture.receive?([3000, -3000])
        while app.flow.state?.live.samples.count != 2 && ContinuousClock.now < deadline { await Task.yield() }
        app.flow.handle(.stop)
        while !app.flow.canStart && ContinuousClock.now < deadline { await Task.yield() }
        #expect(app.flow.state?.text == "第一段")
        #expect(app.flow.settings.correctionModel == .off)
        #expect(!downloads.isInstalled("omniCorrection"))
        #expect(await optionalStart.asrReady == nil)
        await app.stop()
    }

    @Test func launchingPreparesTheSelectedEngineWithoutStartingCapture() async throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let capture = FlowCapture()
        let engine = PrewarmTestRecognizer()
        var factoryCalls = 0
        let app = VoxloomCoordinator(root: FileManager.default.temporaryDirectory, defaults: defaults,
            recognizer: { _ in factoryCalls += 1; return engine }, capture: { capture }, activate: {},
            permissions: .init(isTrusted: { false }, canPostEvents: { false }, microphoneAuthorization: { .authorized }))
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer { app.overlay.panel.orderOut(nil) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await engine.prepares == 0 && ContinuousClock.now < deadline { await Task.yield() }
        #expect(await engine.prepares == 1)
        #expect(factoryCalls == 1)
        #expect(capture.receive == nil)
        #expect(app.flow.canStart)

        app.flow.handle(.start)
        let captureDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while capture.receive == nil && ContinuousClock.now < captureDeadline { await Task.yield() }
        #expect(capture.receive != nil)
        #expect(factoryCalls == 1)
        await app.stop()
    }

    @Test func settingsShowsABilingualSentenceToReadDuringEnrollment() throws {
        _ = NSApplication.shared
        let settings = SettingsWindow(settings: DictationSettings())
        let content = try #require(settings.window?.contentView)
        content.layoutSubtreeIfNeeded()

        func textFields(in view: NSView) -> [NSTextField] {
            view.subviews.flatMap { subview in
                if let field = subview as? NSTextField { return [field] }
                return textFields(in: subview)
            }
        }

        let example = try #require(textFields(in: content).first {
            $0.stringValue == "今天我想试试语音输入。Can you hear me clearly?"
        })
        #expect(!example.isHiddenOrHasHiddenAncestor)
        #expect(!example.bounds.isEmpty)
        #expect(content.bounds.contains(example.convert(example.bounds, to: content)))
    }

    @Test func settingsPlaysAndStopsSavedVoiceSamples() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VoiceSampleStore(directory: root.appendingPathComponent("samples"))
        let clip = try AudioClip(samples: Array(repeating: 350, count: VoiceEnrollment.minimumSamples))
        try store.write(clip, for: .normal)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let player = TestVoiceSamplePlayer()
        let app = VoxloomCoordinator(root: root, defaults: defaults, activate: {},
            voiceSampleDirectory: store.directory, voiceSamplePlayer: player)
        app.connectViews()
        defer { app.overlay.panel.orderOut(nil) }
        let window = try #require(app.settingsWindow.window)
        let content = try #require(window.contentView)
        let normal = try #require(findButton(labeled: "试听正常样本", in: content))
        let loud = try #require(findButton(labeled: "试听大声样本", in: content))
        #expect(normal.isEnabled)
        #expect(!loud.isEnabled)

        normal.performClick(nil)
        #expect(player.audio == clip)
        #expect(normal.title == "停止")
        normal.performClick(nil)
        #expect(player.audio == nil)
        #expect(normal.title == "试听")

        normal.performClick(nil)
        player.finish()
        #expect(normal.title == "试听")
        normal.performClick(nil)
        window.close()
        #expect(player.audio == nil)
        await app.stop()
    }

    @Test func isolationSwitchPersistsAndRequiresAnEnrolledVoiceWhenEnabled() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let runtime = root.appendingPathComponent("voice-isolation-runtime")
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let worker = runtime.appendingPathComponent("voice-isolation")
        try Data().write(to: worker)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: worker.path)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = VoxloomCoordinator(root: root, defaults: defaults, activate: {},
            voiceSampleDirectory: root.appendingPathComponent("samples"))
        app.connectViews()
        defer { app.overlay.panel.orderOut(nil) }

        let toggle = app.settingsWindow.voiceIsolation
        #expect(toggle.state == .off)
        #expect(!toggle.isHiddenOrHasHiddenAncestor)
        toggle.performClick(nil)
        #expect(DictationSettings(defaults: defaults).usesVoiceIsolation)
        app.flow.handle(.start)
        #expect(app.flow.notice == "先在设置里录一段你的声音")
        toggle.performClick(nil)
        #expect(!DictationSettings(defaults: defaults).usesVoiceIsolation)
        await app.stop()
    }

    @Test func heldDictationPreviewsIsolatedAudioAndInsertsOnlyTheBatchResult() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = root.appendingPathComponent("voice-isolation-runtime")
        try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
        let worker = runtime.appendingPathComponent("voice-isolation")
        try """
        #!/bin/sh
        printf '%s\\n' '{"ready":true}'
        while IFS= read -r request; do
            output=$(printf '%s' "$request" | /usr/bin/plutil -extract output raw -o - -- -) || exit 1
            if printf '%s' "$request" | /usr/bin/plutil -extract previewSession raw -o - -- - >/dev/null 2>&1; then
                /bin/cp "$(dirname "$0")/preview.wav" "$output" || exit 2
            else
                /bin/cp "$(dirname "$0")/final.wav" "$output" || exit 3
            fi
            printf '%s\\n' '{"ok":true}'
        done
        """.write(to: worker, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: worker.path)
        let raw = Array(repeating: Int16(1000), count: AudioClip.sampleRate)
        try WAVCodec.encode(AudioClip(samples: [111])).write(to: runtime.appendingPathComponent("preview.wav"))
        try WAVCodec.encode(AudioClip(samples: Array(repeating: 222, count: raw.count)))
            .write(to: runtime.appendingPathComponent("final.wav"))
        let store = VoiceSampleStore(directory: root.appendingPathComponent("samples"))
        try store.write(AudioClip(samples: raw + raw + raw), for: .normal)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = DictationSettings()
        settings.usesVoiceIsolation = true
        settings.save(to: defaults)
        let capture = FlowCapture()
        var pasted: [String] = []
        let app = VoxloomCoordinator(root: root, defaults: defaults, recognizer: { _ in IsolationTestRecognizer() },
            capture: { capture }, insertion: .init(foregroundTarget: { 101 }, canPost: { true },
                paste: { text, _ in pasted.append(text); return true }, captureFocus: { _ in { true } }),
            activate: {}, voiceSampleDirectory: store.directory)
        app.connectViews()
        defer { app.overlay.panel.orderOut(nil) }
        func waitFor(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(4))
            while !condition() && ContinuousClock.now < deadline { await Task.yield() }
            try #require(condition())
        }

        app.flow.handle(.start)
        try await waitFor { capture.receive != nil }
        capture.receive?(raw)
        try await waitFor { app.flow.state?.live.text == "预览" }
        #expect(app.flow.state?.live.phase == .recording)
        let previewWindow = try #require(app.overlay.editor.window)
        #expect(previewWindow.isVisible)
        #expect(containsLabel("预览", in: try #require(previewWindow.contentView)))
        #expect(pasted.isEmpty)
        app.flow.handle(.stop)
        try await waitFor { !pasted.isEmpty }
        #expect(pasted == ["整段定稿"])
        await app.stop()
    }

    enum EditShortcutOutcome: CaseIterable { case finishEditing, cancel }

    @Test(arguments: EditShortcutOutcome.allCases)
    func anEditRequestCanBeCompletedOrCancelledFromTheKeyboard(outcome: EditShortcutOutcome) async throws {
        _ = NSApplication.shared
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let capture = FlowCapture()
        let clock = HistoricalScheduler(initialClock: Date(timeIntervalSince1970: 0))
        var tapped: ((NSEvent) -> Bool)?
        var pasted: [String] = []
        let app = VoxloomCoordinator(root: FileManager.default.temporaryDirectory, defaults: defaults, pasteboard: board,
            recognizer: { _ in SampleRecognizer(text: "口述文字") }, capture: { capture },
            insertion: .init(foregroundTarget: { 101 }, canPost: { true },
                paste: { text, _ in pasted.append(text); return true }, captureFocus: { _ in { true } }),
            activate: {}, permissions: .init(isTrusted: { true }, canPostEvents: { true },
                microphoneAuthorization: { .authorized }), keyScheduler: clock,
            makeMonitor: { input in
                DictationKeyMonitor(input: input, isTrusted: { true }, filterGlobal: { handler, _ in
                    tapped = handler
                    return { tapped = nil }
                })
            })
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer { app.overlay.panel.orderOut(nil) }
        let deliver = try #require(tapped)
        func event(_ type: NSEvent.EventType, key: Int, flags: NSEvent.ModifierFlags = [],
                   characters: String = "", window: NSWindow? = nil) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: (window ?? app.overlay.panel).windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(key)))
        }

        #expect(!deliver(try event(.flagsChanged, key: kVK_Function, flags: .function)))
        clock.advanceTo(clock.clock.addingTimeInterval(0.2))
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while capture.receive == nil && ContinuousClock.now < deadline { await Task.yield() }
        try #require(capture.receive != nil)
        #expect(deliver(try event(.keyDown, key: kVK_ANSI_E, flags: .function)))
        #expect(app.overlay.status.stringValue == "松开 Fn 后编辑")
        #expect(app.overlay.editor.isHiddenOrHasHiddenAncestor)
        capture.receive?([3000, -3000])
        while app.flow.state?.live.samples.count != 2 && ContinuousClock.now < deadline { await Task.yield() }
        try #require(app.flow.state?.live.samples.count == 2)
        if outcome == .cancel {
            #expect(deliver(try event(.keyDown, key: kVK_Escape, flags: .function)))
            #expect(deliver(try event(.keyUp, key: kVK_Escape, flags: .function)))
        }
        #expect(!deliver(try event(.flagsChanged, key: kVK_Function)))
        #expect(deliver(try event(.keyUp, key: kVK_ANSI_E)))
        while !app.flow.canStart && ContinuousClock.now < deadline { await Task.yield() }
        try #require(app.flow.canStart)
        #expect(pasted.isEmpty)
        if outcome == .cancel {
            #expect(app.overlay.editor.isHiddenOrHasHiddenAncestor)
            #expect(app.overlay.editor.string.isEmpty)
            #expect(app.overlay.status.stringValue == "本轮已取消，松开 Fn 后可重录")
            await app.stop()
            return
        }
        #expect(!app.overlay.editor.isHiddenOrHasHiddenAncestor)
        #expect(app.overlay.editor.window?.firstResponder === app.overlay.editor)
        #expect(app.overlay.editor.string == "口述文字")

        let editor = app.overlay.editor
        editor.insertText("已修改", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        let draftWindow = try #require(editor.window)
        try #require(draftWindow.makeFirstResponder(nil))
        draftWindow.sendEvent(try event(.keyDown, key: kVK_Return, characters: "\r", window: draftWindow))
        #expect(pasted == ["已修改"])
        #expect(editor.isHiddenOrHasHiddenAncestor)
        await app.stop()
    }

    @Test(arguments: [1, 200], [false, true])
    func releasingFnInsertsTheTranscriptionThroughTheDesktopCoordinator(repetitions: Int, documentSurface: Bool) async throws {
        _ = NSApplication.shared
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        DictationSettings().save(to: defaults)
        let capture = FlowCapture()
        var input: DictationKeyInput?
        let editor = NSTextView()
        editor.string = "请替换旧词。"
        editor.setSelectedRange(NSRange(location: 3, length: 2))
        let transcript = String(repeating: "示例草稿", count: repetitions)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("用户剪贴板", forType: .string)
        let systemPaste = SystemPaste(board: board) { event, _ in
            if event.type == .keyDown { #expect(editor.readSelection(from: board, type: .string)) }
        }
        let focus = TextInputFocusFixture()
        let window = focus.element(role: kAXWindowRole)
        let textEditor = documentSurface ? focus.element(role: "AXWebArea")
            : focus.element(role: kAXGroupRole, selection: editor.selectedRange(), writable: [kAXSelectedTextAttribute])
        focus.set(kAXFocusedWindowAttribute, on: focus.app, to: window)
        focus.set(kAXFocusedUIElementAttribute, on: window, to: textEditor)
        var textInput = focus.input
        textInput.inputActivity = { [] }
        let insertion = CaretInsertion(foregroundTarget: { 101 }, canPost: { true },
            paste: systemPaste.paste, captureFocus: { _ in textInput.captureFocus(in: focus.app) },
            captureDocumentFocus: { _ in textInput.captureDocumentFocus(in: focus.app) })
        let app = VoxloomCoordinator(root: FileManager.default.temporaryDirectory, defaults: defaults,
            recognizer: { _ in SampleRecognizer(text: transcript) }, capture: { capture }, insertion: insertion,
            activate: {}, permissions: .init(isTrusted: { true }, canPostEvents: { true },
                microphoneAuthorization: { .authorized }), makeMonitor: { key in
                input = key
                return DictationKeyMonitor(input: key, isTrusted: { false })
            })
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer { app.overlay.panel.orderOut(nil) }
        let key = try #require(input)
        key.changed(down: true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while capture.receive == nil && ContinuousClock.now < deadline { await Task.yield() }
        try #require(capture.receive != nil)
        capture.receive?([3000, -3000])
        while app.flow.state?.live.samples.count != 2 && ContinuousClock.now < deadline { await Task.yield() }
        try #require(app.flow.state?.live.samples.count == 2)
        #expect(editor.string == "请替换旧词。")
        key.changed(down: false)
        while !app.flow.didSendInsertion && ContinuousClock.now < deadline { await Task.yield() }
        let fullyInserted = editor.string == "请替换\(transcript)。"
        #expect(fullyInserted)
        #expect(app.overlay.status.stringValue == "已发送插入请求")
        #expect(app.flow.canStart)
        systemPaste.restoreClipboard()
        #expect(board.string(forType: .string) == "用户剪贴板")
        await app.stop()
    }

    @Test func changingTheExperimentalModelRestoresTheQwenLanguage() throws {
        _ = NSApplication.shared
        var settings = DictationSettings()
        settings.language = .english
        let window = SettingsWindow(settings: settings, recognitionModels: [.qwen, .qwen8Bit, .fireRedAED])
        let content = try #require(window.window?.contentView)
        let recognition = try #require(findRecognitionControl(in: content))
        let action = try #require(recognition.action)
        var reported: [DictationSettings] = []
        window.onChange = { [weak window] value in
            reported.append(value)
            window?.updateRecognitionSelection(requested: value.model, active: value.model)
        }

        recognition.selectItem(withTitle: RecognitionModel.fireRedAED.title)
        recognition.sendAction(action, to: recognition.target)
        #expect(!window.language.isEnabled)
        #expect(window.language.titleOfSelectedItem == "自动")

        recognition.selectItem(withTitle: RecognitionModel.qwen8Bit.title)
        recognition.sendAction(action, to: recognition.target)
        #expect(window.language.isEnabled)
        #expect(window.language.titleOfSelectedItem == "English")
        #expect(reported.map(\.model) == [.fireRedAED, .qwen8Bit])
        #expect(reported.map(\.language) == [.english, .english])
    }

    enum DownloadChoice: CaseIterable { case keepSelected, switchBack, cancelSelected, cancelInBackground }

    @Test(arguments: DownloadChoice.allCases)
    func downloadingQwenEightBitKeepsDictationAvailableAndHonorsTheLatestSelection(choice: DownloadChoice) async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let names = ["qwen": "Qwen3-ASR-1.7B-4bit", "qwen8Bit": "Qwen3-ASR-1.7B-8bit", "whisperTurbo": "legacy"]
        let assets: [String: [[String: Any]]] = Dictionary(uniqueKeysWithValues: names.map { group, name in
            (group, [["path": "\(name)/model.safetensors", "url": "https://example.com/\(group)",
                      "sha256": "2689367b205c16ce32ed4200942b8b8b1e262dfc70d9bc9fbc77c49699a4f1df", "bytes": 2]])
        })
        try JSONSerialization.data(withJSONObject: assets).write(to: root.appending(path: "model-downloads.json"))
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let directory = root.appending(path: "models")
        let models = LocalModels(root: root, downloadDirectory: directory)
        let downloads = try #require(models.downloads)
        let fetch: ModelDownloads.Download = { url, _ in
            let path = root.appending(path: url.lastPathComponent)
            try Data("ok".utf8).write(to: path)
            return path
        }
        try await downloads.install("qwen", download: fetch)
        let transfer = AsyncStream<Void>.makeStream()
        let cancellation = DownloadCancellationProbe()
        let capture = FlowCapture()
        let recognizer = PrewarmTestRecognizer()
        let app = VoxloomCoordinator(root: root, defaults: defaults, recognizer: { _ in recognizer },
            capture: { capture }, activate: {},
            permissions: .init(isTrusted: { true }, canPostEvents: { true }, microphoneAuthorization: { .authorized }),
            downloadDirectory: directory, downloadModel: { url, progress in
                guard url.lastPathComponent == "qwen8Bit" else { throw CocoaError(.fileNoSuchFile) }
                progress(1, 2)
                for await _ in transfer.stream { break }
                if Task.isCancelled {
                    await cancellation.record()
                    throw CancellationError()
                }
                return try await fetch(url, progress)
            })
        app.connectViews()
        defer {
            transfer.continuation.finish()
            app.overlay.panel.orderOut(nil)
        }
        let content = try #require(app.settingsWindow.window?.contentView)
        let control = try #require(findRecognitionControl(in: content))
        #expect(control.itemTitles == [RecognitionModel.qwen.title, RecognitionModel.qwen8Bit.title])
        #expect(control.titleOfSelectedItem == RecognitionModel.qwen.title)
        let action = try #require(control.action)
        control.selectItem(withTitle: RecognitionModel.qwen8Bit.title)
        control.sendAction(action, to: control.target)
        #expect(DictationSettings(defaults: defaults).model == .qwen8Bit)

        let progressLabel = "\(RecognitionModel.qwen8Bit.title) 下载中 50%"
        let loadingDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !containsLabel(progressLabel, in: content) && ContinuousClock.now < loadingDeadline { await Task.yield() }
        #expect(containsLabel(progressLabel, in: content))
        #expect(!downloads.isInstalled("qwen8Bit"))
        #expect(app.flow.settings.model == .qwen)
        app.flow.handle(.start)
        let recordingDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while capture.receive == nil && ContinuousClock.now < recordingDeadline { await Task.yield() }
        #expect(capture.receive != nil)
        app.flow.handle(.stop)

        if choice == .switchBack || choice == .cancelInBackground {
            control.selectItem(withTitle: RecognitionModel.qwen.title)
            control.sendAction(action, to: control.target)
            #expect(containsLabel(progressLabel, in: content))
            #expect(DictationSettings(defaults: defaults).model == .qwen)
        }
        if choice == .cancelSelected || choice == .cancelInBackground {
            let cancel = try #require(findButton(labeled: "取消下载 \(RecognitionModel.qwen8Bit.title)", in: content))
            #expect(!cancel.isHiddenOrHasHiddenAncestor)
            #expect(cancel.title.isEmpty)
            #expect(cancel.image != nil)
            #expect(cancel.imagePosition == .imageOnly)
            #expect(cancel.toolTip == "取消下载")
            cancel.performClick(nil)
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while await !cancellation.didCancel && ContinuousClock.now < deadline { await Task.yield() }
            #expect(await cancellation.didCancel)
            #expect(app.flow.settings.model == .qwen)
            #expect(DictationSettings(defaults: defaults).model == .qwen)
            #expect(control.titleOfSelectedItem == RecognitionModel.qwen.title)
            app.settingsWindow.vocabulary.stringValue = "Voxloom"
            app.settingsWindow.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            #expect(!containsLabel(progressLabel, in: content))
            #expect(!downloads.isInstalled("qwen8Bit"))
            await app.stop()
            return
        }
        transfer.continuation.finish()
        let readyDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !downloads.isInstalled("qwen8Bit") && ContinuousClock.now < readyDeadline { await Task.yield() }
        #expect(downloads.isInstalled("qwen8Bit"))
        let expected: RecognitionModel = choice == .keepSelected ? .qwen8Bit : .qwen
        let readyLabel = "\(expected.title) 已就绪"
        while app.flow.settings.model != expected && ContinuousClock.now < readyDeadline { await Task.yield() }
        #expect(app.flow.settings.model == expected)
        #expect(containsLabel(readyLabel, in: content))

        #expect(control.titleOfSelectedItem == expected.title)
        control.selectItem(withTitle: RecognitionModel.qwen.title)
        control.sendAction(action, to: control.target)
        #expect(DictationSettings(defaults: defaults).model == .qwen)
        #expect(downloads.isInstalled("qwen"))
        await app.stop()
    }

    @Test func correctionModelDownloadsOnlyWhenCorrectionIsEnabled() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = DictationCorrectionModel.omni
        let group = try #require(model.downloadGroup)
        let engine = root.appending(path: "llama-mtmd-cli")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: engine)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: engine.path)
        let manifest = """
        {"qwen":[{"path":"weights","url":"https://example.com/required",
        "sha256":"2689367b205c16ce32ed4200942b8b8b1e262dfc70d9bc9fbc77c49699a4f1df","bytes":2}],
        "\(group)":[{"path":"optional.gguf","url":"https://example.com/optional",
        "sha256":"2689367b205c16ce32ed4200942b8b8b1e262dfc70d9bc9fbc77c49699a4f1df","bytes":2}]}
        """
        try Data(manifest.utf8).write(to: root.appending(path: "model-downloads.json"))
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let directory = root.appending(path: "models")
        let models = LocalModels(root: root, downloadDirectory: directory)
        let downloads = try #require(models.downloads)
        let requiredGate = AsyncStream<Void>.makeStream()
        let optionalGate = AsyncStream<Void>.makeStream()
        let transfer = OptionalModelStart()
        let capture = FlowCapture()
        let recognizer = PrewarmTestRecognizer()
        let app = VoxloomCoordinator(root: root, defaults: defaults, recognizer: { _ in recognizer },
            capture: { capture }, insertion: .init(foregroundTarget: { nil }, canPost: { false }, paste: { _, _ in false }),
            activate: {},
            permissions: .init(isTrusted: { true }, canPostEvents: { true }, microphoneAuthorization: { .authorized }),
            downloadDirectory: directory, downloadModel: { url, progress in
                if url.lastPathComponent == "required" {
                    await transfer.recordRequiredStart()
                    for await _ in requiredGate.stream { break }
                } else {
                    await transfer.record(asrReady: downloads.isInstalled("qwen"))
                    progress(1, 2)
                    for await _ in optionalGate.stream { break }
                }
                let file = root.appending(path: url.lastPathComponent)
                try Data("ok".utf8).write(to: file)
                return file
            })
        app.connectViews()
        defer {
            requiredGate.continuation.finish()
            optionalGate.continuation.finish()
            app.overlay.panel.orderOut(nil)
        }
        let content = try #require(app.settingsWindow.window?.contentView)
        #if DEBUG
        #expect(findButton(labeled: "查看纠错模型上下文", in: content)?.isHiddenOrHasHiddenAncestor != false)
        #endif
        #expect(!containsLabel("\(model.title) 等待下载", in: content))
        let startupDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await !transfer.requiredStarted && ContinuousClock.now < startupDeadline { await Task.yield() }
        try #require(await transfer.requiredStarted)
        #expect(await transfer.asrReady == nil)
        requiredGate.continuation.finish()

        let readyDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await recognizer.prepares == 0 && ContinuousClock.now < readyDeadline { await Task.yield() }
        try #require(await recognizer.prepares > 0)
        #expect(await transfer.asrReady == nil)
        #expect(!containsLabel("\(model.title) 下载中，请稍候", in: content))
        #expect(!containsLabel("\(model.title) 下载中 50%", in: content))

        let correction = app.settingsWindow.correction
        try #require(correction.itemTitles.contains(model.title))
        correction.selectItem(withTitle: model.title)
        let correctionAction = try #require(correction.action)
        correction.sendAction(correctionAction, to: correction.target)

        let optionalDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !containsLabel("\(model.title) 下载中 50%", in: content) && ContinuousClock.now < optionalDeadline {
            await Task.yield()
        }
        #expect(containsLabel("\(model.title) 下载中 50%", in: content))
        #expect(await transfer.asrReady == true)
        #expect(!downloads.isInstalled(group))
        app.flow.handle(.start)
        let recordDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while capture.receive == nil && ContinuousClock.now < recordDeadline { await Task.yield() }
        try #require(capture.receive != nil)
        capture.receive?([3000, -3000])
        while app.flow.state?.live.samples.count != 2 && ContinuousClock.now < recordDeadline { await Task.yield() }
        app.flow.handle(.stop)
        while !app.flow.canStart && ContinuousClock.now < recordDeadline { await Task.yield() }
        #expect(app.flow.state?.text == "第一段")
        #expect(!downloads.isInstalled(group))

        optionalGate.continuation.finish()
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !containsLabel("\(model.title) 已就绪", in: content) && ContinuousClock.now < deadline { await Task.yield() }

        let saved = DictationSettings(defaults: defaults)
        #expect(saved.correctionModel == model)
        #expect(downloads.isInstalled(group))
        #expect(containsLabel("\(model.title) 已就绪", in: content))
        #if DEBUG
        if model == .omni {
            let contextButton = try #require(findButton(labeled: "查看纠错模型上下文", in: content))
            #expect(!contextButton.isHiddenOrHasHiddenAncestor)
            contextButton.performClick(nil)
            let contextWindow = NSApp.windows.first { $0.title == "最近一次 Omni 上下文" && $0.isVisible }
            #expect(contextWindow != nil)
            if let contextWindow {
                let scroll = contextWindow.contentView as? NSScrollView
                let output = scroll?.documentView as? NSTextView
                #expect(output?.string.contains("提交一次 Omni 复核后") == true)
                contextWindow.orderOut(nil)
            }
        }
        #endif
        correction.selectItem(withTitle: DictationCorrectionModel.off.title)
        correction.sendAction(correctionAction, to: correction.target)
        #if DEBUG
        #expect(findButton(labeled: "查看纠错模型上下文", in: content)?.isHiddenOrHasHiddenAncestor != false)
        #endif
        app.settingsWindow.automaticVocabulary.performClick(nil)
        #if DEBUG
        #expect(findButton(labeled: "查看纠错模型上下文", in: content)?.isHiddenOrHasHiddenAncestor != false)
        #endif
        await app.stop()
    }

    @Test func openingTheAppShowsModelSettingsAndOneAccessibilityAction() async throws {
        _ = NSApplication.shared
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var accessibilityRequests = 0
        var postingRequests = 0
        var trusted = false
        var postingAllowed = false
        var quit = false
        let permissions = DictationPermissions(isTrusted: { trusted }, canPostEvents: { postingAllowed },
            requestAccessibility: { accessibilityRequests += 1 }, requestPostEvents: { postingRequests += 1 },
            microphoneAuthorization: { .authorized })
        let app = VoxloomCoordinator(root: FileManager.default.temporaryDirectory, defaults: defaults, activate: {},
            permissions: permissions,
            makeMonitor: { DictationKeyMonitor(input: $0, isTrusted: permissions.isTrusted, observeGlobal: { _ in {} }) },
            replyToQuit: { quit = $0 })
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        #expect(app.overlay.panel.isVisible)
        #expect(app.overlay.status.stringValue == "按住左侧声波说话")
        #expect(app.overlay.editor.isHiddenOrHasHiddenAncestor)
        let overlayContent = try #require(app.overlay.panel.contentView)
        let enableAccessibility = try #require(findButton(labeled: "启用辅助功能", in: overlayContent))
        #expect(!enableAccessibility.isHiddenOrHasHiddenAncestor)
        enableAccessibility.performClick(nil)
        #expect(accessibilityRequests == 1)
        #expect(postingRequests == 0)
        let workspace = NSWorkspace.shared.notificationCenter
        app.overlay.settings.performClick(nil)
        #expect(app.settingsWindow.window?.isVisible == true)
        let settingsContent = try #require(app.settingsWindow.window?.contentView)
        #expect(findButton(labeled: "启用全局快捷键", in: settingsContent) == nil)
        #expect(findButton(labeled: "允许跨应用插入", in: settingsContent) == nil)
        #expect(containsLabel(RecognitionModel.qwen.title, in: settingsContent))
        let terms = "飞书文档，Core Audio, Voxloom"
        app.settingsWindow.vocabulary.stringValue = terms
        app.settingsWindow.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        #expect(DictationSettings(defaults: defaults).vocabulary == terms)
        #expect(containsLabel("多个词汇用中文或英文逗号分隔，词组内保留空格。", in: settingsContent))
        let permissionPrompt = "在系统设置的「辅助功能」中允许 \(VoxloomIdentity.displayName())"
        #expect(containsLabel(permissionPrompt, in: settingsContent))
        let settingsAction = try #require(findButton(labeled: "启用辅助功能", in: settingsContent))
        settingsAction.performClick(nil)
        #expect(accessibilityRequests == 2)
        #expect(postingRequests == 0)
        trusted = true
        postingAllowed = true
        workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared)
        #expect(enableAccessibility.isHiddenOrHasHiddenAncestor)
        #expect(settingsAction.isHiddenOrHasHiddenAncestor)
        #expect(!settingsAction.isEnabled)
        #expect(!containsLabel(permissionPrompt, in: settingsContent))
        #expect(containsLabel("全局快捷键和自动插入已启用", in: settingsContent))
        #expect(app.overlay.status.stringValue == "按住声波或 Fn 说话")
        #expect(app.applicationShouldTerminate(NSApp) == .terminateLater)
        let end = ContinuousClock.now.advanced(by: .seconds(1))
        while !quit && ContinuousClock.now < end { await Task.yield() }
        #expect(quit)
        app.settingsWindow.window?.orderOut(nil)
        app.overlay.panel.orderOut(nil)
    }

    @Test func packagedAppOpensTheAccessibilityDragGuideAndRefreshesTrustOnReturn() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let bundle = root.appending(path: "Voxloom.app")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var trusted = false
        var systemSettingsOpens = 0
        var systemPrompts = 0
        let permissions = DictationPermissions(isTrusted: { trusted }, canPostEvents: { trusted },
            requestAccessibility: { systemPrompts += 1 }, microphoneAuthorization: { .authorized },
            applicationBundleURL: bundle, openAccessibilitySettings: { systemSettingsOpens += 1 })
        let app = VoxloomCoordinator(root: root, activate: {}, permissions: permissions)
        app.connectViews()
        defer {
            app.settingsWindow.window?.orderOut(nil)
            app.overlay.panel.orderOut(nil)
        }

        app.overlay.enableAccessibility.performClick(nil)

        #expect(systemSettingsOpens == 0)
        #expect(systemPrompts == 0)
        let guide = try #require(NSApp.windows.first { $0.title == "辅助功能授权" && $0.isVisible })
        let content = try #require(guide.contentView)
        try #require(findButton(labeled: "打开系统设置", in: content)).performClick(nil)
        #expect(systemSettingsOpens == 1)

        trusted = true
        app.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        #expect(!guide.isVisible)
        #expect(app.overlay.enableAccessibility.isHiddenOrHasHiddenAncestor)
        #expect(!app.settingsWindow.enableAccessibility.isEnabled)
        await app.stop()
    }

    @Test func accessibilityGuideRevealsTheRunningAppAndCanBeReopenedFromSettings() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let bundle = root.appending(path: "Voxloom.app")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var revealed: [URL] = []
        var settingsOpens = 0
        let app = VoxloomCoordinator(root: root, activate: {}, permissions: .init(isTrusted: { false },
            microphoneAuthorization: { .authorized }, applicationBundleURL: bundle,
            openAccessibilitySettings: { settingsOpens += 1 }, revealAccessibilityApplication: { revealed.append($0) }))
        app.connectViews()
        defer {
            app.settingsWindow.window?.orderOut(nil)
            app.overlay.panel.orderOut(nil)
        }

        app.overlay.enableAccessibility.performClick(nil)
        let guide = try #require(NSApp.windows.first { $0.title == "辅助功能授权" && $0.isVisible })
        defer { guide.orderOut(nil) }
        let content = try #require(guide.contentView)
        let settingsButton = try #require(findButton(labeled: "打开系统设置", in: content))
        #expect(sequence(first: settingsButton as NSView, next: { $0.superview }).contains { $0 is AccessibilityAppDragView })
        #expect(findButton(labeled: "已开启麦克风", in: content)?.isEnabled == false)
        settingsButton.performClick(nil)
        #expect(settingsOpens == 1)
        try #require(findButton(labeled: "在 Finder 中显示", in: content)).performClick(nil)
        #expect(revealed == [bundle])
        guide.performClose(nil)
        #expect(!guide.isVisible)
        #expect(!app.overlay.enableAccessibility.isHiddenOrHasHiddenAncestor)

        app.showSettings()
        app.settingsWindow.enableAccessibility.performClick(nil)
        #expect(guide.isVisible)
        #expect(settingsOpens == 1)
        await app.stop()
    }

    @Test func permissionGuideRefreshesWhileSystemSettingsIsOpen() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let bundle = root.appending(path: "Voxloom.app")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = HistoricalScheduler(initialClock: Date(timeIntervalSince1970: 0))
        var accessibility = false
        var microphone: MicrophoneCapture.Authorization = .notDetermined
        var microphoneRequests = 0
        let permissions = DictationPermissions(isTrusted: { accessibility }, canPostEvents: { accessibility },
            microphoneAuthorization: { microphone }, requestMicrophone: { microphoneRequests += 1; return true },
            applicationBundleURL: bundle, openAccessibilitySettings: {})
        let app = VoxloomCoordinator(root: root, activate: {}, permissions: permissions, keyScheduler: clock)
        app.connectViews()
        defer { app.overlay.panel.orderOut(nil) }
        app.overlay.enableAccessibility.performClick(nil)
        let guide = try #require(NSApp.windows.first { $0.title == "辅助功能授权" && $0.isVisible })
        defer { guide.orderOut(nil) }
        let content = try #require(guide.contentView)
        let microphoneButton = try #require(findButton(labeled: "授权麦克风", in: content))
        #expect(microphoneButton.isEnabled)

        accessibility = true
        clock.advanceTo(clock.clock.addingTimeInterval(0.6))
        #expect(guide.isVisible)
        #expect(findButton(labeled: "已开启辅助功能", in: content)?.isEnabled == false)
        #expect(microphoneButton.isEnabled)
        #expect(microphoneRequests == 0)

        microphone = .authorized
        clock.advanceTo(clock.clock.addingTimeInterval(0.6))
        #expect(!guide.isVisible)
        await app.stop()
    }

    @Test func microphoneCanBeAuthorizedBeforeAccessibility() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let bundle = root.appending(path: "Voxloom.app")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var microphone: MicrophoneCapture.Authorization = .notDetermined
        var trusted = false
        let permissions = DictationPermissions(isTrusted: { trusted }, canPostEvents: { trusted },
            microphoneAuthorization: { microphone }, requestMicrophone: { microphone = .authorized; return true },
            applicationBundleURL: bundle, openAccessibilitySettings: {})
        let app = VoxloomCoordinator(root: root, activate: {}, permissions: permissions)
        app.connectViews()
        defer { app.overlay.panel.orderOut(nil) }
        app.overlay.enableAccessibility.performClick(nil)
        let guide = try #require(NSApp.windows.first { $0.title == "辅助功能授权" && $0.isVisible })
        defer { guide.orderOut(nil) }
        let content = try #require(guide.contentView)
        let microphoneButton = try #require(findButton(labeled: "授权麦克风", in: content))
        try #require(microphoneButton.isEnabled)
        microphoneButton.performClick(nil)

        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while microphone != .authorized && ContinuousClock.now < deadline { await Task.yield() }
        #expect(microphone == .authorized)
        app.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        #expect(guide.isVisible)
        #expect(findButton(labeled: "已开启麦克风", in: content)?.isEnabled == false)
        #expect(findButton(labeled: "打开系统设置", in: content)?.isEnabled == true)

        trusted = true
        app.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        #expect(!guide.isVisible)
        await app.stop()
    }

    @Test func permissionGuideExplainsHowToReplaceAnOldAccessibilityEntry() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let application = root.appending(path: "Voxloom Preview.app")
        let contents = application.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let info = ["CFBundleIdentifier": "dev.voxloom.test.permission-name", "CFBundlePackageType": "APPL",
                    "CFBundleDisplayName": "小声哔哔 Debug"]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appending(path: "Info.plist"))
        let guide = AccessibilityGuide(application: application)
        let content = try #require(guide.window?.contentView)
        let message = "在辅助功能列表选中「小声哔哔」，点「−」，再拖入当前卡片并打开开关。"
        let recovery = try #require(findButton(labeled: "拖入没反应？", in: content))
        #expect(containsLabel("开启 小声哔哔 听写", in: content))
        #expect(!containsLabel(message, in: content))

        recovery.performClick(nil)
        #expect(containsLabel(message, in: content))
        guide.update(accessibilityGranted: false, microphone: .authorized, requestingMicrophone: false)
        #expect(containsLabel(message, in: content))

        guide.update(accessibilityGranted: true, microphone: .authorized, requestingMicrophone: false)
        #expect(!containsLabel(message, in: content))
    }
}

@MainActor struct VoxloomDraftApplicationTests {
    @Test(arguments: [true, false])
    func enterInTheOriginalAppRetriesASavedCollapsedDraftOnlyOnce(hasAccessibleField: Bool) async throws {
        _ = NSApplication.shared
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let capture = FlowCapture()
        var tapped: ((NSEvent) -> Bool)?
        var pasted: [String] = []
        let app = VoxloomCoordinator(root: FileManager.default.temporaryDirectory, defaults: defaults,
            recognizer: { _ in SampleRecognizer() }, capture: { capture },
            insertion: .init(foregroundTarget: { 101 }, canPost: { true }, paste: { text, _ in
                pasted.append(text)
                return !hasAccessibleField || pasted.count > 1
            }, captureFocus: { _ in hasAccessibleField ? { true } : nil }, captureWindowFocus: { _ in { true } }),
            activate: {}, permissions: .init(isTrusted: { true }, canPostEvents: { true }, microphoneAuthorization: { .authorized }),
            makeMonitor: { input in
                DictationKeyMonitor(input: input, isTrusted: { true }, filterGlobal: { handler, _ in
                    tapped = handler
                    return { tapped = nil }
                })
            })
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        defer { app.overlay.panel.orderOut(nil) }
        let deliver = try #require(tapped)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        app.flow.handle(.start)
        while capture.receive == nil && ContinuousClock.now < deadline { await Task.yield() }
        let receive = try #require(capture.receive)
        receive([3000, -3000])
        while app.flow.state?.live.samples.count != 2 && ContinuousClock.now < deadline { await Task.yield() }
        try #require(app.flow.state?.live.samples.count == 2)
        app.flow.handle(.stop)
        while !app.flow.canStart && ContinuousClock.now < deadline { await Task.yield() }
        try #require(app.flow.canStart && app.flow.canInsert)
        #expect(app.flow.notice == (hasAccessibleField ? InsertionError.unavailable : .noFocusedInput).localizedDescription)
        let automaticAttempts = hasAccessibleField ? ["示例草稿"] : []
        #expect(pasted == automaticAttempts)
        #expect(app.overlay.editor.isHiddenOrHasHiddenAncestor)

        func enter(_ type: NSEvent.EventType, repeated: Bool = false) throws -> NSEvent {
            let key = hasAccessibleField ? kVK_Return : kVK_ANSI_KeypadEnter
            return try #require(NSEvent.keyEvent(with: type, location: .zero,
                modifierFlags: hasAccessibleField ? [] : .numericPad, timestamp: 0,
                windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: repeated, keyCode: UInt16(key)))
        }
        #expect(deliver(try enter(.keyDown)))
        #expect(deliver(try enter(.keyDown, repeated: true)))
        #expect(deliver(try enter(.keyUp)))
        #expect(!deliver(try enter(.keyDown)))
        #expect(pasted == automaticAttempts + ["示例草稿"])
        #expect(app.flow.didSendInsertion)
        await app.stop()
    }

    @Test func aRecordingCanBeEditedCopiedAndClearedInTheOverlay() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        let capture = FlowCapture()
        let app = VoxloomCoordinator(root: root, defaults: defaults, pasteboard: board,
                                     recognizer: { _ in SampleRecognizer() }, capture: { capture },
                                     insertion: .init(foregroundTarget: { 101 }, canPost: { false }, paste: { _, _ in false }),
                                     activate: {},
                                     permissions: .init(isTrusted: { false }, microphoneAuthorization: { .authorized }))
        app.connectViews()
        app.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        app.applicationDidResignActive(Notification(name: NSApplication.didResignActiveNotification))
        #expect(app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
        func recordDraft() async throws {
            app.flow.handle(.start)
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while capture.receive == nil && ContinuousClock.now < deadline { await Task.yield() }
            let receive = try #require(capture.receive)
            receive([3000, -3000])
            while app.flow.state?.live.samples.count != 2 && ContinuousClock.now < deadline { await Task.yield() }
            try #require(app.flow.state?.live.samples.count == 2)
            app.flow.handle(.interrupted)
            while !app.flow.canInsert && ContinuousClock.now < deadline { await Task.yield() }
            try #require(app.flow.canInsert)
        }

        try await recordDraft()
        #expect(app.overlay.editor.string == "示例草稿")
        #expect(app.overlay.editor.isEditable)
        let editorWindow = try #require(app.overlay.editor.window)
        let editorContent = try #require(editorWindow.contentView)
        try #require(findButton(labeled: "展开草稿", in: editorContent)).performClick(nil)
        try #require(findButton(labeled: "收起草稿", in: editorContent)).performClick(nil)
        #expect(app.overlay.status.stringValue == "草稿已就绪")
        #expect(app.overlay.editor.isHiddenOrHasHiddenAncestor)
        let insert = try #require(findButton(labeled: "插入", in: editorContent))
        #expect(!insert.isHiddenOrHasHiddenAncestor)
        insert.performClick(nil)
        #expect(app.overlay.status.stringValue == "请为 Voxloom 启用辅助功能，草稿已保留。")
        try #require(findButton(labeled: "展开草稿", in: editorContent)).performClick(nil)
        #expect(app.overlay.editor.string == "示例草稿")
        #expect(editorWindow.firstResponder === app.overlay.editor)
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: editorWindow.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: UInt16(kVK_Return)))
        app.overlay.editor.keyDown(with: enter)
        #expect(app.overlay.status.stringValue == "请为 Voxloom 启用辅助功能，草稿已保留。")
        #expect(app.flow.state?.text == "示例草稿")
        app.overlay.editor.string = "编辑后的草稿"
        app.overlay.textDidChange(Notification(name: NSText.didChangeNotification))
        #expect(app.flow.state?.text == "编辑后的草稿")
        #expect(app.flow.canStart)
        app.overlay.copy.performClick(nil)
        #expect(board.string(forType: .string) == "编辑后的草稿")
        func escapeEvent(_ modifiers: NSEvent.ModifierFlags = [], repeated: Bool = false) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: 0, windowNumber: editorWindow.windowNumber, context: nil,
                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: repeated,
                keyCode: UInt16(kVK_Escape)))
        }
        let fnEscape = try escapeEvent(.function)
        let repeatedEscape = try escapeEvent(repeated: true)
        #expect(!app.overlay.editor.handleDraftShortcut(fnEscape))
        #expect(!app.overlay.editor.handleDraftShortcut(repeatedEscape))
        #expect(app.flow.state?.text == "编辑后的草稿")
        app.overlay.editor.keyDown(with: try escapeEvent())
        #expect(app.overlay.editor.string.isEmpty)
        #expect(app.flow.state?.text == "")
        #expect(editorWindow.isVisible)
        try await recordDraft()
        #expect(app.overlay.editor.string == "示例草稿")
        app.overlay.clear.performClick(nil)
        #expect(app.overlay.editor.string.isEmpty)
        let rootView = try #require(app.overlay.panel.contentView)
        let hide = try #require(findButton(labeled: "隐藏悬浮窗口", in: rootView))
        hide.performClick(nil)
        #expect(!app.overlay.panel.isVisible)
        #expect(!editorWindow.isVisible)
        #expect(app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
        #expect(app.overlay.panel.isVisible)
        #expect(editorWindow.isVisible)
        await app.stop()
        app.overlay.panel.orderOut(nil)
    }

}

@MainActor private final class ShortcutCaptureTestWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

@MainActor private func mouseEvent(_ type: NSEvent.EventType, in window: NSWindow, at point: NSPoint,
                                   time: TimeInterval) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: time,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
        pressure: type == .leftMouseUp ? 0 : 1))
}

@MainActor private func findButton(labeled label: String, in view: NSView) -> NSButton? {
    if let button = view as? NSButton, button.accessibilityLabel() == label || button.title == label { return button }
    return view.subviews.lazy.compactMap { findButton(labeled: label, in: $0) }.first
}

@MainActor private func containsLabel(_ value: String, in view: NSView) -> Bool {
    guard !view.isHidden else { return false }
    if let label = view as? NSTextField, label.stringValue == value { return true }
    return view.subviews.contains { containsLabel(value, in: $0) }
}

private struct SampleRecognizer: SpeechRecognizer {
    var text = "示例草稿"

    func transcribe(_ audio: AudioClip, options: RecognitionOptions) async throws -> Transcript {
        .init(text: text)
    }
}

private struct IsolationTestRecognizer: SpeechRecognizer {
    func transcribe(_ audio: AudioClip, options: RecognitionOptions) async throws -> Transcript {
        .init(text: audio.samples.first == 111 ? "预览" : "整段定稿")
    }
}

private actor PrewarmTestRecognizer: SpeechRecognizer {
    private(set) var prepares = 0
    func prepare() async { prepares += 1 }
    func transcribe(_ audio: AudioClip, options: RecognitionOptions) async throws -> Transcript {
        .init(text: "第一段")
    }
}

private actor OptionalModelStart {
    private(set) var requiredStarted = false
    private(set) var asrReady: Bool?
    func recordRequiredStart() { requiredStarted = true }
    func record(asrReady: Bool) { self.asrReady = asrReady }
}


@MainActor private func findRecognitionControl(in view: NSView) -> NSPopUpButton? {
    if let popup = view as? NSPopUpButton, popup.accessibilityLabel() == "转写模型" { return popup }
    return view.subviews.lazy.compactMap { findRecognitionControl(in: $0) }.first
}

private actor DownloadCancellationProbe {
    private(set) var didCancel = false
    func record() { didCancel = true }
}

import Foundation
import ApplicationServices
import AppKit
import SpeechInput

struct SystemTextInput {
    struct AttributeRead {
        let status: AXError
        let value: CFTypeRef?

        var failureLabel: String {
            switch status {
            case .success: value == nil ? "无返回值" : "类型不符"
            case .attributeUnsupported, .parameterizedAttributeUnsupported, .notImplemented: "不支持"
            case .noValue: "无值"
            case .cannotComplete: "调用未完成（可能超时）"
            case .invalidUIElement: "元素已失效"
            case .apiDisabled: "辅助功能未启用"
            default: "AX 错误 \(status.rawValue)"
            }
        }
    }

    var readAttribute: (String, AXUIElement) -> AttributeRead = systemReadAttribute
    var isSettable: (String, AXUIElement) -> Bool = attributeIsSettable
    var readTextRange: (NSRange, AXUIElement) -> AttributeRead = systemReadTextRange
    var contextChildren: (AXUIElement) -> [AXUIElement] = readContextChildren
    var inputActivity: () -> [UInt32] = readInputActivity

    private struct FocusedInput {
        let element: AXUIElement
        let role: String
        let selection: NSRange?
    }

    private enum Focus {
        case text(FocusedInput)
        case document(AXUIElement)
    }

    private static let documentRoles = ["AXWebArea", kAXLayoutAreaRole]
    // Full snapshots locate the paste. Only the confirmed insertion is sent to vocabulary learning.
    private static let learningSnapshotByteLimit = 32 * 1024
    private static let learningTextRangeLimit = 16 * 1024

    struct FieldIdentity {
        let identifier: String
        let scope: AXUIElement
        let role: String

        func matches(_ candidate: FieldIdentity?) -> Bool {
            guard let candidate, identifier == candidate.identifier, role == candidate.role else { return false }
            return CFEqual(scope, candidate.scope)
        }
    }

    static func captureFocus(_ pid: pid_t) -> (() -> Bool)? {
        let app = application(pid)
        return SystemTextInput().captureFocus(in: app)
    }

    static func captureDocumentFocus(_ pid: pid_t) -> DocumentInsertionFocus? {
        SystemTextInput().captureDocumentFocus(in: application(pid))
    }

    static func captureWindowFocus(_ pid: pid_t) -> (() -> Bool)? {
        SystemTextInput().captureWindowFocus(in: application(pid))
    }

    @MainActor static func captureLearningField(_ pid: pid_t) -> VocabularyFieldAccess? {
        let bundleIdentifier = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        return SystemTextInput().learningField(in: application(pid), bundleIdentifier: bundleIdentifier,
                                               isFrontmost: { SystemPaste.foregroundTarget() == pid })
    }

    #if DEBUG
    @MainActor static func observeFocusedField(_ pid: pid_t, changed: @escaping () -> Void) -> (() -> Void) {
        let app = application(pid)
        let reader = SystemTextInput()
        let bundleIdentifier = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        let observation = FocusedTextObservation(pid: pid, application: app, focusedElement: {
            guard let input = reader.focusedReadbackInput(in: app, bundleIdentifier: bundleIdentifier),
                  !Self.isTerminalScreen(input, bundleIdentifier: bundleIdentifier) else { return nil }
            return input.element
        }, onChange: changed)
        return { observation.stop() }
    }
    #endif

    @MainActor func learningField(in app: AXUIElement, bundleIdentifier: String? = nil,
                                  isFrontmost: @escaping () -> Bool) -> VocabularyFieldAccess? {
        guard isFrontmost(), let original = focusedReadbackInput(in: app, bundleIdentifier: bundleIdentifier) else { return nil }
        let identity = fieldIdentity(original)
        let id = UUID()
        var lastReadElement = original.element

        func readSnapshot(_ input: FocusedInput) -> VocabularyFieldAccess.Read {
            guard !Self.isTerminalScreen(input, bundleIdentifier: bundleIdentifier) else {
                return .failure(.init(detail: "终端屏幕含命令和输出，辅助功能未提供独立的命令输入区"))
            }
            return editableText(of: input).map { DictationInputSnapshot(field: id, text: $0, selection: input.selection) }
        }

        return VocabularyFieldAccess(isFrontmost: isFrontmost) {
            guard isFrontmost() else { return .failure(.init(detail: "前台 App 已变化")) }
            guard let current = focusedReadbackInput(in: app, bundleIdentifier: bundleIdentifier) else {
                return .failure(.init(detail: "无法重新定位聚焦的编辑区"))
            }
            guard CFEqual(original.element, current.element) || identity?.matches(fieldIdentity(current)) == true else {
                return .failure(.init(detail: "聚焦的编辑区已变化"))
            }
            let snapshot = readSnapshot(current)
            guard isFrontmost() else { return .failure(.init(detail: "前台 App 已变化")) }
            if case .success = snapshot { lastReadElement = current.element }
            return snapshot
        } snapshotAfterSwitch: {
            // Focus can already point to a different editor when the activation notification arrives.
            let element = lastReadElement
            guard let role = attribute(kAXRoleAttribute, element) as? String, role == original.role,
                  attribute(kAXSubroleAttribute, element) as? String != kAXSecureTextFieldSubrole,
                  attribute(kAXIsEditableAttribute, element) as? Bool != false,
                  let input = textInput(element, role: role) else {
                return .failure(.init(detail: "切换 App 后原编辑区已不可读取"))
            }
            return readSnapshot(input)
        }
    }

    private static func isTerminalScreen(_ input: FocusedInput, bundleIdentifier: String?) -> Bool {
        bundleIdentifier == "com.apple.Terminal" && input.role == kAXTextAreaRole
    }

    private func focusedReadbackInput(in app: AXUIElement, bundleIdentifier: String?) -> FocusedInput? {
        guard let reported = focusedTextInput(in: app) else { return nil }
        guard reported.role == kAXTextAreaRole,
              !Self.isTerminalScreen(reported, bundleIdentifier: bundleIdentifier) else { return reported }

        // Some rich editors report a containing text area without an AXFocusedUIElement link to its editor.
        let maxNodes = 12
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(40))
        let children = contextChildren(reported.element)
        guard children.count <= maxNodes else { return reported }
        var candidates = children.map { (element: $0, canDescend: true) }
        var next = 0
        var match: FocusedInput?
        while next < candidates.count, ContinuousClock.now < deadline {
            let (element, canDescend) = candidates[next]
            next += 1
            guard !CFEqual(element, reported.element),
                  let role = attribute(kAXRoleAttribute, element) as? String else { continue }
            if attribute(kAXFocusedAttribute, element) as? Bool == true {
                guard (attribute(kAXSubroleAttribute, element) as? String) != kAXSecureTextFieldSubrole else { return nil }
                if attribute(kAXIsEditableAttribute, element) as? Bool != false,
                   let input = textInput(element, role: role) {
                    if let match, !CFEqual(match.element, element) { return nil }
                    match = input
                }
            }
            if canDescend, role == kAXGroupRole || role == kAXScrollAreaRole || Self.documentRoles.contains(role) {
                let nested = contextChildren(element)
                guard nested.count <= maxNodes - candidates.count else { return match == nil ? reported : nil }
                candidates.append(contentsOf: nested.map { (element: $0, canDescend: false) })
            }
        }
        guard next == candidates.count else { return match == nil ? reported : nil }
        return match ?? reported
    }

    private func editableText(of input: FocusedInput) -> Result<String, VocabularyFieldAccess.ReadFailure> {
        let element = input.element
        let value = readAttribute(kAXValueAttribute, element)
        let direct = Self.plainText(value.value)
        let count = readAttribute(kAXNumberOfCharactersAttribute, element)
        let declaredLength = (count.value as? NSNumber)?.intValue
        if let direct, declaredLength == nil || declaredLength == direct.utf16.count {
            return Self.checkedText(direct, input: input, count: count)
        }
        let valueFailure = direct.map { "AXValue：\($0.utf8.count) 字节，与控件报告长度不一致" }
            ?? "AXValue：\(value.failureLabel)"
        guard let length = declaredLength else {
            return .failure(.init(detail: "\(valueFailure)\nAXNumberOfCharacters：\(count.failureLabel)"))
        }
        guard (0...Self.learningTextRangeLimit).contains(length) else {
            return .failure(.init(detail: "\(valueFailure)\nAXNumberOfCharacters：超出可取样范围"))
        }
        if length == 0, direct == nil || input.selection == NSRange(location: 0, length: 0) { return .success("") }
        let range = readTextRange(NSRange(location: 0, length: length), element)
        guard let text = Self.plainText(range.value) else {
            return .failure(.init(detail: "\(valueFailure)\nAXStringForRange / AXAttributedStringForRange：\(range.failureLabel)"))
        }
        if direct != nil, text.utf16.count != length || input.selection.map({ NSMaxRange($0) > length }) == true {
            return .failure(.init(detail: "\(valueFailure)\n文本范围与控件报告的长度或选区不一致"))
        }
        return Self.checkedText(text, input: input, count: count)
    }

    private static func checkedText(_ text: String, input: FocusedInput,
                                    count: AttributeRead) -> Result<String, VocabularyFieldAccess.ReadFailure> {
        let byteCount = text.utf8.count
        guard byteCount <= learningSnapshotByteLimit else {
            let length = (count.value as? NSNumber)?.stringValue ?? count.failureLabel
            let selection = input.selection.map(NSStringFromRange) ?? "未提供"
            return .failure(.init(detail: """
                编辑区文本超出可取样大小
                AXRole：\(input.role)
                UTF-8：\(byteCount) 字节
                AXNumberOfCharacters：\(length)
                AXSelectedTextRange：\(selection)
                """))
        }
        return .success(text)
    }

    private static func plainText(_ value: CFTypeRef?) -> String? {
        (value as? String) ?? (value as? NSAttributedString)?.string
    }

    static func applicationInfo(_ pid: pid_t) -> DictationApplication? {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return nil }
        let name = app.localizedName
        let identifier = app.bundleIdentifier
        guard name != nil || identifier != nil else { return nil }
        return DictationApplication(name: name, bundleIdentifier: identifier)
    }

    static func readContextText(_ pid: pid_t) async -> String {
        let read = Task.detached(priority: .userInitiated) {
            SystemTextInput().contextText(in: application(pid))
        }
        return await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
    }

    func contextText(in app: AXUIElement) -> String {
        guard !Task.isCancelled, let window = related(kAXFocusedWindowAttribute, to: app) else { return "" }
        let focused = related(kAXFocusedUIElementAttribute, to: app)
        let reader = WindowAccessibilitySnapshot(attribute: attribute, children: contextChildren, textForRange: textForRange)
        let text = reader.read(window: window, focused: focused)
        guard !Task.isCancelled, let currentWindow = related(kAXFocusedWindowAttribute, to: app),
              CFEqual(currentWindow, window) else { return "" }
        let currentFocus = related(kAXFocusedUIElementAttribute, to: app)
        guard focused == currentFocus else { return "" }
        return text
    }

    func captureFocus(in app: AXUIElement) -> (() -> Bool)? {
        guard let original = focusedTextInput(in: app) else { return nil }
        let identity = fieldIdentity(original)
        return {
            guard let current = focusedTextInput(in: app) else { return false }
            guard CFEqual(original.element, current.element) || identity?.matches(fieldIdentity(current)) == true
            else { return false }
            return Self.acceptsSelection(current.selection, original: original.selection)
        }
    }

    func captureWindowFocus(in app: AXUIElement) -> (() -> Bool)? {
        guard let original = related(kAXFocusedWindowAttribute, to: app) else { return nil }
        return {
            guard let current = related(kAXFocusedWindowAttribute, to: app) else { return false }
            return CFEqual(original, current)
        }
    }

    func captureDocumentFocus(in app: AXUIElement) -> DocumentInsertionFocus? {
        guard let window = related(kAXFocusedWindowAttribute, to: app), case .document(let original) = focus(in: app)
        else { return nil }
        let originalSelection = selection(of: original)
        // A canvas can retain its AX identity while clicks or keys move its caret.
        let activity = inputActivity()
        return DocumentInsertionFocus(sameTarget: {
            guard case .document(let current) = focus(in: app), CFEqual(original, current),
                  let currentWindow = related(kAXFocusedWindowAttribute, to: app), CFEqual(window, currentWindow)
            else { return false }
            return Self.acceptsSelection(selection(of: current), original: originalSelection)
        }, unchangedInput: { inputActivity() == activity })
    }

    static func acceptsSelection(_ current: NSRange?, original: NSRange?) -> Bool {
        if original?.length ?? 0 > 0 { return current == original }
        return current?.length ?? 0 == 0
    }

    private static func application(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        return app
    }

    private func focusedTextInput(in app: AXUIElement) -> FocusedInput? {
        guard case .text(let input) = focus(in: app) else { return nil }
        return input
    }

    private func focus(in app: AXUIElement) -> Focus? {
        let window = related(kAXFocusedWindowAttribute, to: app)
        let windowFocus: AXUIElement? = window.flatMap { window in
            guard let field = related(kAXFocusedUIElementAttribute, to: window), !CFEqual(field, window) else { return nil }
            return field
        }
        guard var element = windowFocus ?? related(kAXFocusedUIElementAttribute, to: app) ?? window else { return nil }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(40))
        for _ in 0..<4 {
            guard (attribute(kAXSubroleAttribute, element) as? String) != kAXSecureTextFieldSubrole else { return nil }
            let canFollowFocus = ContinuousClock.now < deadline
            // An editable container can expose both its own text and a more specific focused field.
            if canFollowFocus, let child = related(kAXFocusedUIElementAttribute, to: element),
               !CFEqual(element, child) {
                element = child
                continue
            }
            let role = attribute(kAXRoleAttribute, element) as? String
            if let role, let input = textInput(element, role: role) { return .text(input) }
            guard canFollowFocus, let role, Self.documentRoles.contains(role),
                  attribute(kAXIsEditableAttribute, element) as? Bool != false else { return nil }
            return .document(element)
        }
        return nil
    }

    private func textInput(_ element: AXUIElement, role: String) -> FocusedInput? {
        let selection = selection(of: element)
        switch role {
        case kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole:
            break
        default:
            let editableContainer = (role == kAXGroupRole || Self.documentRoles.contains(role))
                && attribute(kAXIsEditableAttribute, element) as? Bool == true
            guard editableContainer || isSettable(kAXSelectedTextAttribute, element) ||
                    (selection != nil && isSettable(kAXValueAttribute, element)) else { return nil }
        }
        return FocusedInput(element: element, role: role, selection: selection)
    }

    private func fieldIdentity(_ input: FocusedInput) -> FieldIdentity? {
        if let domID = attribute(kAXDOMIdentifierAttribute, input.element) as? String, !domID.isEmpty {
            // The same DOM ID may appear in different tabs. Compare the web area as well.
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(40))
            var child = input.element
            for _ in 0..<8 {
                guard ContinuousClock.now < deadline, let parent = related(kAXParentAttribute, to: child) else { return nil }
                if attribute(kAXRoleAttribute, parent) as? String == "AXWebArea" {
                    return FieldIdentity(identifier: domID, scope: parent, role: input.role)
                }
                child = parent
            }
            return nil
        }
        guard let id = attribute(kAXIdentifierAttribute, input.element) as? String, !id.isEmpty,
              let parent = related(kAXParentAttribute, to: input.element) else { return nil }
        return FieldIdentity(identifier: id, scope: parent, role: input.role)
    }

    private func related(_ name: String, to element: AXUIElement) -> AXUIElement? {
        guard let value = attribute(name, element), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let related = value as! AXUIElement
        AXUIElementSetMessagingTimeout(related, 0.07)
        return related
    }

    private func selection(of element: AXUIElement) -> NSRange? {
        range(kAXSelectedTextRangeAttribute, of: element)
    }

    private func range(_ name: String, of element: AXUIElement) -> NSRange? {
        guard let value = attribute(name, element),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.location < NSNotFound,
              range.length >= 0, range.length <= Int.max - range.location else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private static func systemReadTextRange(_ range: NSRange, of element: AXUIElement) -> AttributeRead {
        var region = CFRange(location: range.location, length: range.length)
        guard let parameter = AXValueCreate(.cfRange, &region) else { return .init(status: .illegalArgument, value: nil) }
        func read(_ name: String) -> AttributeRead {
            var value: CFTypeRef?
            let status = AXUIElementCopyParameterizedAttributeValue(element, name as CFString, parameter, &value)
            return .init(status: status, value: status == .success ? value : nil)
        }
        let plain = read(kAXStringForRangeParameterizedAttribute)
        if plainText(plain.value) != nil { return plain }
        let rich = read(kAXAttributedStringForRangeParameterizedAttribute)
        return plainText(rich.value) == nil && plain.status == .cannotComplete ? plain : rich
    }

    private static func readContextChildren(_ element: AXUIElement) -> [AXUIElement] {
        let children = (systemReadAttribute(kAXChildrenAttribute, of: element).value as? [AXUIElement])
            ?? (systemReadAttribute(kAXVisibleChildrenAttribute, of: element).value as? [AXUIElement]) ?? []
        for child in children { AXUIElementSetMessagingTimeout(child, 0.07) }
        return children
    }

    private func attribute(_ name: String, _ element: AXUIElement) -> CFTypeRef? {
        readAttribute(name, element).value
    }

    private func textForRange(_ range: NSRange, _ element: AXUIElement) -> CFTypeRef? {
        readTextRange(range, element).value
    }

    private static func systemReadAttribute(_ name: String, of element: AXUIElement) -> AttributeRead {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return .init(status: status, value: status == .success ? value : nil)
    }

    private static func attributeIsSettable(_ name: String, on element: AXUIElement) -> Bool {
        var canSet = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &canSet) == .success && canSet.boolValue
    }

    private static func readInputActivity() -> [UInt32] {
        [CGEventSource.counterForEventType(.hidSystemState, eventType: .keyDown)] + pointerActivity()
    }

    static func pointerActivity() -> [UInt32] {
        let events: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        return events.map { CGEventSource.counterForEventType(.hidSystemState, eventType: $0) }
    }
}

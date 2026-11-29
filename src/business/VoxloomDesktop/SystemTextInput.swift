import Foundation
import ApplicationServices
import AppKit
import SpeechInput

struct SystemTextInput {
    var attribute: (String, AXUIElement) -> CFTypeRef? = readAttribute
    var isSettable: (String, AXUIElement) -> Bool = attributeIsSettable
    var textForRange: (NSRange, AXUIElement) -> CFTypeRef? = readTextRange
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

    private static func readTextRange(_ range: NSRange, of element: AXUIElement) -> CFTypeRef? {
        var region = CFRange(location: range.location, length: range.length)
        guard let parameter = AXValueCreate(.cfRange, &region) else { return nil }
        var value: CFTypeRef?
        for name in [kAXStringForRangeParameterizedAttribute, kAXAttributedStringForRangeParameterizedAttribute] {
            if AXUIElementCopyParameterizedAttributeValue(element, name as CFString, parameter, &value) == .success {
                return value
            }
        }
        return nil
    }

    private static func readContextChildren(_ element: AXUIElement) -> [AXUIElement] {
        let children = (readAttribute(kAXChildrenAttribute, of: element) as? [AXUIElement])
            ?? (readAttribute(kAXVisibleChildrenAttribute, of: element) as? [AXUIElement]) ?? []
        for child in children { AXUIElementSetMessagingTimeout(child, 0.07) }
        return children
    }

    private static func readAttribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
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

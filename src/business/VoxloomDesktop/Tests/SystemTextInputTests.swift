import ApplicationServices
import AppKit
import Foundation
import Testing
@testable import VoxloomDesktop

struct SystemTextInputTests {
    @Test func onlySnapshotsTheActiveWindowAndSkipsSecureAndHiddenSubtrees() {
        let tree = TextInputFocusFixture()
        let window = tree.element(role: kAXWindowRole)
        let otherWindow = tree.element(role: kAXWindowRole)
        let password = tree.element(role: kAXTextFieldRole)
        let hidden = tree.element(role: kAXGroupRole)
        let hiddenLabel = tree.element(role: kAXStaticTextRole)
        let visible = tree.element(role: kAXStaticTextRole)
        tree.set(kAXFocusedWindowAttribute, on: tree.app, to: window)
        tree.set(kAXTitleAttribute, on: otherWindow, to: "另一个窗口" as CFString)
        tree.set(kAXSubroleAttribute, on: password, to: kAXSecureTextFieldSubrole as CFString)
        tree.set(kAXValueAttribute, on: password, to: "安全控件测试值" as CFString)
        tree.set("AXHidden", on: hidden, to: NSNumber(value: true))
        tree.set(kAXValueAttribute, on: hiddenLabel, to: "隐藏正文" as CFString)
        tree.set(kAXValueAttribute, on: visible, to: "当前正文" as CFString)
        let children = [tree.app: [window, otherWindow], window: [password, hidden, visible], hidden: [hiddenLabel]]
        var input = tree.input
        input.contextChildren = { children[$0] ?? [] }

        #expect(input.contextText(in: tree.app).replacingOccurrences(of: " ", with: "") == "当前正文")
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: password)
        #expect(input.contextText(in: tree.app).isEmpty)
    }

    @Test func dropsTheSnapshotIfTheFocusedWindowChangesWhileItIsBeingRead() {
        let tree = TextInputFocusFixture()
        let original = tree.element(role: kAXWindowRole)
        let otherWindow = tree.element(role: kAXWindowRole)
        tree.set(kAXFocusedWindowAttribute, on: tree.app, to: original)
        tree.set(kAXTitleAttribute, on: original, to: "原窗口" as CFString)
        var input = tree.input
        input.contextChildren = { element in
            if element == original { tree.set(kAXFocusedWindowAttribute, on: tree.app, to: otherWindow) }
            return []
        }

        #expect(input.contextText(in: tree.app).isEmpty)
    }

    @Test func includesTheFullTextWhenAnEditorOnlyExposesAccessibilityRanges() {
        let tree = TextInputFocusFixture()
        let window = tree.element(role: kAXWindowRole)
        let field = tree.element(role: kAXTextAreaRole)
        let text = "早期内容\n\n终端输出\n当前输入"
        tree.set(kAXFocusedWindowAttribute, on: tree.app, to: window)
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: field)
        tree.set(kAXNumberOfCharactersAttribute, on: field, to: NSNumber(value: text.utf16.count))
        var input = tree.input
        input.contextChildren = { $0 == window ? [field] : [] }
        input.readTextRange = { range, element in
            guard element == field, range == NSRange(location: 0, length: text.utf16.count) else {
                return .init(status: .illegalArgument, value: nil)
            }
            return .init(status: .success, value: text as CFString)
        }

        #expect(input.contextText(in: tree.app).replacingOccurrences(of: " ", with: "") == "早期内容终端输出当前输入")
    }

    @Test func keepsTheLastThreeHundredValidWordsAfterCleaning() {
        let tree = TextInputFocusFixture()
        let window = tree.element(role: kAXWindowRole)
        let siblings = (0..<300).map { _ in tree.element(role: kAXGroupRole) }
        let levels = (0..<30).map { _ in tree.element(role: kAXGroupRole) }
        let message = tree.element(role: kAXStaticTextRole)
        let expected = String(repeating: "release ", count: 299) + "ready"
        let text = "older content \(expected)\n" + String(repeating: "export DEPLOYMENT_MODE=internal\n", count: 1_010)
        tree.set(kAXFocusedWindowAttribute, on: tree.app, to: window)
        tree.set(kAXValueAttribute, on: message, to: text as CFString)
        var children = Dictionary(uniqueKeysWithValues: zip(levels, (Array(levels.dropFirst()) + [message]).map { [$0] }))
        children[window] = siblings + [levels[0]]
        var input = tree.input
        input.contextChildren = { children[$0] ?? [] }

        #expect(input.contextText(in: tree.app) == expected)
    }

    @Test func extractsNaturalWordsFromWindowTextAndDropsFormattingAndVariables() {
        let tree = TextInputFocusFixture()
        let window = tree.element(role: kAXWindowRole)
        let page = tree.element(role: "AXWebArea")
        let composer = tree.element(role: kAXTextAreaRole)
        let message = tree.element(role: kAXStaticTextRole)
        let sidebar = tree.element(role: kAXListRole)
        let sidebarText = tree.element(role: kAXStaticTextRole)
        tree.set(kAXFocusedWindowAttribute, on: tree.app, to: window)
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: composer)
        tree.set(kAXTitleAttribute, on: window, to: "部署页面" as CFString)
        tree.set(kAXValueAttribute, on: composer, to: "未发送的输入" as CFString)
        tree.set(kAXValueAttribute, on: message, to: NSAttributedString(string: """
        **先检查服务** and [review the release](https://example.com/docs)
        <span>滚动部署</span> ${RELEASE_ID} export RELEASE_MODE="internal value"
        deployment_config `let pendingJob = job` \u{001B}[31m ready\u{001B}[0m
        ```sh
        echo diagnostic words
        ```
        """))
        tree.set(kAXValueAttribute, on: sidebarText, to: "环境列表" as CFString)
        let children = [window: [sidebar, page], sidebar: [sidebarText], page: [composer, message]]
        var input = tree.input
        input.contextChildren = { children[$0] ?? [] }

        let text = input.contextText(in: tree.app)
        #expect(text.contains("and review the release"))
        #expect(text.replacingOccurrences(of: " ", with: "") ==
            "部署页面环境列表未发送的输入先检查服务andreviewtherelease滚动部署ready")
    }

    @Test func aCustomTextEditorCanBeCapturedAndRechecked() throws {
        let tree = TextInputFocusFixture()
        let editor = tree.element(role: kAXGroupRole, selection: NSRange(location: 4, length: 0),
                                  writable: [kAXValueAttribute])
        let otherEditor = tree.element(role: kAXGroupRole, selection: NSRange(location: 4, length: 0),
                                       writable: [kAXSelectedTextAttribute])
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: editor)
        let stillFocused = try #require(tree.input.captureFocus(in: tree.app))
        #expect(stillFocused())
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: otherEditor)
        #expect(!stillFocused())
        #expect(tree.input.captureFocus(in: tree.app)?() == true)
    }

    @MainActor @Test func aFieldWithNonTextAXValueCanBeReadViaItsTextRange() throws {
        let tree = TextInputFocusFixture()
        let editor = tree.element(role: kAXTextAreaRole)
        let text = "音频复核。"
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: editor)
        tree.set(kAXValueAttribute, on: editor, to: NSNumber(value: 1))
        tree.set(kAXNumberOfCharactersAttribute, on: editor, to: NSNumber(value: text.utf16.count))
        var input = tree.input
        input.readTextRange = { range, element in
            guard element == editor, range == NSRange(location: 0, length: text.utf16.count) else {
                return .init(status: .illegalArgument, value: nil)
            }
            return .init(status: .success, value: text as CFString)
        }

        let field = try #require(input.learningField(in: tree.app, isFrontmost: { true }))
        #expect(try field.snapshot().get().text == text)
    }

    @MainActor @Test(arguments: [kAXGroupRole, "AXWebArea", kAXTextAreaRole])
    func readbackUsesTheFocusedEditorInsideAnEditableContainer(containerRole: String) throws {
        let tree = TextInputFocusFixture()
        let container = tree.element(role: containerRole)
        let editor = tree.element(role: kAXTextAreaRole, selection: NSRange(location: 2, length: 0))
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: container)
        tree.set(kAXFocusedUIElementAttribute, on: container, to: editor)
        tree.set(kAXIsEditableAttribute, on: container, to: kCFBooleanTrue)
        tree.set(kAXValueAttribute, on: container, to: String(repeating: "A", count: 32_769) as CFString)
        tree.set(kAXValueAttribute, on: editor, to: "复核" as CFString)

        let field = try #require(tree.input.learningField(in: tree.app, isFrontmost: { true }))
        let snapshot = try field.snapshot().get()
        #expect(snapshot.text == "复核")
        #expect(snapshot.selection == NSRange(location: 2, length: 0))
    }

    @MainActor @Test func oversizedReadbackReportsTheRoleAndByteCountWithoutText() throws {
        let tree = TextInputFocusFixture()
        let editor = tree.element(role: kAXTextAreaRole)
        let text = String(repeating: "测", count: 11_000)
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: editor)
        tree.set(kAXValueAttribute, on: editor, to: text as CFString)

        let field = try #require(tree.input.learningField(in: tree.app, isFrontmost: { true }))
        guard case .failure(let failure) = field.snapshot() else {
            Issue.record("Expected the oversized editor to be skipped")
            return
        }
        #expect(failure.detail.contains("AXTextArea"))
        #expect(failure.detail.contains("33000"))
        #expect(failure.detail.contains("AXNumberOfCharacters：不支持"))
        #expect(failure.detail.contains("AXSelectedTextRange：未提供"))
        #expect(!failure.detail.contains("测测"))
    }

    @MainActor @Test func readbackUsesTheExplicitlyFocusedDescendantOfATextArea() throws {
        let tree = TextInputFocusFixture()
        let aggregate = tree.element(role: kAXTextAreaRole)
        let group = tree.element(role: kAXGroupRole)
        let composer = tree.element(role: kAXTextAreaRole, selection: NSRange(location: 2, length: 0))
        let otherField = tree.element(role: kAXTextFieldRole)
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: aggregate)
        tree.set(kAXValueAttribute, on: aggregate, to: String(repeating: "A", count: 35_124) as CFString)
        tree.set(kAXValueAttribute, on: composer, to: "复核" as CFString)
        tree.set(kAXFocusedAttribute, on: composer, to: kCFBooleanTrue)
        tree.set(kAXValueAttribute, on: otherField, to: "无焦点" as CFString)
        let children = [aggregate: [otherField, group], group: [composer]]
        var input = tree.input
        input.contextChildren = { children[$0] ?? [] }

        let field = try #require(input.learningField(in: tree.app, isFrontmost: { true }))
        let snapshot = try field.snapshot().get()
        #expect(snapshot.text == "复核")
        #expect(snapshot.selection == NSRange(location: 2, length: 0))
    }

    @MainActor @Test func readbackDoesNotGuessBetweenMultipleFocusedChildren() {
        let tree = TextInputFocusFixture()
        let aggregate = tree.element(role: kAXTextAreaRole)
        let first = tree.element(role: kAXTextFieldRole)
        let second = tree.element(role: kAXTextFieldRole)
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: aggregate)
        tree.set(kAXValueAttribute, on: aggregate, to: "外层内容" as CFString)
        tree.set(kAXFocusedAttribute, on: first, to: kCFBooleanTrue)
        tree.set(kAXFocusedAttribute, on: second, to: kCFBooleanTrue)
        var input = tree.input
        input.contextChildren = { $0 == aggregate ? [first, second] : [] }

        #expect(input.learningField(in: tree.app, isFrontmost: { true }) == nil)
    }

    @MainActor @Test func readbackUsesTheFocusedWindowsFieldWhenTheAppReportsAnotherTextArea() throws {
        let tree = TextInputFocusFixture()
        let window = tree.element(role: kAXWindowRole)
        let conversation = tree.element(role: kAXTextAreaRole)
        let composer = tree.element(role: kAXTextAreaRole, selection: NSRange(location: 2, length: 0))
        tree.set(kAXFocusedWindowAttribute, on: tree.app, to: window)
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: conversation)
        tree.set(kAXFocusedUIElementAttribute, on: window, to: composer)
        tree.set(kAXValueAttribute, on: conversation, to: String(repeating: "A", count: 34_346) as CFString)
        tree.set(kAXValueAttribute, on: composer, to: "复核" as CFString)

        let field = try #require(tree.input.learningField(in: tree.app, isFrontmost: { true }))
        let snapshot = try field.snapshot().get()
        #expect(snapshot.text.utf8.count == 6)
        #expect(snapshot.selection == NSRange(location: 2, length: 0))
    }

    @MainActor @Test func readbackUsesTheFieldRangeWhenAXValueContainsSurroundingText() throws {
        let tree = TextInputFocusFixture()
        let editor = tree.element(role: kAXTextAreaRole, selection: NSRange(location: 2, length: 0))
        let text = "复核"
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: editor)
        tree.set(kAXValueAttribute, on: editor, to: (String(repeating: "A", count: 34_346) + text) as CFString)
        tree.set(kAXNumberOfCharactersAttribute, on: editor, to: NSNumber(value: text.utf16.count))
        var input = tree.input
        input.readTextRange = { range, element in
            guard element == editor, range == NSRange(location: 0, length: text.utf16.count) else {
                return .init(status: .illegalArgument, value: nil)
            }
            return .init(status: .success, value: text as CFString)
        }
        let field = try #require(input.learningField(in: tree.app, isFrontmost: { true }))
        #expect(try field.snapshot().get().text == text)
    }

    @MainActor @Test func aClosedEditorCannotBeReplacedByAnotherEditorOnAppSwitch() throws {
        let tree = TextInputFocusFixture()
        let original = tree.element(role: kAXTextAreaRole)
        let other = tree.element(role: kAXTextAreaRole)
        var isFrontmost = true
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: original)
        tree.set(kAXValueAttribute, on: original, to: "音频负荷用了六秒。" as CFString)
        let field = try #require(tree.input.learningField(in: tree.app, isFrontmost: { isFrontmost }))
        #expect(try field.snapshot().get().text == "音频负荷用了六秒。")

        isFrontmost = false
        tree.set(kAXRoleAttribute, on: original, to: nil)
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: other)
        tree.set(kAXValueAttribute, on: other, to: "音频复核用了六秒。" as CFString)
        #expect(throws: VocabularyFieldAccess.ReadFailure.self) { try field.snapshotAfterSwitch().get() }
    }

    @MainActor @Test func terminalScreenTextIsExcludedFromCommandReadback() throws {
        let tree = TextInputFocusFixture()
        let screen = tree.element(role: kAXTextAreaRole, selection: NSRange(location: 0, length: 0))
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: screen)
        tree.set(kAXValueAttribute, on: screen, to: "% test\n旧输出\n% test" as CFString)
        var input = tree.input
        let read = input.readAttribute
        var readScreen = false
        input.readAttribute = { name, element in
            if name == kAXValueAttribute, element == screen { readScreen = true }
            return read(name, element)
        }
        let field = try #require(input.learningField(in: tree.app, bundleIdentifier: "com.apple.Terminal", isFrontmost: { true }))
        guard case .failure(let error) = field.snapshot() else {
            Issue.record("Expected Terminal screen readback to be excluded")
            return
        }
        #expect(error.detail.contains("终端屏幕"))
        #expect(!readScreen)
    }

    @MainActor @Test func terminalCanStillReadAnIndependentTextField() throws {
        let tree = TextInputFocusFixture()
        let search = tree.element(role: kAXTextFieldRole, selection: NSRange(location: 2, length: 0))
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: search)
        tree.set(kAXValueAttribute, on: search, to: "测试" as CFString)
        let field = try #require(tree.input.learningField(in: tree.app, bundleIdentifier: "com.apple.Terminal",
                                                         isFrontmost: { true }))
        let snapshot = try field.snapshot().get()
        #expect(snapshot.text == "测试")
        #expect(snapshot.selection == NSRange(location: 2, length: 0))
    }

    @Test(arguments: [false, true])
    func aRichTextEditorCanExposeOnlyItsEditingCapability(reportsEditable: Bool) throws {
        let tree = TextInputFocusFixture()
        let editor = tree.element(role: kAXGroupRole,
                                  writable: reportsEditable ? [] : [kAXSelectedTextAttribute])
        if reportsEditable { tree.set(kAXIsEditableAttribute, on: editor, to: kCFBooleanTrue) }
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: editor)
        let stillFocused = try #require(tree.input.captureFocus(in: tree.app))
        #expect(stillFocused())
        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: tree.element(role: kAXTextAreaRole))
        #expect(!stillFocused())
    }

    @Test(arguments: ["AXWebArea", kAXLayoutAreaRole])
    func aDocumentWithoutTextAttributesCanBeUsedWhileItsFocusAndInputStayUnchanged(role: String) throws {
        let tree = TextInputFocusFixture()
        let window = tree.element(role: kAXWindowRole)
        let canvas = tree.element(role: role)
        let otherCanvas = tree.element(role: role)
        tree.set(kAXFocusedWindowAttribute, on: tree.app, to: window)
        tree.set(kAXFocusedUIElementAttribute, on: window, to: canvas)
        var activity: [UInt32] = [0]
        var input = tree.input
        input.inputActivity = { activity }

        let target = try #require(input.captureDocumentFocus(in: tree.app))
        #expect(target.sameTarget())
        #expect(target.unchangedInput())
        tree.set(kAXFocusedUIElementAttribute, on: window, to: otherCanvas)
        #expect(!target.sameTarget())
        tree.set(kAXFocusedUIElementAttribute, on: window, to: canvas)
        activity = [1]
        #expect(target.sameTarget())
        #expect(!target.unchangedInput())

        tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: canvas)
        tree.set(kAXFocusedWindowAttribute, on: tree.app, to: tree.element(role: kAXWindowRole))
        #expect(!target.sameTarget())
        tree.set(kAXIsEditableAttribute, on: canvas, to: kCFBooleanFalse)
        #expect(input.captureDocumentFocus(in: tree.app) == nil)
    }

    @Test(arguments: [false, true])
    func aFocusedWindowCanReportTheRealTextInput(appReportsWindowAsFocus: Bool) throws {
        let tree = TextInputFocusFixture()
        let window = tree.element(role: kAXWindowRole)
        let container = tree.element(role: kAXScrollAreaRole)
        let editor = tree.element(role: kAXTextAreaRole)
        tree.set(kAXFocusedWindowAttribute, on: tree.app, to: window)
        if appReportsWindowAsFocus { tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: window) }
        tree.set(kAXFocusedUIElementAttribute, on: window, to: container)
        tree.set(kAXFocusedUIElementAttribute, on: container, to: editor)
        let stillFocused = try #require(tree.input.captureFocus(in: tree.app))
        #expect(stillFocused())
        tree.set(kAXFocusedUIElementAttribute, on: container, to: container)
        #expect(!stillFocused())
    }

    @Test func unsupportedOrSecureControlsNeverConfirmTheFocus() {
        let tree = TextInputFocusFixture()
        let range = NSRange(location: 0, length: 0)
        let readOnlyText = tree.element(role: kAXGroupRole, selection: range)
        let writableSlider = tree.element(role: kAXSliderRole, writable: [kAXValueAttribute])
        let password = tree.element(role: kAXTextFieldRole, selection: range, writable: [kAXValueAttribute])
        tree.set(kAXSubroleAttribute, on: password, to: kAXSecureTextFieldSubrole as CFString)
        for control in [readOnlyText, writableSlider, password] {
            tree.set(kAXFocusedUIElementAttribute, on: tree.app, to: control)
            #expect(tree.input.captureFocus(in: tree.app) == nil)
            #expect(tree.input.contextText(in: tree.app).isEmpty)
        }
    }

    @Test func aRebuiltComposerRequiresTheSameIdentifierDocumentAndRole() {
        let document = AXUIElementCreateApplication(101)
        let otherDocument = AXUIElementCreateApplication(102)
        let anchor = SystemTextInput.FieldIdentity(identifier: "composer", scope: document, role: kAXTextAreaRole)
        let same = SystemTextInput.FieldIdentity(identifier: "composer", scope: document, role: kAXTextAreaRole)
        let otherTab = SystemTextInput.FieldIdentity(identifier: "composer", scope: otherDocument, role: kAXTextAreaRole)
        let search = SystemTextInput.FieldIdentity(identifier: "search", scope: document, role: kAXTextAreaRole)
        let differentRole = SystemTextInput.FieldIdentity(identifier: "composer", scope: document, role: kAXTextFieldRole)
        #expect(anchor.matches(same))
        #expect(!anchor.matches(otherTab))
        #expect(!anchor.matches(search))
        #expect(!anchor.matches(differentRole))
        #expect(!anchor.matches(nil))
    }
}

final class TextInputFocusFixture {
    let app = AXUIElementCreateApplication(100)
    private var nextElementID: pid_t = 101
    private var attributes: [AXUIElement: [String: CFTypeRef]] = [:]
    private var writableAttributes: [AXUIElement: Set<String>] = [:]

    var input: SystemTextInput {
        SystemTextInput(readAttribute: { name, element in
            guard let value = self.attributes[element]?[name] else {
                return .init(status: .attributeUnsupported, value: nil)
            }
            return .init(status: .success, value: value)
        },
                        isSettable: { self.writableAttributes[$1]?.contains($0) == true })
    }

    func element(role: String, selection: NSRange? = nil, writable: Set<String> = []) -> AXUIElement {
        let element = AXUIElementCreateApplication(nextElementID)
        nextElementID += 1
        set(kAXRoleAttribute, on: element, to: role as CFString)
        if let selection {
            var range = CFRange(location: selection.location, length: selection.length)
            set(kAXSelectedTextRangeAttribute, on: element, to: AXValueCreate(.cfRange, &range))
        }
        writableAttributes[element] = writable
        return element
    }

    func set(_ attribute: String, on element: AXUIElement, to value: CFTypeRef?) {
        attributes[element, default: [:]][attribute] = value
    }
}

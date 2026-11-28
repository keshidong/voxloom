import AppKit
import Testing
@testable import VoxloomDesktop

@MainActor struct AccessibilityAppDragTests {
    @Test func dragPreviewMovesWithTheFullPermissionRow() throws {
        let application = URL(fileURLWithPath: "/Applications/Voxloom.app")
        let action = NSButton(title: "打开系统设置", target: nil, action: nil)
        let source = AccessibilityAppDragView(application: application, action: action)
        source.frame = NSRect(x: 0, y: 0, width: 408, height: 60)
        source.layoutSubtreeIfNeeded()

        let item = source.draggingItem()
        let preview = try #require(item.imageComponents?.first?.contents as? NSImage)
        #expect(item.draggingFrame == source.bounds)
        #expect(preview.size == source.bounds.size)
    }

    @Test func permissionRowDragsExceptForItsSettingsButton() {
        let application = URL(fileURLWithPath: "/Applications/Voxloom.app")
        let action = NSButton(title: "打开系统设置", target: nil, action: nil)
        let source = AccessibilityAppDragView(application: application, action: action)
        source.frame = NSRect(x: 0, y: 0, width: 408, height: 60)
        source.layoutSubtreeIfNeeded()

        #expect(source.hitTest(NSPoint(x: 24, y: 27)) === source)
        let actionPoint = source.convert(NSPoint(x: action.bounds.midX, y: action.bounds.midY), from: action)
        #expect(source.hitTest(actionPoint) === action)
        let trailing = source.convert(NSPoint(x: action.bounds.maxX, y: action.bounds.midY), from: action)
        #expect(source.bounds.maxX - trailing.x < 24)
    }

    @Test func draggingPublishesTheApplicationAsANativeFileURL() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let application = root.appending(path: "Voxloom Preview.app")
        try FileManager.default.createDirectory(at: application, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = AccessibilityAppDragView(application: application, action: NSButton())
        let item = source.draggingItem()
        let writer = try #require(item.item as? any NSPasteboardWriting)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        #expect(board.writeObjects([writer]))
        let object = try #require(board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])?.first as? URL)
        #expect(object.path == application.path)
        #expect(board.types?.contains(.fileURL) == true)
    }
}

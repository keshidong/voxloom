#if DEBUG
import ApplicationServices

@MainActor final class FocusedTextObservation {
    private let application: AXUIElement
    private let focusedElement: () -> AXUIElement?
    private let onChange: () -> Void
    private var observer: AXObserver?
    private var observedField: AXUIElement?

    init(pid: pid_t, application: AXUIElement, focusedElement: @escaping () -> AXUIElement?,
         onChange: @escaping () -> Void) {
        self.application = application
        self.focusedElement = focusedElement
        self.onChange = onChange
        var created: AXObserver?
        let status = AXObserverCreate(pid, { _, element, notification, pointer in
            guard let pointer else { return }
            MainActor.assumeIsolated {
                Unmanaged<FocusedTextObservation>.fromOpaque(pointer).takeUnretainedValue()
                    .receive(notification as String, from: element)
            }
        }, &created)
        guard status == .success, let created else { return }
        observer = created
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        AXObserverAddNotification(created, application, kAXFocusedUIElementChangedNotification as CFString, context)
        updateObservedField()
    }

    func stop() {
        guard let observer else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        AXObserverRemoveNotification(observer, application, kAXFocusedUIElementChangedNotification as CFString)
        if let observedField {
            AXObserverRemoveNotification(observer, observedField, kAXValueChangedNotification as CFString)
        }
        self.observedField = nil
        self.observer = nil
    }

    private var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    private func updateObservedField() {
        guard let observer else { return }
        let current = focusedElement()
        guard current != observedField else { return }
        let notification = kAXValueChangedNotification as CFString
        if let observedField { AXObserverRemoveNotification(observer, observedField, notification) }
        observedField = nil
        if let current, AXObserverAddNotification(observer, current, notification, context) == .success {
            observedField = current
        }
    }

    private func receive(_ notification: String, from element: AXUIElement) {
        if notification == kAXFocusedUIElementChangedNotification {
            updateObservedField()
            onChange()
        } else if notification == kAXValueChangedNotification, observedField == element {
            onChange()
        }
    }
}
#endif

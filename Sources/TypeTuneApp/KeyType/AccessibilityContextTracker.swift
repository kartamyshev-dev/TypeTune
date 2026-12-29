// Adapted from KeyType, AccessibilityContextTracker.swift, revision 21df2cc1f5271d3712d567e3c2491ac09174caf3.
// Copyright (c) 2026 Xi Nai Lai. MIT, see ThirdPartyNotices/KeyType-LICENSE.txt.
import ApplicationServices
import Foundation

/// Notifications invalidate the cached offer and schedule a read. Never use their element as an edit target.
@MainActor
final class AccessibilityContextTracker {
    private var observer: AXObserver?
    private(set) var observedPID: pid_t?
    private var observedFocusedElement: AXUIElement?
    private var pendingRefresh: DispatchWorkItem?
    private let delay: Int
    private let onChange: () -> Void
    private let refresh: () -> Void

    init(delay: Int, onChange: @escaping () -> Void, refresh: @escaping () -> Void) {
        self.delay = delay
        self.onChange = onChange
        self.refresh = refresh
    }

    // Called with a fresh, policy-checked field. Unsupported editors retain the safety poll.
    func observe(pid: pid_t, field: AXUIElement) {
        if observedPID == pid, let observer {
            if let previous = observedFocusedElement, CFEqual(previous, field) { return }
            detachField()
            attachField(field, observer: observer)
            return
        }
        stop()
        observedPID = pid
        var newObserver: AXObserver?
        let status = AXObserverCreate(pid, Self.observerCallback, &newObserver)
        guard status == .success, let createdObserver = newObserver else { return }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.06)
        let focus = addNotification(kAXFocusedUIElementChangedNotification, on: appElement, observer: createdObserver)
        let window = addNotification(kAXFocusedWindowChangedNotification, on: appElement, observer: createdObserver)
        let editing = attachField(field, observer: createdObserver)
        guard focus || window || editing else { stop(); return }
        observer = createdObserver
        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(createdObserver),
            .commonModes
        )
    }

    private let fieldNotifications = [kAXSelectedTextChangedNotification, kAXValueChangedNotification,
                                      kAXUIElementDestroyedNotification]

    @discardableResult
    private func attachField(_ field: AXUIElement, observer: AXObserver) -> Bool {
        observedFocusedElement = field
        return fieldNotifications.map { addNotification($0, on: field, observer: observer) }.contains(true)
    }

    // Keep app-level focus signals while a button or other non-editor has focus.
    func detachField() {
        guard let observer, let previous = observedFocusedElement else { return }
        observedFocusedElement = nil
        for name in fieldNotifications {
            _ = AXObserverRemoveNotification(observer, previous, name as CFString)
        }
    }

    func stop() {
        pendingRefresh?.cancel()
        pendingRefresh = nil
        if let observer {
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                AXObserverGetRunLoopSource(observer),
                .commonModes
            )
        }
        observer = nil
        observedPID = nil
        observedFocusedElement = nil
    }

    deinit {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }

    private func addNotification(_ name: String, on element: AXUIElement, observer: AXObserver) -> Bool {
        let context = Unmanaged.passUnretained(self).toOpaque()
        return AXObserverAddNotification(observer, element, name as CFString, context) == .success
    }

    private static let observerCallback: AXObserverCallback = { sender, _, _, refcon in
        guard let refcon else { return }
        // The source is installed only on the main run loop.
        MainActor.assumeIsolated {
            let tracker = Unmanaged<AccessibilityContextTracker>.fromOpaque(refcon).takeUnretainedValue()
            guard tracker.observer === sender else { return }
            // Invalidate even when another event in this burst already scheduled the read.
            tracker.onChange()
            tracker.refreshSoon()
        }
    }

    private func refreshSoon() {
        // Group the value/selection pair without postponing a read on every keystroke.
        guard pendingRefresh == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingRefresh = nil
            self.refresh()
        }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
    }
}

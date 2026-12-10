@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

@MainActor
final class TestDriver {
    init() {}

    func mainWindow(identifier: String = "aere.mainWindow") -> NSWindow? {
        autoreleasepool {
            if let active = AereAppController.shared.activeMainWindow,
               active.isVisible,
               active.identifier?.rawValue == identifier || active.accessibilityIdentifier() == identifier {
                return active
            }
            return NSApp.windows.first { window in
                window.isVisible && window.contentView != nil && (window.identifier?.rawValue == identifier || window.accessibilityIdentifier() == identifier)
            }
        }
    }

    func dumpAccessibilityIdentifiers(in window: NSWindow) -> [String] {
        autoreleasepool {
            var visited = Set<ObjectIdentifier>()
            var found: [String] = []
            collectIdentifiers(inRoot: window, visited: &visited, found: &found)
            return found
        }
    }

    private func collectIdentifiers(inRoot element: AnyObject, visited: inout Set<ObjectIdentifier>, found: inout [String]) {
        let id = ObjectIdentifier(element)
        guard visited.insert(id).inserted else { return }

        var desc = String(describing: type(of: element))
        if let ax = element as? NSAccessibilityProtocol {
            let axId = ax.accessibilityIdentifier() ?? "nil"
            let role = ax.accessibilityRole()?.rawValue ?? ""
            let label = ax.accessibilityLabel() ?? ""
            let val = (ax.accessibilityValue() as? String) ?? ""
            desc += "[id=\(axId),role=\(role),label=\(label),val=\(val)]"
        }
        found.append(desc)

        var children: [AnyObject] = []
        if let ax = element as? NSAccessibilityProtocol,
           let axChildren = ax.accessibilityChildren() {
            children.append(contentsOf: axChildren.map { $0 as AnyObject })
        }
        if let view = element as? NSView {
            children.append(contentsOf: view.subviews)
        } else if let win = element as? NSWindow, let contentView = win.contentView {
            children.append(contentView)
        }
        for child in children {
            collectIdentifiers(inRoot: child, visited: &visited, found: &found)
        }
    }

    func findView(identifier: String, in window: NSWindow) -> NSView? {
        autoreleasepool {
            guard let root = window.contentView else { return nil }
            return findView(identifier: identifier, under: root)
        }
    }

    private func findView(identifier: String, under view: NSView) -> NSView? {
        // (#480) A card fading out after its dismissal is hidden from accessibility and from lookups.
        if view.isAccessibilityHidden() { return nil }
        if view.accessibilityIdentifier() == identifier || view.identifier?.rawValue == identifier {
            return view
        }
        for subview in view.subviews {
            if let match = findView(identifier: identifier, under: subview) {
                return match
            }
        }
        return nil
    }

    func findAccessibilityElement(identifier: String, in window: NSWindow) -> NSAccessibilityProtocol? {
        autoreleasepool {
            var visited = Set<ObjectIdentifier>()
            return findAccessibilityObject(identifier: identifier, inRoot: window, visited: &visited)
        }
    }

    private func findAccessibilityObject(
        identifier: String,
        inRoot element: AnyObject,
        visited: inout Set<ObjectIdentifier>
    ) -> NSAccessibilityProtocol? {
        let id = ObjectIdentifier(element)
        guard visited.insert(id).inserted else { return nil }

        if let view = element as? NSView,
           view.accessibilityIdentifier() == identifier || view.identifier?.rawValue == identifier {
            return view
        }
        if let win = element as? NSWindow,
           win.accessibilityIdentifier() == identifier || win.identifier?.rawValue == identifier {
            return win
        }
        if let ax = element as? NSAccessibilityProtocol,
           ax.accessibilityIdentifier() == identifier {
            return ax
        }

        var children: [AnyObject] = []
        if let ax = element as? NSAccessibilityProtocol,
           let axChildren = ax.accessibilityChildren() {
            children.append(contentsOf: axChildren.map { $0 as AnyObject })
        }
        if let view = element as? NSView {
            children.append(contentsOf: view.subviews)
        } else if let win = element as? NSWindow, let contentView = win.contentView {
            children.append(contentView)
        }

        for child in children {
            if let match = findAccessibilityObject(identifier: identifier, inRoot: child, visited: &visited) {
                return match
            }
        }
        return nil
    }

    func elementLabel(identifier: String, in window: NSWindow) -> String? {
        autoreleasepool {
            if let view = findView(identifier: identifier, in: window) {
                if let textField = view as? NSTextField {
                    return textField.stringValue
                }
                if let label = view.accessibilityLabel(), !label.isEmpty {
                    return label
                }
                if let value = view.accessibilityValue() as? String, !value.isEmpty {
                    return value
                }
            }
            if let ax = findAccessibilityElement(identifier: identifier, in: window) {
                if let value = ax.accessibilityValue() as? String, !value.isEmpty {
                    return value
                }
                if let label = ax.accessibilityLabel(), !label.isEmpty {
                    return label
                }
                if let title = ax.accessibilityTitle(), !title.isEmpty {
                    return title
                }
            }
            return nil
        }
    }

    @discardableResult
    func pressElement(identifier: String, in window: NSWindow) -> Bool {
        autoreleasepool {
            if let control = findView(identifier: identifier, in: window) as? NSControl {
                control.performClick(nil)
                enforceNonIntrusive(window)
                return true
            }
            if let ax = findAccessibilityElement(identifier: identifier, in: window) {
                let result = ax.accessibilityPerformPress()
                enforceNonIntrusive(window)
                return result
            }
            return false
        }
    }

    @discardableResult
    func sendKeyEquivalent(
        characters: String,
        modifierFlags: NSEvent.ModifierFlags,
        keyCode: UInt16 = 0,
        in window: NSWindow
    ) -> Bool {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifierFlags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters.lowercased(),
            isARepeat: false,
            keyCode: keyCode
        ) else {
            return false
        }
        let handled = window.performKeyEquivalent(with: event)
        if !handled {
            window.sendEvent(event)
        }
        enforceNonIntrusive(window)
        return handled
    }

    func click(
        at pointInWindow: NSPoint,
        modifiers: NSEvent.ModifierFlags = [],
        in window: NSWindow
    ) {
        let uptime = ProcessInfo.processInfo.systemUptime
        if let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: pointInWindow,
            modifierFlags: modifiers,
            timestamp: uptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1.0
        ) {
            window.sendEvent(down)
        }
        if let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: pointInWindow,
            modifierFlags: modifiers,
            timestamp: uptime + 0.01,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 0.0
        ) {
            window.sendEvent(up)
        }
        enforceNonIntrusive(window)
    }

    func openExternalURL(_ url: URL) {
        NSApp.delegate?.application?(NSApp, open: [url])
        AereAppController.shared.enforceNonIntrusiveWindowState()
    }

    func locateWebView(in window: NSWindow) -> WKWebView? {
        autoreleasepool {
            guard let root = window.contentView else { return nil }
            return findWebView(under: root)
        }
    }

    private func findWebView(under view: NSView) -> WKWebView? {
        // (#484) The page that is fading out under a tab switch is not "the" page.
        if view.isAccessibilityHidden() { return nil }
        if let webView = view as? WKWebView {
            return webView
        }
        for subview in view.subviews {
            if let match = findWebView(under: subview) {
                return match
            }
        }
        return nil
    }

    func loadAndWait(_ url: URL, in webView: WKWebView, timeout: TimeInterval = 10.0) async throws {
        let startedLoad = webView.load(URLRequest(url: url)) != nil
        XCTAssertTrue(startedLoad, "WKWebView failed to start loading \(url.absoluteString)")

        let finished = await waitForCondition(
            timeout: timeout,
            description: "WKWebView finished loading \(url.absoluteString)"
        ) {
            !webView.isLoading && webView.url != nil
        }
        XCTAssertTrue(finished, "Timed out waiting for WKWebView to finish loading \(url.absoluteString)")
    }

    @discardableResult
    func evaluateJavaScript(_ script: String, in webView: WKWebView) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            webView.evaluateJavaScript(script) { value, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: value)
                }
            }
        }
    }

    func captureBitmap(for view: NSView) -> NSBitmapImageRep? {
        autoreleasepool {
            view.layoutSubtreeIfNeeded()
            let bounds = view.bounds
            guard bounds.width >= 1, bounds.height >= 1 else { return nil }
            guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
            view.cacheDisplay(in: bounds, to: rep)
            return rep
        }
    }

    func captureBitmap(forViewWithIdentifier identifier: String, in window: NSWindow) -> NSBitmapImageRep? {
        autoreleasepool {
            if let view = findView(identifier: identifier, in: window) {
                return captureBitmap(for: view)
            }
            if window.identifier?.rawValue == identifier || window.accessibilityIdentifier() == identifier,
               let contentView = window.contentView {
                return captureBitmap(for: contentView)
            }
            return nil
        }
    }

    /// The pixel at (x, y) converted to sRGB. `NSBitmapImageRep.colorAt(x:y:)` tags the stored values as
    /// generic calibrated RGB instead of the rep's real colour space (e.g. the display's P3 profile after
    /// `cacheDisplay`), so converting its result shifts hues; reinterpret the raw components in
    /// `bitmap.colorSpace` first.
    func srgbColor(in bitmap: NSBitmapImageRep, x: Int, y: Int) -> NSColor? {
        guard let raw = bitmap.colorAt(x: x, y: y) else { return nil }
        var components = [CGFloat](repeating: 0, count: raw.numberOfComponents)
        raw.getComponents(&components)
        guard components.count == bitmap.colorSpace.numberOfColorComponents + 1 else {
            return raw.usingColorSpace(.sRGB)
        }
        return NSColor(colorSpace: bitmap.colorSpace, components: components, count: components.count)
            .usingColorSpace(.sRGB)
    }

    func averageRelativeLuminance(of bitmap: NSBitmapImageRep) -> Double {
        let width = bitmap.pixelsWide
        let height = bitmap.pixelsHigh
        guard width > 0, height > 0 else { return 0 }

        var totalLuminance = 0.0
        var samples = 0
        let stepX = max(1, width / 32)
        let stepY = max(1, height / 32)

        for y in stride(from: 0, to: height, by: stepY) {
            for x in stride(from: 0, to: width, by: stepX) {
                guard let color = srgbColor(in: bitmap, x: x, y: y) else { continue }
                let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                totalLuminance += luminance
                samples += 1
            }
        }

        return samples > 0 ? totalLuminance / Double(samples) : 0
    }

    func pixelDiffRatio(between first: NSBitmapImageRep, and second: NSBitmapImageRep) -> Double {
        let width = min(first.pixelsWide, second.pixelsWide)
        let height = min(first.pixelsHigh, second.pixelsHigh)
        guard width > 0, height > 0 else { return 1.0 }

        var changed = 0
        var total = 0
        let stepX = max(1, width / 64)
        let stepY = max(1, height / 64)

        for y in stride(from: 0, to: height, by: stepY) {
            for x in stride(from: 0, to: width, by: stepX) {
                guard let c1 = srgbColor(in: first, x: x, y: y),
                      let c2 = srgbColor(in: second, x: x, y: y) else { continue }
                let delta = abs(c1.redComponent - c2.redComponent)
                    + abs(c1.greenComponent - c2.greenComponent)
                    + abs(c1.blueComponent - c2.blueComponent)
                if delta > 0.03 {
                    changed += 1
                }
                total += 1
            }
        }
        return total > 0 ? Double(changed) / Double(total) : 0.0
    }

    func waitForCondition(
        timeout: TimeInterval = 5.0,
        description: String = "condition",
        pollIntervalMilliseconds: UInt64 = 25,
        condition: @escaping () -> Bool
    ) async -> Bool {
        _ = description
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(pollIntervalMilliseconds))
        }
        return condition()
    }

    private func enforceNonIntrusive(_ window: NSWindow) {
        // Only re-order windows that are still up: re-ordering a window the action just closed shows it again.
        if AereAppController.shared.launchOptions.isNonIntrusiveTesting, window.isVisible {
            window.orderBack(nil)
            if NSApp.isActive {
                NSApp.deactivate()
            }
        }
    }
}

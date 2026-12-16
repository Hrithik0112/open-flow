import Foundation
import AppKit

enum Accessibility {
    struct Target {
        let bundleId: String?
        let pid: pid_t
        let element: AXUIElement
    }

    static func focusedTarget() -> Target? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let application = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        return Target(bundleId: app.bundleIdentifier, pid: app.processIdentifier, element: element)
    }

    static func stillFocused(_ target: Target) -> Bool {
        guard let current = focusedTarget(), current.pid == target.pid else { return false }
        return CFEqual(current.element, target.element)
    }

    static func isTrusted() -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options: [CFString: Any] = [key: false]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
}

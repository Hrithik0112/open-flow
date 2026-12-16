import Foundation
import AppKit
import CoreGraphics

enum Injector {
    private static let maxTextBytes = 2 * 1024 * 1024
    private static var pendingRestore: DispatchWorkItem?
    private static var savedClipboard: (changeCount: Int, items: [[NSPasteboard.PasteboardType: Data]])?

    static func paste(_ text: String, into target: Accessibility.Target?) {
        guard !text.isEmpty else { return }
        guard text.utf8.count < maxTextBytes else {
            IPC.send(.error(code: "inject.failed", message: "Transcript too large (>2 MB)."))
            return
        }
        guard let target, Accessibility.stillFocused(target) else {
            IPC.send(.error(code: "inject.failed", message: "The original text field is no longer available. If history is enabled, you can copy the transcript from History."))
            return
        }

        let pasteboard = NSPasteboard.general
        restoreClipboard()
        let saved = snapshotPasteboard(pasteboard)

        pasteboard.clearContents()
        let didWrite = pasteboard.setString(text, forType: .string)
        savedClipboard = (pasteboard.changeCount, saved)
        guard didWrite, Accessibility.stillFocused(target), sendCommandV(to: target.pid) else {
            restoreClipboard()
            IPC.send(.error(code: "inject.failed", message: "Could not paste in the original text field. If history is enabled, you can copy the transcript from History."))
            return
        }

        let restore = DispatchWorkItem {
            restoreClipboard()
        }
        pendingRestore = restore
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: restore)
    }

    static func restoreClipboard() {
        pendingRestore?.cancel()
        pendingRestore = nil
        guard let saved = savedClipboard else { return }
        savedClipboard = nil
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount == saved.changeCount else { return }
        restorePasteboard(pasteboard, saved: saved.items)
    }

    private static func snapshotPasteboard(_ pb: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        var snapshots: [[NSPasteboard.PasteboardType: Data]] = []
        guard let items = pb.pasteboardItems else { return snapshots }
        for item in items {
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            snapshots.append(dict)
        }
        return snapshots
    }

    private static func restorePasteboard(_ pb: NSPasteboard, saved: [[NSPasteboard.PasteboardType: Data]]) {
        pb.clearContents()
        let items = saved.map { dict -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in dict {
                item.setData(data, forType: type)
            }
            return item
        }
        if !items.isEmpty {
            pb.writeObjects(items)
        }
    }

    private static func sendCommandV(to pid: pid_t) -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        let vKey: CGKeyCode = 9 // "v"
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }
}

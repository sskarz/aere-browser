//
//  NSTextView+ListContinuation.swift
//  Aere Browser
//

import AppKit

extension NSTextView {
    /// A new line (⇧Return / ⌥Return) that continues the list the caret is in (`ListContinuation`), or inserts a plain
    /// newline directly (never delegating through `insertNewlineIgnoringFieldEditor`), as one ⌘Z step.
    func insertNewlineContinuingList() {
        guard isEditable, !hasMarkedText() else { return }
        let range = selectedRange()
        let length = (string as NSString).length
        guard range.location != NSNotFound, NSMaxRange(range) <= length else { return }
        guard let step = ListContinuation(newLineIn: string, selection: range) else {
            breakUndoCoalescing()
            undoManager?.beginUndoGrouping()
            defer {
                undoManager?.endUndoGrouping()
                breakUndoCoalescing()
            }
            insertText("\n", replacementRange: range)
            scrollRangeToVisible(selectedRange())
            return
        }
        breakUndoCoalescing()
        undoManager?.beginUndoGrouping()
        defer {
            undoManager?.endUndoGrouping()
            breakUndoCoalescing()
        }
        // The new line goes in first, so ⌘Z takes it out last and leaves the caret there.
        for change in step.changes {
            let before = string
            insertText(change.replacement, replacementRange: change.range)
            // Refused (a delegate's say, a length limit): the places after it would be wrong.
            guard string != before else { return }
        }
        setSelectedRange(NSRange(location: step.caret, length: 0))
        scrollRangeToVisible(selectedRange())
    }
}

//
//  NSTextView+ListContinuation.swift
//  Aere Browser
//

import AppKit

extension NSTextView {
    /// A new line (⇧Return) that continues the list the caret is in (`ListContinuation`), one ⌘Z step.
    func insertNewlineContinuingList() {
        guard isEditable, !hasMarkedText(),
              let step = ListContinuation(newLineIn: string, selection: selectedRange()) else {
            insertNewlineIgnoringFieldEditor(nil)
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

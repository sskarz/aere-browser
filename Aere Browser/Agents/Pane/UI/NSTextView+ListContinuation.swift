//
//  NSTextView+ListContinuation.swift
//  Aere Browser
//

import AppKit

extension NSTextView {
    /// A new line (⇧Return) that continues the list the caret is in (`ListContinuation`), one ⌘Z step.
    func insertNewlineContinuingList() {
        guard !hasMarkedText(), let edit = ListContinuation(newLineIn: string, selection: selectedRange()) else {
            insertNewlineIgnoringFieldEditor(nil)
            return
        }
        breakUndoCoalescing()
        insertText(edit.replacement, replacementRange: edit.range)
        breakUndoCoalescing()
        setSelectedRange(NSRange(location: edit.caret, length: 0))
        scrollRangeToVisible(selectedRange())
    }
}

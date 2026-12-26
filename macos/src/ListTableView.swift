//
//  ListTableView.swift
//
//  The table every list in the app is built on. AppKit's own Home, End, Page Up
//  and Page Down only scroll: the selection stays put, so with VoiceOver nothing
//  seems to happen. Here they move the selection, as they do in a Windows list,
//  and Command+Up/Down do what Home/End do for keyboards without those keys.
//

import AppKit

class ListTableView: NSTableView {
    /// Fired when trying to move past the top/bottom of the list.
    var onBoundary: (() -> Void)?

    private enum JumpKey {
        static let home: UInt16 = 115
        static let end: UInt16 = 119
        static let pageUp: UInt16 = 116
        static let pageDown: UInt16 = 121
        static let upArrow: UInt16 = 126
        static let downArrow: UInt16 = 125
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (event.keyCode, mods) {
        case (JumpKey.home, []), (JumpKey.upArrow, .command): moveSelection(to: 0)
        case (JumpKey.end, []), (JumpKey.downArrow, .command): moveSelection(to: numberOfRows - 1)
        case (JumpKey.pageUp, []): moveSelection(to: selectedRow - rowsPerPage)
        case (JumpKey.pageDown, []): moveSelection(to: selectedRow + rowsPerPage)
        default: super.keyDown(with: event)
        }
    }

    /// Select a row, clamped to the list, the way the arrow keys would: the
    /// delegate hears about it and VoiceOver reads the row.
    private func moveSelection(to row: Int) {
        guard numberOfRows > 0 else { onBoundary?(); return }
        let target = max(0, min(numberOfRows - 1, row))
        guard target != selectedRow else { onBoundary?(); return }
        selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
        scrollRowToVisible(target)
    }

    /// How many rows fit on screen, less one so a page keeps a row of context.
    private var rowsPerPage: Int { max(1, rows(in: visibleRect).length - 1) }
}

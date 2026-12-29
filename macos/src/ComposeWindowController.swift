//
//  ComposeWindowController.swift
//
//  Compose a new post, reply, quote, or edit. Matches the Windows compose
//  dialog: reply-recipient checklist, content warning, visibility, language,
//  poll, scheduling, and media attachments with alt text — each shown only when
//  the account/mode supports it (from compose_context.features). The core
//  composes all text and options; this gathers a `draft` and sends `post`.
//

import AppKit
import UniformTypeIdentifiers

@MainActor
final class ComposeWindowController: NSWindowController, NSTextViewDelegate, NSTableViewDataSource,
    NSTableViewDelegate, NSTextFieldDelegate {
    private let state: AppState
    private let context: ComposeContext

    private let textView = ComposeTextView()
    private let cwField = NSTextField()
    private let counter = NSTextField(labelWithString: "")
    private let sendButton = NSButton()

    // Optional sections (built only when the feature applies).
    private var participantChecks: [(String, NSButton)] = []   // acct, checkbox
    private let visibilityPopup = NSPopUpButton()
    private var showVisibility = false
    private let languagePopup = NSPopUpButton()
    private var languages: [ComposeLanguage] = []

    private let pollCheck = NSButton(checkboxWithTitle: "Add a poll", target: nil, action: nil)
    private var pollOptionFields: [NSTextField] = []
    private let pollMultiple = NSButton(checkboxWithTitle: "Allow multiple choices", target: nil, action: nil)
    private let pollDuration = NSPopUpButton()
    private var pollViews: [NSView] = []
    private let pollDurations: [(String, Int)] = [
        ("5 minutes", 300), ("30 minutes", 1800), ("1 hour", 3600), ("6 hours", 21600),
        ("1 day", 86400), ("3 days", 259200), ("7 days", 604800),
    ]

    private let scheduleCheck = NSButton(checkboxWithTitle: "Schedule for later", target: nil, action: nil)
    private let schedulePicker = NSDatePicker()

    private var mentionPicker: MentionPickerWindowController?

    private struct Attachment { let filename: String; let mime: String; var alt: String; let data: String }
    private var attachments: [Attachment] = []
    private let attachmentTable = NSTableView()
    private let altField = NSTextField()
    private var showMedia = false

    /// Holds unsent work from a post that failed (issue 42), so closing always asks.
    private var unsent: Bool
    /// A post from this sheet failed; the core reopens the composer for it next.
    private var awaitingReopen = false
    private var posting = false // a post from this sheet is on its way

    init(state: AppState, context: ComposeContext) {
        self.state = state
        self.context = context
        self.languages = context.languages ?? []
        self.unsent = context.unsent ?? false
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 620),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered,
                              defer: false)
        super.init(window: window)
        window.title = context.title ?? "New Post"
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func beginSheet(for parent: NSWindow, completion: @escaping () -> Void) {
        state.onPostResult = { [weak self] ok in
            guard let self else { return }
            // The result reaches whichever sheet is up; only one that sent counts.
            let sent = self.posting
            self.posting = false
            if ok {
                self.dismiss()
            } else { // allow retry
                self.sendButton.isEnabled = true
                if sent { self.awaitingReopen = true }
            }
        }
        parent.beginSheet(window!) { _ in
            self.state.onPostResult = nil
            completion()
        }
        window?.makeFirstResponder(textView)
        // Reopened because the post failed: say why once the sheet is up, then land
        // back in the text (issue 42).
        if let error = context.error, !error.isEmpty {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.showFailure(title: self.context.errorTitle, message: error)
            }
        }
    }

    /// The core reopened the composer for a post that failed while this sheet was
    /// still up (it stays open until the post goes through). Everything is still in
    /// it, so give the reason here rather than open a second composer. False when
    /// this sheet isn't the one whose post failed.
    func takeFailure(_ reopened: ComposeContext) -> Bool {
        guard awaitingReopen, let error = reopened.error, !error.isEmpty else { return false }
        awaitingReopen = false
        unsent = true
        showFailure(title: reopened.errorTitle, message: error)
        return true
    }

    /// The core's reason a post failed, then back to the post text.
    private func showFailure(title: String?, message: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if let title, !title.isEmpty {
            alert.messageText = title
            alert.informativeText = message
        } else {
            alert.messageText = message
        }
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window) { [weak self] _ in
            guard let self else { return }
            self.window?.makeFirstResponder(self.textView)
        }
    }

    func dismiss() {
        guard let window, let parent = window.sheetParent else { return }
        parent.endSheet(window)
    }

    private func feature(_ key: String) -> Bool { context.features?[key] ?? false }
    private var isEditing: Bool { context.mode == "edit" }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        var sections: [NSView] = []

        if let label = context.contextLabel, !label.isEmpty {
            let l = NSTextField(wrappingLabelWithString: label)
            l.textColor = .secondaryLabelColor
            l.setAccessibilityLabel(label)
            sections.append(l)
        }

        // Reply recipients (Mastodon): a checklist; the core mentions the checked.
        if let participants = context.replyParticipants, !participants.isEmpty {
            var views: [NSView] = [NSTextField(labelWithString: "Recipients:")]
            for p in participants {
                let title = p.displayName.isEmpty ? "@\(p.acct)" : "\(p.displayName) (@\(p.acct))"
                let box = NSButton(checkboxWithTitle: title, target: nil, action: nil)
                box.state = p.checked ? .on : .off
                participantChecks.append((p.acct, box))
                views.append(box)
            }
            let stack = NSStackView(views: views)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 2
            sections.append(stack)
        }

        if feature("content_warning") {
            cwField.placeholderString = "Content warning (optional)"
            cwField.setAccessibilityLabel("Content warning")
            if let cw = context.prefillCw { cwField.stringValue = cw }
            sections.append(cwField)
        }

        textView.isRichText = false
        textView.font = .systemFont(ofSize: 13)
        textView.delegate = self
        textView.enterToSend = context.enterToSend ?? false
        textView.onSend = { [weak self] in self?.send() }
        textView.onMention = { [weak self] in self?.mention() }
        textView.setAccessibilityLabel("Post text")
        if let prefill = context.prefillText {
            textView.string = prefill
            // Caret after the prefilled text (the @handle of a direct message, the
            // existing text of an edit), like the other front ends -- otherwise
            // typing lands in front of it.
            textView.setSelectedRange(NSRange(location: (prefill as NSString).length, length: 0))
        }
        let textScroll = NSScrollView()
        textScroll.documentView = textView
        textScroll.hasVerticalScroller = true
        textScroll.borderType = .bezelBorder
        textScroll.translatesAutoresizingMaskIntoConstraints = false
        textScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        sections.append(textScroll)

        counter.textColor = .secondaryLabelColor
        counter.font = .systemFont(ofSize: 11)
        sections.append(counter)
        updateCounter()

        // Visibility (Mastodon, not while editing).
        if feature("visibility"), !isEditing {
            showVisibility = true
            visibilityPopup.addItems(withTitles: ["Public", "Quiet public", "Followers", "Specific people"])
            visibilityPopup.selectItem(at: context.defaultVisibility ?? 0)
            visibilityPopup.setAccessibilityLabel("Visibility")
            sections.append(labeledRow("Visibility:", visibilityPopup))
        }

        // Language — not while editing: the core doesn't send the post's current
        // language, so we can't pre-select it, and sending a default would silently
        // re-tag the post. Editing therefore leaves the language unchanged.
        if !languages.isEmpty, !isEditing {
            languagePopup.addItems(withTitles: languages.map { $0.name })
            languagePopup.setAccessibilityLabel("Language")
            sections.append(labeledRow("Language:", languagePopup))
        }

        // Poll (Mastodon, not while editing).
        if feature("polls"), !isEditing {
            pollCheck.target = self
            pollCheck.action = #selector(togglePoll)
            sections.append(pollCheck)
            for i in 0..<4 {
                let f = NSTextField()
                f.placeholderString = "Choice \(i + 1)"
                f.setAccessibilityLabel("Poll choice \(i + 1)")
                pollOptionFields.append(f)
                pollViews.append(f)
            }
            pollMultiple.setAccessibilityLabel("Allow multiple choices")
            pollViews.append(pollMultiple)
            pollDuration.addItems(withTitles: pollDurations.map { $0.0 })
            pollDuration.selectItem(at: 4) // 1 day
            pollDuration.setAccessibilityLabel("Poll duration")
            pollViews.append(labeledRow("Duration:", pollDuration))
            let stack = NSStackView(views: pollViews)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 4
            sections.append(stack)
            setPollVisible(false)
        }

        // Schedule (Mastodon, not while editing).
        if feature("scheduling"), !isEditing {
            scheduleCheck.target = self
            scheduleCheck.action = #selector(toggleSchedule)
            sections.append(scheduleCheck)
            schedulePicker.datePickerElements = [.yearMonthDay, .hourMinute]
            schedulePicker.dateValue = Date(timeIntervalSinceNow: 3600)
            schedulePicker.minDate = Date()
            schedulePicker.setAccessibilityLabel("Scheduled time")
            schedulePicker.isHidden = true
            sections.append(schedulePicker)
        }

        // Media attachments (not while editing).
        if feature("media"), !isEditing {
            showMedia = true
            sections.append(NSTextField(labelWithString: "Attachments:"))
            attachmentTable.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("att")))
            attachmentTable.headerView = nil
            attachmentTable.dataSource = self
            attachmentTable.delegate = self
            attachmentTable.setAccessibilityLabel("Attachments")
            let attScroll = NSScrollView()
            attScroll.documentView = attachmentTable
            attScroll.hasVerticalScroller = true
            attScroll.borderType = .bezelBorder
            attScroll.translatesAutoresizingMaskIntoConstraints = false
            attScroll.heightAnchor.constraint(equalToConstant: 70).isActive = true
            sections.append(attScroll)
            altField.placeholderString = "Alt text for the selected attachment"
            altField.setAccessibilityLabel("Alt text")
            altField.target = self
            altField.action = #selector(commitAlt)
            altField.delegate = self // kept as it is typed; posting used to drop unconfirmed text
            let addBtn = NSButton(title: "Add…", target: self, action: #selector(addAttachment))
            addBtn.bezelStyle = .rounded
            let removeBtn = NSButton(title: "Remove", target: self, action: #selector(removeAttachment))
            removeBtn.bezelStyle = .rounded
            let mediaControls = NSStackView(views: [addBtn, removeBtn, altField])
            mediaControls.spacing = 8
            altField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
            sections.append(mediaControls)
        }

        // Buttons.
        sendButton.title = isEditing ? "Save" : "Post"
        sendButton.bezelStyle = .rounded
        sendButton.keyEquivalent = "\r"
        sendButton.keyEquivalentModifierMask = [.command]
        sendButton.target = self
        sendButton.action = #selector(sendAction)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        let mentionButton = NSButton(title: "Mention… (⌥A)", target: self, action: #selector(mentionAction))
        mentionButton.bezelStyle = .rounded
        let buttons = NSStackView(views: [mentionButton, NSView(), cancel, sendButton])
        buttons.spacing = 8
        sections.append(buttons)

        let form = NSStackView(views: sections)
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 10
        form.translatesAutoresizingMaskIntoConstraints = false

        // Full-width controls stretch to the form width.
        for v in [cwField, textScroll, counter] as [NSView] {
            v.leadingAnchor.constraint(equalTo: form.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: form.trailingAnchor).isActive = true
        }

        // Pin the form directly to the window (no wrapping scroll view — that
        // breaks VoiceOver navigation of the form). The window is resizable and
        // tall; optional sections collapse when hidden.
        content.addSubview(form)
        NSLayoutConstraint.activate([
            form.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            form.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            form.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            // The window grows when a section opens; without this a poll pushed Post
            // and Cancel off the bottom.
            form.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            buttons.leadingAnchor.constraint(equalTo: form.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: form.trailingAnchor),
        ])

        restoreFailedDraft()
    }

    /// Reopened after a failed post (issue 42): put back the rest of what had been
    /// entered -- each only where this composer offers that control. Runs after the
    /// Post button is built, so a restored schedule relabels it.
    private func restoreFailedDraft() {
        if let code = context.prefillLanguage, !isEditing,
           let i = languages.firstIndex(where: { $0.code == code }) {
            languagePopup.selectItem(at: i)
        }
        if let poll = context.prefillPoll, feature("polls"), !isEditing {
            for (field, option) in zip(pollOptionFields, poll.options) { field.stringValue = option }
            pollMultiple.state = poll.multiple ? .on : .off
            if let i = pollDurations.firstIndex(where: { $0.1 == poll.expiresInSeconds }) {
                pollDuration.selectItem(at: i)
            }
            pollCheck.state = .on
            setPollVisible(true)
        }
        if let at = context.prefillScheduledAt, feature("scheduling"), !isEditing {
            schedulePicker.dateValue = Date(timeIntervalSince1970: TimeInterval(at))
            scheduleCheck.state = .on
            toggleSchedule()
        }
        if showMedia, let media = context.prefillAttachments, !media.isEmpty {
            attachments = media.map {
                Attachment(filename: $0.filename, mime: $0.mime, alt: $0.alt, data: $0.data)
            }
            attachmentTable.reloadData()
        }
    }

    private func labeledRow(_ title: String, _ control: NSView) -> NSView {
        let row = NSStackView(views: [NSTextField(labelWithString: title), control])
        row.spacing = 8
        return row
    }

    // MARK: Poll / schedule toggles

    private func setPollVisible(_ on: Bool) { pollViews.forEach { $0.isHidden = !on } }
    @objc private func togglePoll() { setPollVisible(pollCheck.state == .on); updateCounter() }
    @objc private func toggleSchedule() {
        schedulePicker.isHidden = scheduleCheck.state != .on
        sendButton.title = scheduleCheck.state == .on ? "Schedule" : (isEditing ? "Save" : "Post")
    }

    // MARK: Media

    @objc private func addAttachment() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image, .movie, .audio]
        panel.beginSheetModal(for: window!) { [weak self] resp in
            guard resp == .OK, let self else { return }
            let firstNew = self.attachments.count
            for url in panel.urls {
                guard let data = try? Data(contentsOf: url) else { continue }
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                    ?? "application/octet-stream"
                self.attachments.append(Attachment(filename: url.lastPathComponent, mime: mime,
                                                    alt: "", data: data.base64EncodedString()))
            }
            self.attachmentTable.reloadData()
            if self.attachments.indices.contains(firstNew) { // so alt text has somewhere to go
                self.attachmentTable.selectRowIndexes(IndexSet(integer: firstNew),
                                                      byExtendingSelection: false)
            }
            self.updateCounter()
        }
    }
    @objc private func removeAttachment() {
        let row = attachmentTable.selectedRow
        guard attachments.indices.contains(row) else { return }
        attachments.remove(at: row)
        reloadKeepingSelection(attachmentTable)
        showAltForSelection()
        updateCounter()
    }
    @objc private func commitAlt() {
        let row = attachmentTable.selectedRow
        guard attachments.indices.contains(row) else { return }
        guard attachments[row].alt != altField.stringValue else { return }
        attachments[row].alt = altField.stringValue
        attachmentTable.reloadData(forRowIndexes: IndexSet(integer: row),
                                   columnIndexes: IndexSet(integer: 0))
    }
    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === altField { commitAlt() }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { attachments.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?,
                   row: Int) -> NSView? {
        let cell = reuseCell(tableView, NSUserInterfaceItemIdentifier("AttCell"))
        if attachments.indices.contains(row) {
            let a = attachments[row]
            let label = a.filename + (a.alt.isEmpty ? "  (no alt text)" : "  [alt set]")
            cell.textField?.stringValue = label
            cell.setAccessibilityLabel(label)
        }
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) { showAltForSelection() }
    private func showAltForSelection() {
        let row = attachmentTable.selectedRow
        altField.stringValue = attachments.indices.contains(row) ? attachments[row].alt : ""
    }

    // MARK: Counter

    func textDidChange(_ notification: Notification) { updateCounter() }
    private func updateCounter() {
        let count = textView.string.count
        if let max = context.maxChars {
            counter.stringValue = "\(count)/\(max)"
            counter.textColor = count > max ? .systemRed : .secondaryLabelColor
        } else {
            counter.stringValue = "\(count)"
        }
    }

    // MARK: Send

    @objc private func sendAction() { send() }
    @objc private func cancel() { cancelIfAllowed() }

    /// Closing throws away whatever has been written, so ask first -- but only when
    /// something has actually been typed. Visibility and language changes are not
    /// counted: changing a popup and closing is not lost work, and prompting for it
    /// would train people to dismiss the prompt without reading it. A composer holding
    /// a failed post's unsent work always counts (issue 42).
    private func cancelIfAllowed() {
        let bodyChanged = textView.string != (context.prefillText ?? "")
        let cwChanged = cwField.stringValue != (context.prefillCw ?? "")
        let dirty = unsent || bodyChanged || cwChanged || !attachments.isEmpty
        guard dirty, context.confirmDiscard ?? true, let window else {
            dismiss()
            return
        }
        let alert = NSAlert()
        alert.messageText = context.discardTitle ?? "Discard post?"
        alert.informativeText = context.discardText ?? ""
        // Keep Writing first, so it is the default button and a stray Return does not
        // throw the post away.
        alert.addButton(withTitle: "Keep Writing")
        alert.addButton(withTitle: context.discardOk ?? "Discard")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.dismiss() }
        }
    }

    // MARK: @-mention autocomplete

    @objc private func mentionAction() { mention() }
    private func mention() {
        guard let window else { return }
        let (range, word) = mentionWordUnderCaret()
        let picker = MentionPickerWindowController(state: state, initialQuery: word) { [weak self] acct in
            self?.insertMention(acct, replacing: range)
        }
        mentionPicker = picker
        picker.beginSheet(for: window) { [weak self] in self?.mentionPicker = nil }
    }

    /// The handle-like word ending at the caret, so completing replaces it.
    /// The whole handle-like word AROUND the caret. Scanning only backwards left the
    /// tail behind when the caret sat inside a half-typed handle ("@ali|ce" became
    /// "@alice ce"); FastSM scans both ways, bounded by whitespace.
    private func mentionWordUnderCaret() -> (NSRange, String) {
        let ns = textView.string as NSString
        let caret = textView.selectedRange().location
        func isHandleChar(_ index: Int) -> Bool {
            guard let scalar = UnicodeScalar(ns.character(at: index)) else { return false }
            let ch = Character(scalar)
            return ch.isLetter || ch.isNumber || "_.-@".contains(ch)
        }
        var start = caret
        while start > 0, isHandleChar(start - 1) { start -= 1 }
        var end = caret
        while end < ns.length, isHandleChar(end) { end += 1 }
        let range = NSRange(location: start, length: end - start)
        var word = ns.substring(with: range)
        if word.hasPrefix("@") { word.removeFirst() }
        return (range, word)
    }

    private func insertMention(_ acct: String, replacing range: NSRange) {
        let ns = textView.string as NSString
        // A space only where there isn't one already, so completing mid-sentence
        // doesn't leave a double space behind.
        let after = range.location + range.length
        var spaceFollows = false
        if after < ns.length, let scalar = UnicodeScalar(ns.character(at: after)) {
            spaceFollows = Character(scalar).isWhitespace
        }
        let insertion = "@\(acct)" + (spaceFollows ? "" : " ")
        if textView.shouldChangeText(in: range, replacementString: insertion) {
            textView.replaceCharacters(in: range, with: insertion)
            textView.didChangeText()
        }
        updateCounter()
        window?.makeFirstResponder(textView)
    }

    private func send() {
        let text = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty else {
            window?.makeFirstResponder(textView)
            NSSound.beep()
            return
        }

        var draft: [String: Any] = ["text": textView.string]
        if feature("content_warning") {
            let cw = cwField.stringValue.trimmingCharacters(in: .whitespaces)
            if !cw.isEmpty { draft["spoiler_text"] = cw }
        }
        let mentions = participantChecks.filter { $0.1.state == .on }.map { $0.0 }
        if !mentions.isEmpty { draft["mentions"] = mentions }
        if showVisibility { draft["visibility"] = visibilityPopup.indexOfSelectedItem }
        if !languages.isEmpty, languages.indices.contains(languagePopup.indexOfSelectedItem) {
            draft["language"] = languages[languagePopup.indexOfSelectedItem].code
        }
        if pollCheck.state == .on {
            let options = pollOptionFields.map { $0.stringValue.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard options.count >= 2 else { // go to the first empty choice, not just a beep
                window?.makeFirstResponder(pollOptionFields.first {
                    $0.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
                })
                NSSound.beep()
                return
            }
            draft["poll"] = [
                "options": options,
                "multiple": pollMultiple.state == .on,
                "expires_in_seconds": pollDurations[pollDuration.indexOfSelectedItem].1,
            ]
        }
        if scheduleCheck.state == .on {
            draft["scheduled_at"] = Int(schedulePicker.dateValue.timeIntervalSince1970)
        }
        if !attachments.isEmpty {
            draft["attachments"] = attachments.map { a in
                ["filename": a.filename, "mime": a.mime, "alt": a.alt, "data": a.data]
            }
        }
        switch context.mode {
        case "reply":
            if let id = context.replyToId { draft["reply_to_id"] = id }
            if let url = context.replyToUrl { draft["reply_to_url"] = url }
        case "quote":
            if let id = context.quotedStatusId { draft["quoted_status_id"] = id }
            if let cid = context.quotedStatusCid { draft["quoted_status_cid"] = cid }
            if let url = context.quotedStatusUrl { draft["quoted_status_url"] = url }
        default:
            break
        }
        posting = true
        state.post(draft: draft, editId: isEditing ? context.editId : nil)
        sendButton.isEnabled = false
    }
}

/// A multi-line text box in a form: Tab moves to the next control, as it does on
/// Windows, instead of typing a tab and trapping the keyboard (Option+Tab still types one).
class FormTextView: NSTextView {
    // AppKit gives the scroll view a place in the Tab order too: sometimes just before
    // the text box, sometimes instead of it. Go on from whichever one leads out.
    override func insertTab(_ sender: Any?) {
        let scroll: NSView = enclosingScrollView ?? self
        let leadsOut = scroll.nextValidKeyView.map { !$0.isDescendant(of: scroll) } ?? false
        window?.selectKeyView(following: leadsOut ? scroll : self)
    }
    override func insertBacktab(_ sender: Any?) {
        window?.selectKeyView(preceding: enclosingScrollView ?? self)
    }
}

/// A text view that sends on Return or ⌘Return depending on the user's
/// "Return to send" preference (⇧Return always inserts a newline).
final class ComposeTextView: FormTextView {
    var enterToSend = false
    var onSend: (() -> Void)?
    var onMention: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // ⌥A — @-mention autocomplete (matches the Windows Alt+A shortcut).
        if event.modifierFlags.contains(.option), event.keyCode == 0 { onMention?(); return }
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn {
            let mods = event.modifierFlags
            if mods.contains(.command) { onSend?(); return }
            if enterToSend, !mods.contains(.shift) { onSend?(); return }
        }
        super.keyDown(with: event)
    }
}

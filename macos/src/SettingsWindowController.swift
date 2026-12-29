//
//  SettingsWindowController.swift
//
//  The preferences window: a toolbar-style tab view mirroring the Windows
//  settings pages (General, Timelines, Audio, Speech, Behavior, Advanced,
//  Updates, Confirmation). Each control reads from the core's settings and writes back
//  through update_settings, which the core applies live.
//
//  Deferred: the per-category reorderable "Speech Details" field lists — those
//  need human-readable field names that live in the core but aren't exposed over
//  the event bus yet (a small speech-catalog command would add them).
//

import AppKit

@MainActor
final class SettingsWindowController: NSWindowController {
    init(state: AppState) {
        let emojiOptions = [("Off", "none"), ("Unicode emoji", "unicode"),
                            ("Custom shortcodes", "mastodon"), ("Both", "both")]
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar

        func tab(_ title: String, _ symbol: String, _ build: (SettingsPane) -> Void) {
            let pane = SettingsPane(state: state)
            build(pane)
            pane.title = title // the window takes its title from the tab; without one it's "Untitled"
            let item = NSTabViewItem(viewController: pane)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            tabs.addTabViewItem(item)
        }

        tab("General", "gearshape") { p in
            p.checkbox("Return key sends the post (off: ⌘Return sends)",
                       key: "enter_to_send", default: false)
        }

        tab("Timelines", "list.bullet") { p in
            p.intRow("Cache limit (posts):", key: "cache_limit", default: 200, min: 0, max: 20000)
            p.popup("Auto-refresh:", options: [("Off", 0), ("Every 30 seconds", 30),
                                               ("Every minute", 60), ("Every 2 minutes", 120),
                                               ("Every 5 minutes", 300)],
                    key: "auto_refresh_seconds", default: 60)
            p.checkbox("Live streaming", key: "streaming_enabled", default: true)
            p.checkbox("Show mentions in Notifications",
                       key: "show_mentions_in_notifications", default: true)
            p.checkbox("Reverse order (newest posts at the bottom)",
                       key: "reverse_timelines", default: false)
            p.checkbox("Automatically load older posts", key: "auto_load_older", default: true)
            p.checkbox("Sync home position with the server (Mastodon)",
                       key: "sync_home_position", default: false)
            p.checkbox("Show the account and server in the window title",
                       key: "show_account_in_title", default: true)
            p.button("Movement Units…") { [weak p] in p?.openMovementUnits() }
        }

        tab("Audio", "speaker.wave.2") { p in
            p.checkbox("Play sounds", key: "sounds_enabled", default: true)
            p.checkbox("Play a sound at the top/bottom of a list",
                       key: "boundary_sound", default: true)
            p.popup("Soundpack:", options: state.soundpacks.map { ($0, $0) },
                    key: "soundpack", default: "Default")
            p.slider("Sound effect volume:", key: "sound_volume", default: 100, min: 0, max: 100)
            p.slider("Media volume:", key: "media_volume", default: 100, min: 0, max: 100)
            // "System default" is the empty setting. A saved device that isn't
            // connected right now stays in the list, so opening Settings doesn't
            // quietly reset the choice.
            func deviceOptions(_ devices: [String], _ current: String) -> [(String, String)] {
                var options = [("System default", "")]
                options += devices.map { ($0, $0) }
                if !current.isEmpty, !devices.contains(current) {
                    options.append(("\(current) (not connected)", current))
                }
                return options
            }
            p.popup("Sound effects device:",
                    options: deviceOptions(state.soundDevices,
                                           state.settingsRaw["sound_device"] as? String ?? ""),
                    key: "sound_device", default: "")
            p.popup("Media device:",
                    options: deviceOptions(AudioDevices.outputNames(),
                                           state.settingsRaw["media_device"] as? String ?? ""),
                    key: "media_device", default: "")
            p.button("Open Soundpacks Folder") {
                let dir = state.configDir.appendingPathComponent("soundpacks", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                NSWorkspace.shared.open(dir)
            }
        }

        tab("Earcons", "waveform") { p in
            p.checkbox("Image (post has an image)", key: "earcon_image", default: true)
            p.checkbox("Media (post has video, audio, or a GIF)", key: "earcon_media", default: true)
            p.checkbox("Mention (post mentions you)", key: "earcon_mention", default: true)
            p.checkbox("Pinned (post is pinned to a profile)", key: "earcon_pinned", default: true)
            p.checkbox("Poll (post has a poll)", key: "earcon_poll", default: true)
        }

        tab("Speech", "text.bubble") { p in
            p.popup("Content warnings:", options: [("Hide post text", "hide"),
                                                   ("Show warning, then text", "show"),
                                                   ("Ignore warning", "ignore")],
                    key: "cw_mode", default: "hide")
            p.popup("Remove emoji from posts:", options: emojiOptions,
                    key: "post_emoji_removal", default: "none")
            p.popup("Remove emoji from names:", options: emojiOptions,
                    key: "name_emoji_removal", default: "none")
            p.intRow("Max usernames read per post (0 = all):",
                     key: "max_usernames_in_post", default: 0, min: 0, max: 20)
            p.checkbox("Speak absolute times", key: "absolute_time", default: false)
            p.button("Post Fields…") { [weak p] in
                p?.openSpeechDetail("Speech Details — Posts", category: "status")
            }
            p.button("User Fields…") { [weak p] in
                p?.openSpeechDetail("Speech Details — Users", category: "user")
            }
            p.button("Notification Fields…") { [weak p] in
                p?.openSpeechDetail("Speech Details — Notifications", category: "notification")
            }
            p.button("Auto-read Fields…") { [weak p] in
                p?.openSpeechDetail("Speech Details — Auto-read", category: "autoread")
            }
            p.button("Copy Fields — Posts…") { [weak p] in
                p?.openSpeechDetail("Copy Details — Posts", category: "copy_status")
            }
            p.button("Copy Fields — Users…") { [weak p] in
                p?.openSpeechDetail("Copy Details — Users", category: "copy_user")
            }
            p.button("Copy Fields — Notifications…") { [weak p] in
                p?.openSpeechDetail("Copy Details — Notifications", category: "copy_notification")
            }
        }

        // The actions that make sense as a single Enter / secondary interact.
        let postActions = [("View post info", "post_info"), ("View thread", "thread"),
                           ("Reply", "reply"), ("Quote", "quote"), ("Favorite", "favorite"),
                           ("Boost", "boost"), ("Bookmark", "bookmark"), ("Play media", "play_media"),
                           ("Open links", "links"), ("Open in browser", "browser"), ("Copy", "copy")]
        tab("Behavior", "hand.tap") { p in
            p.popup("Enter on a post:", options: postActions,
                    key: "enter_post_action", default: "post_info")
            p.popup("Enter on a user:", options: [("User actions", "actions"),
                                                  ("View profile", "profile"),
                                                  ("View their timeline", "timeline")],
                    key: "enter_user_action", default: "actions")
            p.popup("Secondary action:", options: postActions,
                    key: "secondary_post_action", default: "play_media")
            p.checkbox("Keep the media player in the background",
                       key: "media_background", default: false)
            p.checkbox("Move extra mentions to the end of replies",
                       key: "reply_mentions_at_end", default: false)
        }

        tab("Advanced", "wrench.and.screwdriver") { p in
            p.intRow("API pages per fetch:", key: "fetch_pages", default: 3, min: 1, max: 10)
        }

		tab("Updates", "arrow.down.circle") { p in
			let channels = [("Stable (version updates)", "stable"),
				("Latest (every build)", "latest")]
			p.popup("Update channel:", options: channels,
				key: "update_branch", default: "stable")
			p.checkbox("Check for updates automatically",
				key: "check_updates_on_startup", default: true)
			let intervals = [("Only when FastSMRW starts", 0), ("Every hour", 1),
				("Every 6 hours", 6), ("Every 12 hours", 12), ("Every day", 24), ("Every week", 168)]
			p.popup("Check every:", options: intervals, key: "update_check_hours", default: 0)
			p.checkbox("Install updates without asking",
				key: "update_auto_install", default: false)
			p.label("Stable offers versioned releases. Latest follows new builds from main.")
			p.label("Use Application > Check for Updates to check now.")
		}

        tab("FastPlay", "play.circle") { p in
            p.label("The media player is FastPlay's. Its settings (tempo, pitch and rate, and the "
                + "effects with all their settings) can be brought over from FastPlay, saved, or reset.")
            p.button("Effects…") { PlayerEffectsWindow.open(state: state) }
            p.button("Import Settings from FastPlay.ini…") { PlayerSettingsFiles.importSettings(state: state) }
            p.button("Export Player Settings…") { PlayerSettingsFiles.exportSettings(state: state) }
            p.button("Reset Player Settings") { PlayerSettingsFiles.resetSettings(state: state) }
            p.label("These take effect at once. FastPlay keeps its settings in "
                + "~/Library/Application Support/FastPlay/FastPlay.ini.")
        }

        tab("Confirmation", "checkmark.shield") { p in
            p.checkbox("Confirm boost", key: "confirm_boost", default: false)
            p.checkbox("Confirm un-boost", key: "confirm_unboost", default: false)
            p.checkbox("Confirm favorite", key: "confirm_favorite", default: false)
            p.checkbox("Confirm un-favorite", key: "confirm_unfavorite", default: false)
            p.checkbox("Confirm clearing a timeline", key: "confirm_clear_timeline", default: true)
            p.checkbox("Confirm follow", key: "confirm_follow", default: false)
            p.checkbox("Confirm unfollow", key: "confirm_unfollow", default: false)
            p.checkbox("Confirm block", key: "confirm_block", default: true)
            p.checkbox("Confirm un-block", key: "confirm_unblock", default: false)
            p.checkbox("Confirm deleting a post", key: "confirm_delete_post", default: true)
            p.checkbox("Confirm discarding a post you are writing",
                       key: "confirm_discard_post", default: true)
        }

        let window = NSWindow(contentViewController: tabs)
        window.title = "Settings"
        window.styleMask = [.titled, .closable]
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// A single settings tab: a vertical stack of controls that read the core's
/// settings and write changes back through `AppState.updateSettings`.
@MainActor
final class SettingsPane: NSViewController {
    private let state: AppState
    private let stack = NSStackView()
    private var handlers: [ObjectIdentifier: (NSControl) -> Void] = [:]
    private var speechDetailController: SpeechDetailsWindowController?
    private var movementUnitsController: MovementUnitsWindowController?

    init(state: AppState) {
        self.state = state
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor),
            // Wide enough for every tab in the toolbar.
            container.widthAnchor.constraint(greaterThanOrEqualToConstant: 740),
        ])
        view = container
    }

    // MARK: Value access

    private func boolVal(_ key: String, _ def: Bool) -> Bool { state.settingsRaw[key] as? Bool ?? def }
    private func intVal(_ key: String, _ def: Int) -> Int {
        (state.settingsRaw[key] as? NSNumber)?.intValue ?? def
    }
    private func strVal(_ key: String, _ def: String) -> String {
        state.settingsRaw[key] as? String ?? def
    }

    @objc private func controlChanged(_ sender: NSControl) {
        handlers[ObjectIdentifier(sender)]?(sender)
    }

    // MARK: Control builders

    func checkbox(_ title: String, key: String, default def: Bool) {
        let button = NSButton(checkboxWithTitle: title, target: self,
                              action: #selector(controlChanged(_:)))
        button.state = boolVal(key, def) ? .on : .off
        handlers[ObjectIdentifier(button)] = { [weak self] s in
            let on = (s as? NSButton)?.state == .on
            self?.state.updateSettings { $0[key] = on }
        }
        stack.addArrangedSubview(button)
    }

    func popup<Value: Equatable>(_ title: String, options: [(String, Value)], key: String,
                                 default def: Value) {
        let popup = NSPopUpButton()
        popup.addItems(withTitles: options.map { $0.0 })
        popup.target = self
        popup.action = #selector(controlChanged(_:))
        popup.setAccessibilityLabel(title)
        let current = currentValue(key: key, default: def)
        if let index = options.firstIndex(where: { $0.1 == current }) {
            popup.selectItem(at: index)
        }
        handlers[ObjectIdentifier(popup)] = { [weak self] s in
            guard let p = s as? NSPopUpButton, options.indices.contains(p.indexOfSelectedItem)
            else { return }
            let value = options[p.indexOfSelectedItem].1
            self?.state.updateSettings { $0[key] = value }
        }
        stack.addArrangedSubview(labeledRow(title, popup))
    }

    func intRow(_ title: String, key: String, default def: Int, min: Int, max: Int) {
        let value = intVal(key, def)
        let field = NSTextField(string: String(value))
        field.alignment = .right
        field.setAccessibilityLabel(title)
        field.widthAnchor.constraint(equalToConstant: 80).isActive = true
        let stepper = NSStepper()
        stepper.minValue = Double(min)
        stepper.maxValue = Double(max)
        stepper.increment = 1
        stepper.integerValue = value
        stepper.valueWraps = false
        stepper.setAccessibilityLabel(title)
        stepper.target = self
        stepper.action = #selector(controlChanged(_:))
        field.target = self
        field.action = #selector(controlChanged(_:))

        // Parse digits only, and never display via integerValue: NSTextField
        // localizes NSNumber with grouping ("1,000"), and re-parsing that stops
        // at the comma (→ 1) — the same separator bug the Windows spin buddy
        // had, which silently capped values at 999.
        let parse: (String) -> Int? = { s in Int(s.filter { $0.isNumber }) }
        let apply: (Int) -> Void = { [weak self] v in
            let clamped = Swift.max(min, Swift.min(max, v))
            field.stringValue = String(clamped)
            stepper.integerValue = clamped
            self?.state.updateSettings { $0[key] = clamped }
        }
        handlers[ObjectIdentifier(stepper)] = { s in
            apply((s as? NSStepper)?.integerValue ?? def)
        }
        handlers[ObjectIdentifier(field)] = { s in
            guard let f = s as? NSTextField else { return }
            apply(parse(f.stringValue) ?? stepper.integerValue)
        }

        let row = NSStackView(views: [field, stepper])
        row.spacing = 4
        stack.addArrangedSubview(labeledRow(title, row))
    }

    func slider(_ title: String, key: String, default def: Int, min: Int, max: Int) {
        let slider = NSSlider(value: Double(intVal(key, def)), minValue: Double(min),
                              maxValue: Double(max), target: self,
                              action: #selector(controlChanged(_:)))
        slider.setAccessibilityLabel(title)
        slider.widthAnchor.constraint(equalToConstant: 200).isActive = true
        handlers[ObjectIdentifier(slider)] = { [weak self] s in
            let v = Int((s as? NSSlider)?.doubleValue ?? Double(def))
            self?.state.updateSettings { $0[key] = v }
        }
        stack.addArrangedSubview(labeledRow(title, slider))
    }

    /// Opens the reorderable "Speech Details" sheet for a category on the
    /// settings window. category ∈ status / user / notification.
    func openSpeechDetail(_ title: String, category: String) {
        guard state.speechCatalog != nil, let window = view.window else { NSSound.beep(); return }
        let controller = SpeechDetailsWindowController(state: state, category: category, title: title)
        speechDetailController = controller
        controller.beginSheet(for: window) { [weak self] in self?.speechDetailController = nil }
    }

    /// Opens the movement-units sheet (which units Option+Left/Right cycle,
    /// and their order).
    func openMovementUnits() {
        guard !state.movementCatalog.isEmpty, let window = view.window else {
            NSSound.beep()
            return
        }
        let controller = MovementUnitsWindowController(state: state)
        movementUnitsController = controller
        controller.beginSheet(for: window) { [weak self] in self?.movementUnitsController = nil }
    }

    func button(_ title: String, action: @escaping () -> Void) {
        let button = NSButton(title: title, target: self, action: #selector(controlChanged(_:)))
        button.bezelStyle = .rounded
        handlers[ObjectIdentifier(button)] = { _ in action() }
        stack.addArrangedSubview(button)
    }

	func label(_ text: String) {
		let label = NSTextField(wrappingLabelWithString: text)
		label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		stack.addArrangedSubview(label)
	}

    // MARK: Helpers

    private func currentValue<Value>(key: String, default def: Value) -> Value {
        if Value.self == String.self { return strVal(key, def as! String) as! Value }
        if Value.self == Int.self { return intVal(key, def as! Int) as! Value }
        return def
    }

    private func labeledRow(_ title: String, _ control: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.spacing = 10
        row.alignment = .firstBaseline
        return row
    }
}

/// Opens the Effects window, keeping it alive while it is on screen. A window of its
/// own rather than a sheet because the tabs are built before the settings controller
/// exists, so there is nothing to parent a sheet to from here.
@MainActor
enum PlayerEffectsWindow {
    private static var controller: EffectsWindowController?

    static func open(state: AppState) {
        // A fresh one each time it is opened from a closed state: the controller gives
        // up the catalog callback when its window closes, so reusing it would show a
        // window that never updates.
        if controller?.window?.isVisible != true {
            controller = EffectsWindowController(state: state)
        }
        controller?.window?.center()
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
    }
}

/// The FastPlay page's files: a FastPlay.ini to take the player's settings from,
/// one to write them to, and the reset. The core does the work.
@MainActor
enum PlayerSettingsFiles {
    static func importSettings(state: AppState) {
        let panel = NSOpenPanel()
        panel.title = "Import Settings from FastPlay.ini"
        panel.allowedFileTypes = ["ini"]
        panel.allowsOtherFileTypes = true
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            panel.directoryURL = support.appendingPathComponent("FastPlay", isDirectory: true)
        }
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            state.importPlayerSettings(from: url.path)
        }
    }

    static func exportSettings(state: AppState) {
        let panel = NSSavePanel()
        panel.title = "Export Player Settings"
        panel.nameFieldStringValue = "FastPlay player settings.ini"
        panel.allowedFileTypes = ["ini"]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            state.exportPlayerSettings(to: url.path)
        }
    }

    static func resetSettings(state: AppState) {
        let alert = NSAlert()
        alert.messageText = "Reset the player settings?"
        alert.informativeText = "The player's tempo, pitch, rate and effects go back to their defaults."
        alert.addButton(withTitle: "Reset")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { state.resetPlayerSettings() }
    }
}

//
//  ZAIPanel.swift
//  ZImager
//
//  The Grok picture panel under the image. Close hides it and keeps the
//  list. New Session clears that list. Submit writes a new photo beside
//  the one that is open.
//

import AppKit
import SwiftUI

struct ZAIPanel: View {
    @Bindable var session: ZAISession
    /// True when a still is open. Drawing the panel does not look up the flattened TIFF.
    var canSend: Bool
    var context: () -> ZAIApplyContext?
    var receive: (URL, Data, String?) -> Void
    var close: () -> Void
    @FocusState private var promptFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            controls
            Text(session.caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .help(session.caption)
            operations
            HStack(alignment: .bottom, spacing: 8) {
                prompt
                VStack(alignment: .trailing, spacing: 6) {
                    Button("Add Preset") { session.addPreset() }
                        .disabled(session.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("ZAI add preset")
                        .help("Adds the prompt to the preset list. A prompt already in the list is added again.")
                    applyButton
                }
            }
            if !session.note.isEmpty {
                Text(session.note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .accessibilityIdentifier("ZAI note")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 300)
        .background(ChromePalette.panel)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(ChromePalette.hairline)
                .frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ZAI panel")
        .sheet(isPresented: $session.showsSettings) {
            ZAISettingsSheet(session: session)
        }
        .onAppear {
            session.keepResolutionValid()
            session.refreshBalance()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            session.refreshBalance()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("ZAI")
                .font(.headline)
                .accessibilityIdentifier("ZAI title")
            Button("New Session") { session.newSession() }
                .disabled(session.busy || (session.operations.isEmpty && session.prompt.isEmpty && session.note.isEmpty))
                .accessibilityIdentifier("ZAI New Session")
                .help("Clears the list of operations. The Grok settings stay.")
            Text("Grok")
                .font(.headline)
                .accessibilityIdentifier("ZAI Grok")
            Text(session.balanceText)
                .font(.body)
                .lineLimit(1)
                .accessibilityIdentifier("ZAI balance")
                .help(session.balanceHelp)
            if session.balanceText == "—" || session.balanceText == "No key" {
                Text(session.balanceHelp)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .accessibilityIdentifier("ZAI balance reason")
            }
            Button("Add credits") {
                NSWorkspace.shared.open(ZAIBalance.consoleURL)
            }
            .accessibilityIdentifier("ZAI add credits")
            .help("Opens https://console.x.ai so you can add API credits. Log in and select the team named for you before you buy credits.")
            Spacer(minLength: 8)
            Button {
                session.refreshKeyStatus()
                session.showsSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("ZAI settings")
            .help("Grok API key, management key, and picture server. The management key is what shows the API credit balance.")
            Button {
                close()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("ZAI close")
            .help("Hides this panel. The list of operations stays until New Session.")
        }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Picker("Model", selection: $session.model) {
                ForEach(session.modelOptions, id: \.self) { name in
                    Text(name).tag(name)
                }
            }
            .frame(maxWidth: 320)
            .accessibilityIdentifier("ZAI model")
            Picker("Resolution", selection: $session.resolution) {
                ForEach(ZAIPricing.choices(for: session.model)) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 240)
            .accessibilityIdentifier("ZAI resolution")
            if session.showsQuality {
                Picker("Quality", selection: $session.quality) {
                    ForEach(ZAIQuality.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 180)
                .accessibilityIdentifier("ZAI quality")
            }
        }
        .onChange(of: session.model) { _, _ in session.savePreferences() }
        .onChange(of: session.resolution) { _, _ in session.savePreferences() }
        .onChange(of: session.quality) { _, _ in session.savePreferences() }
    }

    private var operations: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if session.operations.isEmpty {
                    Text("No changes yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(session.operations) { operation in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(operation.prompt)
                                    .font(.body)
                                    .lineLimit(3)
                                Text("Saved as \(operation.savedName)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .id(operation.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("ZAI operations")
            .onChange(of: session.operations.count) { _, _ in
                guard let last = session.operations.last else { return }
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }

    private var prompt: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Prompt")
                    .font(.headline)
                ZAIPromptPullDown(
                    prompts: session.savedPrompts,
                    choose: { text in
                        session.useSavedPrompt(text)
                        DispatchQueue.main.async { promptFocused = true }
                    },
                    remove: { session.removeSavedPrompt($0) }
                )
            }
            TextEditor(text: $session.prompt)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(alignment: .topLeading) {
                    if session.prompt.isEmpty {
                        Text("Type a change. Return submits. Shift-Return adds a line.")
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)
                            .padding(.leading, 10)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .focused($promptFocused)
                .accessibilityIdentifier("ZAI prompt")
                .onKeyPress(keys: [.return]) { press in
                    if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                        return .ignored
                    }
                    apply()
                    return .handled
                }
        }
        .frame(height: 88)
    }

    private var applyButton: some View {
        Group {
            if session.busy {
                Button("Stop") { session.stop() }
                    .keyboardShortcut(".")
                    .accessibilityIdentifier("ZAI stop")
            } else {
                Button("Submit") { apply() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend || session.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("ZAI apply")
                    .help("Sends this photo to Grok and saves the reply as a new file beside it.")
            }
        }
        .fixedSize(horizontal: true, vertical: true)
        .frame(minWidth: 118)
    }

    private func apply() {
        guard let context = context() else { return }
        session.apply(context: context, receive: receive)
    }
}

private struct ZAISettingsSheet: View {
    @Bindable var session: ZAISession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("ZAI")
                .font(.headline)
            Text("Grok API key")
                .font(.subheadline)
            SecureField("Key", text: $session.keyDraft)
                .accessibilityIdentifier("ZAI key")
            HStack {
                Button("Save Key") { session.saveKey() }
                    .disabled(session.keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("ZAI save key")
                Button("Clear Saved Key") { session.clearKey() }
                    .accessibilityIdentifier("ZAI clear key")
            }
            Text(session.keyStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("This key is only for ZAI. It is stored in the Keychain and is not written into the list of operations. ZChat keeps its own key. A chat subscription does not pay for this. The call uses API credits.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Grok management key")
                .font(.subheadline)
            SecureField("Management key", text: $session.billingKeyDraft)
                .accessibilityIdentifier("ZAI management key")
            HStack {
                Button("Save Management Key") { session.saveBillingKey() }
                    .disabled(session.billingKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("ZAI save management key")
                Button("Clear Management Key") { session.clearBillingKey() }
                    .accessibilityIdentifier("ZAI clear management key")
            }
            Text(session.billingKeyStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("The amount beside Grok is the API credit balance for the team that owns the picture key. A chat subscription is a different balance. Create the management key on that team:")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("1. Open https://console.x.ai and log in.\n2. Select the team named for you, the team that owns the API key.\n3. Click Management Keys, then Create management key.\n4. Set Billing to Read only. Leave every other group at No access. If Allowed IP Address shows 127.0.0.1/32, delete it and leave the field empty.\n5. Give the key a name and click Save.\n6. Copy the key. It is shown once. Keep a copy with the name you gave it.\n7. Paste it here and click Save Management Key.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("The balance then appears beside Grok. This key is stored in the Keychain and is not shown again. Apply still uses the picture key above.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Grok picture server")
                .font(.subheadline)
            TextField("Server", text: $session.server)
                .accessibilityIdentifier("ZAI server")
                .onChange(of: session.server) { _, _ in session.savePreferences() }
            Text("The picture server is https://api.x.ai/v1. If that host has no image route, use https://api.grok.com/v1.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 460)
        .onAppear { session.refreshKeyStatus() }
    }
}

/// Pull-down beside the Prompt label. A SwiftUI menu is one button per row, so the
/// trash can is its own hit target inside each menu item.
struct ZAIPromptPullDown: NSViewRepresentable {
    var prompts: [String]
    var choose: (String) -> Void
    var remove: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ZAISavedPromptButton {
        let button = ZAISavedPromptButton()
        button.title = "Add Preset to Prompt"
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.bezelStyle = .rounded
        button.setButtonType(.momentaryPushIn)
        button.imagePosition = .imageTrailing
        button.imageScaling = .scaleProportionallyDown
        if let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil) {
            button.image = chevron
        }
        button.setAccessibilityIdentifier("ZAI saved prompts")
        button.toolTip = "Adds a preset to the end of the prompt. The trash can removes it from the list."
        let coordinator = context.coordinator
        button.makeMenu = { [weak coordinator] in coordinator?.menu() ?? NSMenu() }
        return button
    }

    func updateNSView(_ button: ZAISavedPromptButton, context: Context) {
        context.coordinator.prompts = prompts
        context.coordinator.choose = choose
        context.coordinator.remove = remove
        button.isEnabled = !prompts.isEmpty
    }

    final class Coordinator {
        var prompts: [String] = []
        var choose: (String) -> Void = { _ in }
        var remove: (String) -> Void = { _ in }

        func menu() -> NSMenu {
            let menu = NSMenu()
            menu.autoenablesItems = false
            for prompt in prompts {
                let item = NSMenuItem()
                item.view = ZAIPromptMenuRow(
                    prompt: prompt,
                    onChoose: { [weak self] in self?.choose(prompt) },
                    onRemove: { [weak self] in self?.remove(prompt) }
                )
                menu.addItem(item)
            }
            return menu
        }
    }
}

final class ZAISavedPromptButton: NSButton {
    var makeMenu: () -> NSMenu = { NSMenu() }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        let built = makeMenu()
        guard built.numberOfItems > 0 else { return }
        // NSView.menu is the right-click menu. A left click has to open this one.
        // The panel sits at the bottom, so align the last row with the button and open upward.
        menu = built
        isHighlighted = true
        built.popUp(positioning: built.items.last, at: NSPoint(x: 0, y: bounds.maxY), in: self)
        isHighlighted = false
    }
}

/// One saved prompt. The text fills the box. The trash can only removes that row.
final class ZAIPromptMenuRow: NSView {
    static let rowWidth: CGFloat = 460
    private let trash = NSImageView()
    var onChoose: () -> Void
    var onRemove: () -> Void

    init(prompt: String, onChoose: @escaping () -> Void, onRemove: @escaping () -> Void) {
        self.onChoose = onChoose
        self.onRemove = onRemove
        let textWidth = Self.rowWidth - 46
        let font = NSFont.menuFont(ofSize: 0)
        let measured = (prompt as NSString).boundingRect(
            with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        let textHeight = max(ceil(measured.height), 16)
        let height = textHeight + 10
        super.init(frame: NSRect(x: 0, y: 0, width: Self.rowWidth, height: height))
        let label = NSTextField(wrappingLabelWithString: prompt)
        // wrappingLabelWithString uses Auto Layout and would draw nothing without constraints.
        label.translatesAutoresizingMaskIntoConstraints = true
        label.font = font
        label.textColor = .labelColor
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.cell?.truncatesLastVisibleLine = false
        label.preferredMaxLayoutWidth = textWidth
        label.frame = NSRect(x: 10, y: 5, width: textWidth, height: textHeight)
        let symbol = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        trash.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Remove \(prompt)")?
            .withSymbolConfiguration(symbol)
        trash.imageScaling = .scaleProportionallyDown
        trash.contentTintColor = .secondaryLabelColor
        trash.frame = NSRect(x: Self.rowWidth - 26, y: (height - 16) / 2, width: 16, height: 16)
        trash.toolTip = "Removes this prompt from the list."
        trash.setAccessibilityLabel("Remove \(prompt)")
        addSubview(label)
        addSubview(trash)
        toolTip = prompt
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(prompt)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { frame.size }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let local = superview?.convert(point, to: self) else { return nil }
        return bounds.contains(local) ? self : nil
    }

    override func viewWillDraw() {
        let highlighted = enclosingMenuItem?.isHighlighted == true
        (subviews.first as? NSTextField)?.textColor = highlighted ? .selectedMenuItemTextColor : .labelColor
        trash.contentTintColor = highlighted ? .selectedMenuItemTextColor : .secondaryLabelColor
        super.viewWillDraw()
    }

    override func draw(_ dirtyRect: NSRect) {
        if enclosingMenuItem?.isHighlighted == true {
            NSColor.selectedContentBackgroundColor.setFill()
            bounds.fill()
        }
        super.draw(dirtyRect)
    }

    override func mouseUp(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let removing = trash.frame.insetBy(dx: -6, dy: -8).contains(local)
        if removing {
            onRemove()
        } else {
            onChoose()
        }
        enclosingMenuItem?.menu?.cancelTracking()
    }
}

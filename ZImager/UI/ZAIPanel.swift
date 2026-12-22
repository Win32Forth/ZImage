//
//  ZAIPanel.swift
//  ZImager
//
//  The Grok picture panel under the image. Close hides it and keeps the
//  list. New Session clears that list. Apply writes a new photo beside
//  the one that is open.
//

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
                applyButton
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
            Spacer(minLength: 8)
            Button {
                session.refreshKeyStatus()
                session.showsSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("ZAI settings")
            .help("Grok API key and picture server.")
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
            Text("Prompt")
                .font(.headline)
            TextEditor(text: $session.prompt)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(alignment: .topLeading) {
                    if session.prompt.isEmpty {
                        Text("Type a change. Return applies. Shift-Return adds a line.")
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
                Button("Apply") { apply() }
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

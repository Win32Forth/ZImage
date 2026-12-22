import SwiftUI

/// The applications, Setup Edit Copy In, and Import Edited File. File and the context menus share this list.
/// Setup stays available. A checked application is a plain button when it can be chosen, so the menu does not leave it grey.
/// Import Edited File needs the open photograph.
struct EditInMenuButtons: View {
    @Bindable var model: EditorModel
    var appsEnabled: Bool
    var importEnabled: Bool
    var choose: (EditInApp) -> Void

    var body: some View {
        Group {
            ForEach(model.editInApps) { app in
                if appsEnabled {
                    Button(app.name) { choose(app) }
                } else {
                    Button(app.name) {}
                        .disabled(true)
                }
            }
            if !model.editInApps.isEmpty {
                Divider()
            }
            Button("Setup Edit Copy In…") { model.showEditInSetup() }
            if importEnabled {
                Button("Import Edited File…") { model.importEditedFile() }
            } else {
                Button("Import Edited File…") { model.importEditedFile() }
                    .disabled(true)
            }
        }
    }
}

/// Checks, removes, and adds the applications Edit Copy In offers.
struct EditInSetupPanel: View {
    @Bindable var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Setup Edit Copy In")
                .font(.system(size: 15, weight: .semibold))
                .accessibilityIdentifier("Setup Edit Copy In")
            Text("A checked application appears in the Edit Copy In menu. The trash can removes it from the list.")
                .font(.callout)
                .foregroundStyle(ChromePalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if model.editInRoster.isEmpty {
                Text("No applications are in Edit Copy In.")
                    .foregroundStyle(ChromePalette.muted)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.editInRoster) { app in
                            HStack(spacing: 8) {
                                Toggle(app.name, isOn: Binding(
                                    get: { app.enabled },
                                    set: { model.setEditInEnabled(app.bundleID, $0) }
                                ))
                                .toggleStyle(.checkbox)
                                Spacer(minLength: 8)
                                Button {
                                    model.removeEditInApp(app.bundleID)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Remove \(app.name)")
                                .help("Removes \(app.name) from Edit Copy In.")
                            }
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
            HStack {
                Button("Add Application…") { model.addEditInApp() }
                Spacer()
                Button("Done") { model.showsEditInSetup = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(ChromePalette.panel)
        .foregroundStyle(ChromePalette.ink)
    }
}

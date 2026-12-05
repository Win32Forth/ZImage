import SwiftUI

/// The notice that a newer ZImager is on GitHub, and the progress of Install.
struct AppUpdatePanel: View {
    @Bindable var updates: AppUpdateController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Update ZImager")
                .font(.system(size: 15, weight: .semibold))
                .accessibilityIdentifier("Update ZImager")
            message
                .font(.callout)
                .foregroundStyle(ChromePalette.ink)
                .fixedSize(horizontal: false, vertical: true)
            buttons
        }
        .padding(20)
        .frame(width: 460)
        .background(ChromePalette.panel)
        .foregroundStyle(ChromePalette.ink)
        .interactiveDismissDisabled(updates.busy)
    }

    @ViewBuilder
    private var message: some View {
        switch updates.phase {
        case .idle, .checking:
            Text("Looking for a newer ZImager on GitHub.")
        case .available(let version):
            VStack(alignment: .leading, spacing: 8) {
                Text("ZImager \(version) is available.")
                Text("Install downloads the disk image and checks Apple's signature. \(updates.placeNote)")
                Text("The server helper is left as it is.")
                    .foregroundStyle(ChromePalette.muted)
            }
        case .downloading(let fraction):
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: fraction)
                Text("Downloading the update. \(Int((fraction * 100).rounded()))%")
            }
        case .verifying:
            VStack(alignment: .leading, spacing: 8) {
                ProgressView()
                Text("Checking the signature.")
            }
        case .restarting:
            VStack(alignment: .leading, spacing: 8) {
                ProgressView()
                Text("Restarting ZImager.")
            }
        case .upToDate(let version):
            Text("ZImager \(version) is the current release.")
        case .failed(let message):
            Text(message)
        }
    }

    @ViewBuilder
    private var buttons: some View {
        HStack {
            switch updates.phase {
            case .available:
                Button("Install") { updates.install() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("Install Update")
                Spacer()
                Button("Later") { updates.dismiss() }
            case .checking, .downloading, .verifying:
                Spacer()
                Button("Cancel") { updates.dismiss() }
            case .restarting:
                Spacer()
            case .idle, .upToDate, .failed:
                Spacer()
                Button("Done") { updates.dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

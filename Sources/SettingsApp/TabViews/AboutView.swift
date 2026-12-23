import SwiftUI

/// Which build this is, who made it, and what it stands on. HAL ships rime-ice under
/// GPL-3.0, so every copy has to point its holder at the source (D20).
struct AboutView: View {
    let scheme: CandidateColorScheme

    @State private var isUninstalling = false
    @State private var isConfirming = false
    @State private var failure: String?

    private let installationContext = HALInstallationContext.live()

    private static let version = HALBundleVersion.read(from: Bundle.main.bundleURL)

    var body: some View {
        Page {
            HStack(spacing: 16) {
                HALMark()
                    .frame(width: 60, height: 60)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("HAL")
                            .font(.system(size: 24, weight: .semibold))
                        if let version = Self.version {
                            Text("\(version.shortVersion) (\(version.build))")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    ExternalLink(title: "Ding Zhong", url: "https://dingz.uk", scheme: scheme)
                }
            }
            Rows {
                source("HAL", licence: "MIT", url: "https://github.com/YaphetSf/HAL")
                source("rime-ice", licence: "GPL-3.0", url: "https://github.com/iDvel/rime-ice")
                source("librime", licence: "BSD-3-Clause", url: "https://github.com/rime/librime")
            }
            if installationContext.isRunningFromInstalledApp {
                Button("Uninstall HAL", role: .destructive) { isConfirming = true }
                    .buttonStyle(PaneButtonStyle())
                    .disabled(isUninstalling)
                    .overlay(alignment: .trailing) {
                        if isUninstalling {
                            ProgressView()
                                .controlSize(.small)
                                .offset(x: 28)
                                .accessibilityLabel("Uninstalling HAL")
                        }
                    }
            }
        }
        .confirmationDialog("Uninstall HAL?", isPresented: $isConfirming) {
            Button("Uninstall", role: .destructive, action: uninstall)
        } message: {
            Text("Your settings and words are kept.")
        }
        .alert("HAL was not uninstalled", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
        } message: {
            Text(failure ?? "")
        }
    }

    private func source(_ name: String, licence: String, url: String) -> some View {
        HStack(spacing: 16) {
            ExternalLink(title: name, url: url, scheme: scheme)
            Spacer(minLength: 0)
            Text(licence).foregroundStyle(.secondary)
        }
    }

    private func uninstall() {
        isUninstalling = true
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { [installationContext] in
                    try HALSystemInstaller.uninstall(context: installationContext)
                }.value
                // HAL takes itself off the list of input sources; this is for when macOS did not let it.
                if HALInputSourceStatus.isEnabled, let settings = URL(string: HALInputSourceStatus.keyboardSettingsURL) {
                    NSWorkspace.shared.open(settings)
                }
                NSApplication.shared.terminate(nil)
            } catch {
                failure = error.localizedDescription
                isUninstalling = false
            }
        }
    }
}

import AppKit
import SwiftUI

/// The app's icon, version and maker, any newer release, and the project's
/// page.
struct AboutTab: View {
    var body: some View {
        VStack(spacing: 12) {
            if let icon = Self.icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 128, height: 128)
                    .accessibilityHidden(true)
            }
            Text("A6700 Remote")
                .font(.title2.weight(.semibold))
            Text("Version \(AppInfo.version)")
                .foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
            Text("Photo, video, clips and power for a Sony A6700, from the Mac.")
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)
            Text("Based on Simple Camera Remote by @MarecekW · MIT License")
                .font(.callout)
                .foregroundStyle(Theme.textSecondary)

            VStack(spacing: 8) {
                Link(destination: AppInfo.repositoryURL) {
                    Label("View on GitHub", systemImage: "arrow.up.right.square")
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }

    private static let icon = AppInfo.icon
}

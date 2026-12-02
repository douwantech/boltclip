import AppKit
import SwiftUI

struct AboutView: View {
    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.2"
    }

    private var appIcon: NSImage {
        NSApp.applicationIconImage ?? NSImage(size: NSSize(width: 64, height: 64))
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: 76, height: 76)
                .shadow(color: .black.opacity(0.14), radius: 6, y: 2)

            VStack(spacing: 4) {
                Text("BoltClip")
                    .font(.system(size: 20, weight: .bold))
                Text("Version \(appVersion)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            Text("Fast, offline macOS menu bar clipboard history with Vision image OCR. Zero network requests, zero telemetry.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)

            Divider()
                .padding(.vertical, 2)

            VStack(spacing: 8) {
                linkRow(
                    title: "GitHub Repository",
                    subtitle: "douwantech/boltclip",
                    url: "https://github.com/douwantech/boltclip"
                )
                linkRow(
                    title: "BoltDisplay",
                    subtitle: "Turn an idle Mac into a 5K wired display",
                    url: "https://boltdisplay.com/"
                )
                linkRow(
                    title: "DouwanTech Homebrew Tap",
                    subtitle: "douwantech/homebrew-tap",
                    url: "https://github.com/douwantech/homebrew-tap"
                )
            }

            Divider()
                .padding(.vertical, 2)

            Text("MIT License · © 2026 DouwanTech")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 22)
        .frame(width: 360)
    }

    private func linkRow(title: String, subtitle: String, url: String) -> some View {
        Button {
            if let destination = URL(string: url) {
                NSWorkspace.shared.open(destination)
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

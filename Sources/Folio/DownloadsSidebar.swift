import AppKit
import FolioCore
import SwiftUI

@MainActor
struct DownloadsSidebar: View {
    @ObservedObject var workspace: Workspace
    @State private var downloads: [DownloadedWorkbook] = []
    @State private var unavailable = false
    @State private var scanning = false
    @State private var expanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if unavailable || !downloads.isEmpty {
                Button {
                    expanded.toggle()
                } label: {
                    HStack {
                        Text("RECENT DOWNLOADS")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.7)
                        Spacer()
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(FolioPalette.muted)
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Recent downloads")
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")

                if expanded {
                    if unavailable {
                        Text("Allow Downloads access in System Settings to see suggestions.")
                            .font(.system(size: 11))
                            .foregroundStyle(FolioPalette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 6)
                    } else {
                        ForEach(downloads) { download in
                            Button {
                                workspace.open(download.url)
                            } label: {
                                Label(download.url.lastPathComponent, systemImage: "arrow.down.circle")
                                    .font(.system(size: 12))
                                    .foregroundStyle(FolioPalette.ink)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 7)
                                    .frame(height: 25)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(workspace.busy != nil)
                            .help(download.url.lastPathComponent + " · " + download.addedAt.formatted(.relative(presentation: .named)))
                        }
                    }
                }
            }
        }
        .padding(.top, unavailable || !downloads.isEmpty ? 12 : 0)
        .task {
            await scan()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) }
                catch { return }
                if NSApplication.shared.isActive && !unavailable { await scan() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await scan() }
        }
    }

    private func scan() async {
        guard !scanning, let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        scanning = true
        defer { scanning = false }
        do {
            let recent = try await Task.detached(priority: .utility) {
                try RecentDownloads.workbooks(in: folder)
            }.value
            try Task.checkCancellation()
            downloads = recent
            unavailable = false
        } catch is CancellationError {
        } catch {
            let result = error as NSError
            if result.domain == NSCocoaErrorDomain && result.code == NSFileReadNoPermissionError {
                downloads = []
                unavailable = true
            }
        }
    }
}

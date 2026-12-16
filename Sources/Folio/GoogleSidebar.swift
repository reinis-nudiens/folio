import AppKit
import FolioCore
import SwiftUI

@MainActor
struct GoogleSidebar: View {
    private struct BrowseQuery: Hashable {
        let collection: GoogleSheetCollection
        let title: String
        let account: UUID
        let canBrowse: Bool
    }

    private struct BrowseRequest: Equatable {
        let query: BrowseQuery
        let refresh: UUID
    }

    private struct Listing {
        var files: [GoogleSpreadsheet] = []
        var nextPage: String?
        var incomplete = false
        var fetchedAt: Date?
    }

    @ObservedObject var workspace: Workspace
    @State private var collection = GoogleSheetCollection.recent
    @State private var search = ""
    @State private var link = ""
    @State private var refresh = UUID()
    @State private var activeRequest: BrowseRequest?
    @State private var listings: [BrowseQuery: Listing] = [:]
    @State private var lastAttempt: Date?
    @State private var loading = false
    @State private var loadError: Error?
    @State private var limit = 12
    @State private var pagingTask: Task<Void, Never>?
    @FocusState private var linkFocused: Bool

    private let refreshInterval: TimeInterval = 300

    private var query: BrowseQuery {
        BrowseQuery(collection: collection, title: search.trimmingCharacters(in: .whitespacesAndNewlines),
                    account: workspace.googleChange, canBrowse: workspace.googleCanBrowse)
    }

    private var request: BrowseRequest { BrowseRequest(query: query, refresh: refresh) }
    private var listing: Listing { listings[query] ?? Listing() }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            header
            if workspace.googleLinkRequest != nil { linkField }
            if let error = workspace.googleError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(FolioPalette.color("9E403E"))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            }

            if workspace.googleCanBrowse {
                collections
                searchField
            }
            if workspace.signingIn || !workspace.googleCanBrowse { connection }
            cachedRows
            if workspace.googleCanBrowse { results }
        }
        .padding(.top, 16)
        .padding(.bottom, 8)
        .task(id: request) { await loadFirst(request) }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
                if NSApplication.shared.isActive { refreshIfStale() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshIfStale()
        }
        .onChange(of: workspace.googleLinkRequest) {
            if workspace.googleLinkRequest != nil { linkFocused = true }
            else { link = "" }
        }
        .onDisappear { pagingTask?.cancel() }
    }

    private var header: some View {
        HStack(spacing: 3) {
            sectionHeading("GOOGLE SHEETS")
            Spacer()
            if workspace.googleCanBrowse {
                headerButton("arrow.clockwise", title: "Refresh Google listings", detail: refreshDetail) { refresh = UUID() }
                    .disabled(loading)
            }
            headerButton("plus", title: "Open Google Sheet by link") {
                if workspace.googleLinkRequest == nil { workspace.showGoogleLink() }
                else { workspace.hideGoogleLink() }
            }
            .disabled(workspace.busy != nil)
        }
        .padding(.horizontal, 6)
        .frame(height: 24)
    }

    private var linkField: some View {
        HStack(spacing: 5) {
            TextField("Google Sheets link or ID", text: $link)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5))
                .focused($linkFocused)
                .accessibilityLabel("Google Sheets link or ID")
                .onSubmit { openLink() }
                .onExitCommand { workspace.hideGoogleLink() }

            Button("Open", action: openLink)
                .controlSize(.small)
                .disabled(workspace.busy != nil || link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 4)
    }

    private var collections: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)], spacing: 4) {
            ForEach(GoogleSheetCollection.allCases) { group in
                let selected = collection == group
                Button { collection = group } label: {
                    Label(group.title, systemImage: symbol(for: group))
                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                        .foregroundStyle(selected ? FolioPalette.accent : FolioPalette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 7)
                        .frame(height: 25)
                        .background(selected ? FolioPalette.selection : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(GoogleSidebarPress())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 2)
        .accessibilityLabel("Google Sheets collections")
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(FolioPalette.muted)
            TextField("Search sheet titles", text: $search)
                .textFieldStyle(.plain)
                .accessibilityLabel("Search Google Sheets titles")
                .onExitCommand { search = "" }
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(FolioPalette.muted)
                    .accessibilityLabel("Clear Google Sheets search")
            }
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 7)
        .frame(height: 25)
        .background(.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 5))
        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(FolioPalette.line) }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
    }

    private var refreshDetail: String? {
        listing.fetchedAt.map { "Last refreshed " + $0.formatted(.dateTime.hour().minute().second()) }
    }

    @ViewBuilder
    private var connection: some View {
        if workspace.googleCredentials == .checking {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking Google credentials…")
            }
            .font(.system(size: 11))
            .foregroundStyle(FolioPalette.muted)
            .padding(.horizontal, 6)
        } else if workspace.googleCredentials == .unavailable {
            connectionButton("Retry Keychain access", symbol: "arrow.clockwise") { workspace.retryGoogleCredentials() }
        } else if workspace.signingIn {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Finish signing in in your browser.")
                    .foregroundStyle(FolioPalette.muted)
                Spacer(minLength: 0)
                Button("Cancel") { workspace.cancelSignIn() }
                    .buttonStyle(.borderless)
            }
            .font(.system(size: 11))
            .padding(.horizontal, 6)
        } else if !workspace.googleConfigured {
            connectionButton("Add OAuth client…", symbol: "link") { workspace.configureGoogle() }
        } else if !workspace.googleSignedIn {
            connectionButton("Sign in with Google", symbol: "person.crop.circle") { workspace.signInGoogle() }
        } else {
            connectionButton("Connect Google Drive", symbol: "link") { workspace.signInGoogle() }
                .help("Allow Folio to read file names and dates from Google Drive")
        }
    }

    @ViewBuilder
    private var cachedRows: some View {
        let shownIDs = Set(listing.files.prefix(limit).map(\.id))
        let cached = workspace.cachedGoogleSheets.filter { item in
            guard let id = item.link?.spreadsheetID, !shownIDs.contains(id) else { return false }
            return query.title.isEmpty || item.workbook.title.localizedCaseInsensitiveContains(query.title)
        }
        if !cached.isEmpty {
            sectionHeading("On this Mac")
                .padding(.horizontal, 6)
                .padding(.top, 4)
            ForEach(cached) { item in
                sheetRow(item.workbook.title, id: item.link?.spreadsheetID, readOnly: item.link?.canEdit == false) {
                    workspace.activate(item.id)
                }
                .contextMenu { removeCached(item) }
            }
        }
    }

    @ViewBuilder
    private var results: some View {
        let files = listing.files
        if !files.isEmpty {
            sectionHeading(collection.title)
                .padding(.horizontal, 6)
                .padding(.top, 4)
            ForEach(files.prefix(limit)) { file in
                sheetRow(file.name, id: file.id, readOnly: file.capabilities?.canEdit == false, starred: file.starred == true,
                         detail: file.ownerLabel) {
                    workspace.openGoogle(file.id, canEdit: file.capabilities?.canEdit)
                }
                .contextMenu {
                    if let cached = workspace.items.first(where: { $0.link?.spreadsheetID == file.id }) {
                        removeCached(cached)
                    }
                }
            }
        }

        if files.isEmpty && (loading || activeRequest != request) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Loading sheets…")
            }
            .font(.system(size: 11))
            .foregroundStyle(FolioPalette.muted)
            .padding(.horizontal, 6)
        } else if let loadError {
            VStack(alignment: .leading, spacing: 5) {
                Text(loadError.localizedDescription)
                    .font(.system(size: 11))
                    .foregroundStyle(FolioPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                switch loadError as? GoogleDriveFailure {
                case .needsPermission, .signInExpired:
                    if workspace.signingIn {
                        Button("Cancel sign-in") { workspace.cancelSignIn() }.buttonStyle(.borderless)
                    } else {
                        Button("Reconnect Google") { workspace.signInGoogle() }.buttonStyle(.borderless)
                    }
                default:
                    Button("Try again") { refresh = UUID() }.buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 6)
        } else if files.isEmpty && listing.nextPage == nil {
            Text(query.title.isEmpty ? "No sheets in \(collection.title.lowercased())." : "No matching titles.")
                .font(.system(size: 11))
                .foregroundStyle(FolioPalette.muted)
                .padding(.horizontal, 6)
        }

        if !loading && (files.count > limit || listing.nextPage != nil) {
            Button("Show more", action: showMore)
                .buttonStyle(.borderless)
                .font(.system(size: 11.5))
                .padding(.horizontal, 6)
        }

        if listing.incomplete {
            Text("Google returned partial results.")
                .font(.system(size: 11))
                .foregroundStyle(FolioPalette.muted)
                .padding(.horizontal, 6)
        }
    }

    private func sheetRow(
        _ title: String, id: String?, readOnly: Bool, starred: Bool = false, detail: String? = nil, action: @escaping () -> Void
    ) -> some View {
        let selected = id != nil && id == workspace.item.link?.spreadsheetID
        return Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "tablecells")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(selected ? FolioPalette.accent : FolioPalette.green)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if starred { Image(systemName: "star.fill").accessibilityLabel("Starred") }
                if readOnly { Image(systemName: "lock").accessibilityLabel("View only") }
            }
            .font(.system(size: 9))
            .padding(.horizontal, 7)
            .frame(height: 25)
            .foregroundStyle(selected ? FolioPalette.accent : FolioPalette.ink)
            .background(selected ? FolioPalette.selection : Color.clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(GoogleSidebarPress())
        .disabled(workspace.busy != nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help([title, detail, readOnly ? "View only" : nil].compactMap { $0 }.joined(separator: " · "))
    }

    private func removeCached(_ item: LibraryItem) -> some View {
        Button("Remove from Library…") {
            workspace.activate(item.id)
            workspace.dialog = .removeWorkbook
        }
        .disabled(workspace.busy != nil)
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.7)
            .foregroundStyle(FolioPalette.muted)
            .accessibilityAddTraits(.isHeader)
    }

    private func headerButton(_ symbol: String, title: String, detail: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 23, height: 23)
                .contentShape(Rectangle())
        }
        .buttonStyle(GoogleSidebarPress())
        .foregroundStyle(FolioPalette.muted)
        .accessibilityLabel(title)
        .help(detail.map { title + " · " + $0 } ?? title)
    }

    private func connectionButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(FolioPalette.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 7)
                .frame(height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(GoogleSidebarPress())
        .disabled(workspace.busy != nil)
    }

    private func symbol(for group: GoogleSheetCollection) -> String {
        switch group {
        case .recent: return "clock"
        case .shared: return "person.2"
        case .starred: return "star"
        case .all: return "tablecells"
        }
    }

    private func openLink() {
        let value = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        workspace.openGoogle(value)
    }

    private func refreshIfStale() {
        guard query.canBrowse, query.title.isEmpty, !loading,
              let lastAttempt, Date().timeIntervalSince(lastAttempt) >= refreshInterval else { return }
        refresh = UUID()
    }

    private func loadFirst(_ expected: BrowseRequest) async {
        let previous = activeRequest
        let forced = previous.map { $0.refresh != expected.refresh } ?? false
        if previous?.query != expected.query { limit = 12 }
        pagingTask?.cancel()
        pagingTask = nil
        activeRequest = expected
        lastAttempt = listings[expected.query]?.fetchedAt
        loading = false
        loadError = nil
        listings = listings.filter { key, _ in
            key.account == expected.query.account && (key.title.isEmpty || key == expected.query)
        }
        guard expected.query.canBrowse else { return }
        if !forced, let fetched = listing.fetchedAt, Date().timeIntervalSince(fetched) < refreshInterval { return }
        loading = true
        await load(expected, token: nil, debounce: !forced && !expected.query.title.isEmpty)
    }

    private func showMore() {
        guard !loading else { return }
        if listing.files.count > limit {
            limit += 12
            return
        }
        guard let nextPage = listing.nextPage else { return }
        let expected = request
        loading = true
        loadError = nil
        pagingTask = Task {
            await load(expected, token: nextPage, debounce: false)
            if !Task.isCancelled, expected == request { limit += 12 }
        }
    }

    private func load(_ expected: BrowseRequest, token: String?, debounce: Bool) async {
        defer { if activeRequest == expected { loading = false } }
        do {
            if debounce { try await Task.sleep(for: .milliseconds(260)) }
            if token == nil { lastAttempt = Date() }
            let page = try await workspace.googlePage(in: expected.query.collection, title: expected.query.title, pageToken: token)
            try Task.checkCancellation()
            guard expected == request else { return }
            var updated = token == nil ? Listing() : listing
            var known = Set(updated.files.map(\.id))
            updated.files.append(contentsOf: (page.files ?? []).filter { known.insert($0.id).inserted })
            updated.nextPage = page.nextPageToken == token ? nil : page.nextPageToken
            updated.incomplete = updated.incomplete || page.incompleteSearch == true
            updated.fetchedAt = Date()
            listings[expected.query] = updated
        } catch is CancellationError {
        } catch {
            if expected == request { loadError = error }
        }
    }
}

@MainActor
struct GoogleAccountMenu: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        Menu {
            if workspace.googleConfigured {
                if workspace.googleSignedIn {
                    Button("Sign in again…") { workspace.signInGoogle(includeDrive: workspace.googleCanBrowse) }
                    if !workspace.googleCanBrowse {
                        Button("Connect Google Drive") { workspace.signInGoogle() }
                    }
                    Button("Sign out") { workspace.signOutGoogle() }
                } else {
                    Button("Sign in with Google") { workspace.signInGoogle() }
                    Button("Sign in for links only") { workspace.signInGoogle(includeDrive: false) }
                }
                Divider()
            }
            Button(workspace.googleConfigured ? "Change OAuth client…" : "Add OAuth client…") { workspace.configureGoogle() }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "gearshape")
                Text("Google account")
                Spacer(minLength: 0)
                Circle()
                    .fill(workspace.googleSignedIn ? FolioPalette.green : FolioPalette.muted.opacity(0.35))
                    .frame(width: 6, height: 6)
                    .accessibilityLabel(workspace.googleCredentials == .checking ? "Checking Keychain" : (workspace.googleSignedIn ? "Signed in" : "Signed out"))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(FolioPalette.muted)
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.borderlessButton)
        .disabled(workspace.googleCredentials != .ready || workspace.signingIn || workspace.busy != nil)
    }
}

private struct GoogleSidebarPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.65 : 1)
    }
}

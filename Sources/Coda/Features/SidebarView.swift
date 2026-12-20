import SwiftUI

struct AccountDetailsView: View {
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var aggregate = AggregateMode.shared
    @Environment(\.openLogin) private var openLogin
    @Environment(\.openDestination) private var openDestination
    private var layout = ProfileDetailLayout()
    @State private var recordsRefresh = PanelRefreshGate()
    @State private var displayedAccount: String?
    @State private var displayedRecordsKey = ""
    @State private var statisticsRevision = 0
    @State private var week = true
    /// The period of a platform with its own ranking periods (`PlatformRankingPeriods`).
    @State private var rankPeriod = 2
    @State private var records: [PlayRecordItem] = []
    @State private var isLoadingRecords = false
    @State private var recordError: String?

    private let rankingOnly: Bool

    init(rankingOnly: Bool = false) { self.rankingOnly = rankingOnly }

    var body: some View {
        Group {
            if rankingOnly ? account.profile != nil : aggregate.hasLibrary {
                ProfileDetailPage(artworkBackdropURL: rankingOnly ? account.profile?.avatarUrl : libraryEntries.first?.avatarURL,
                                  usesArtworkBackdrop: true) {
                    if !rankingOnly {
                        libraryHeader
                            .padding(.horizontal, layout.contentInset)
                            .padding(.top, Theme.Spacing.component)
                            .accessibilityIdentifier("accountPageHeader")
                    }
                    if rankingOnly, account.provider.supports(.playRanking) {
                        rankingHeader.padding(.horizontal, layout.contentInset)
                        rankingSongs
                    }
                    if !rankingOnly {
                        AggregateLibrarySections(sectionSpacing: layout.sectionSpacing)
                    }
                    PlayerClearanceSpacer()
                }
                .id(rankingOnly ? account.profile.map { String($0.userId) } : libraryEntries.map(\.provider.rawValue).joined())
                .accessibilityIdentifier("accountProfileScroll")
            } else {
                #if os(iOS)
                ProfileDetailPage(usesArtworkBackdrop: true) {
                    PlaylistDetailHero(artworkURL: nil, title: String(localized: "音乐库"),
                                           subtitle: String(localized: "登录 Coda"), avatarURL: nil,
                                           metadataText: String(localized: "同步我喜欢的音乐、歌单与收藏"),
                                           circularArtwork: true, showsAvatar: false) {
                        profileActions
                    }
                    PlayerClearanceSpacer()
                }
                #else
                VStack(spacing: Theme.Spacing.section) {
                    Label(account.hasAuthCookie ? "启用账号后查看账户信息" : "登录后查看账户信息", systemImage: "person.crop.circle")
                        .foregroundStyle(.secondary)
                    if account.hasAuthCookie {
                        Button("前往设置启用账号") { openDestination(.sidebar(.settings)) }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button("登录 Coda", action: openLogin.callAsFunction)
                            .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                #endif
            }
        }
        #if os(macOS)
        .navigationTitle("音乐库")
        #else
        .navigationTitle(rankingOnly ? "播放排行" : "")
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .panelDataChanged)) { _ in
            // Playback reports invalidate statistics even inside their normal cache lifetime.
            statisticsRevision += 1
        }
        .panelRefresh(key: "account:\(week):\(rankPeriod):\(account.libraryRevision):\(statisticsRevision)") { force in
            if displayedAccount != MusicProviderContext.shared.authenticationKey {
                displayedAccount = MusicProviderContext.shared.authenticationKey
                records = []
                recordsRefresh.invalidate()
            }
            async let ranking: Void = loadRecords(force: force)
            await account.refreshLibrary(force: force)
            await account.refreshSublists(force: force)
            _ = await ranking
        }
    }

    private var libraryEntries: [LibraryAccountEntry] { LibraryAccountEntry.enabled }

    /// Every enabled account side by side, in the user's platform order.
    private var libraryHeader: some View {
        LibraryAccountHeader(
            entries: libraryEntries,
            hasCloud: aggregate.hasCloud,
            onLogin: openLogin.callAsFunction,
            onCloud: { openDestination(.cloud) },
            onRecents: { openDestination(.recents) },
            onDownloads: { openDestination(.downloaded) },
            extras: libraryExtras
        )
    }

    private var libraryExtras: [LibraryShortcut] {
        var extras: [LibraryShortcut] = []
        if aggregate.providers.contains(where: { $0.supports(.collectionAlbums) || $0.supports(.collectionArtists) }) {
            extras.append(LibraryShortcut(title: String(localized: "我的收藏"), icon: "star") { openDestination(.collections) })
        }
        if aggregate.providers.contains(where: { $0.supports(.playRanking) }) {
            extras.append(LibraryShortcut(title: String(localized: "播放排行"), icon: "chart.bar") { openDestination(.playRanking) })
        }
        extras.append(LibraryShortcut(title: String(localized: "听歌报告"), icon: "chart.pie") { openDestination(.listeningReport) })
        return extras
    }

    #if os(iOS)
    private var profileActions: some View {
        let hasProfile = account.profile != nil
        return PlaylistPrimaryActions(
            isSaved: false, canSave: hasProfile && aggregate.hasCloud,
            canPlay: !hasProfile || (account.provider.supports(.playRanking) ? !records.isEmpty && !isLoadingRecords : account.likedSongsPlaylist != nil),
            isSaving: false,
            onToggleSaved: { openDestination(.cloud) },
            onPlayAll: {
                if !hasProfile { openLogin() }
                else if account.provider.supports(.playRanking) { playRecords() }
                else if let liked = account.likedSongsPlaylist { openDestination(.playlist(liked.id)) }
            },
            leadingIcon: "icloud.fill",
            primaryTitle: hasProfile ? (account.provider.supports(.playRanking) ? "播放排行" : "我喜欢的音乐") : "登录",
            primaryIcon: hasProfile ? "play.fill" : "person.crop.circle",
            showsSaveButton: hasProfile && aggregate.hasCloud,
            saveAccessibilityLabel: String(localized: "云盘"),
            saveAccessibilityIdentifier: "accountCloud"
        ) {
            Menu {
                Button { openDestination(.recents) } label: {
                    Label("最近播放", systemImage: "clock")
                }
                if hasProfile && (account.provider.supports(.collectionAlbums) || account.provider.supports(.collectionArtists)) {
                    Button { openDestination(.collections) } label: {
                        Label("我的收藏", systemImage: "star")
                    }
                }
                Button { openDestination(.downloaded) } label: { Label("下载", systemImage: "arrow.down.circle") }
                Button { openDestination(.listeningReport) } label: { Label("听歌报告", systemImage: "chart.pie") }
            } label: { PlaylistMoreLabel() }
            .accessibilityLabel("账户选项")
            .accessibilityIdentifier("accountMoreActions")
        }
    }
    #endif

    private var usesVerticalRanking: Bool {
        #if os(iOS)
        rankingOnly || UIDevice.current.userInterfaceIdiom == .phone
        #else
        rankingOnly
        #endif
    }

    private func accountModuleAction(_ destination: Destination) -> (() -> Void)? {
        #if os(iOS)
        guard UIDevice.current.userInterfaceIdiom == .pad, !rankingOnly else { return nil }
        return { openDestination(destination) }
        #else
        return nil
        #endif
    }

    private var rankingHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Spacing.component) {
                SectionHeader(title: "听歌排行", action: accountModuleAction(.playRanking))
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                rankingPeriodPicker
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.control) {
                SectionHeader(title: "听歌排行", action: accountModuleAction(.playRanking))
                rankingPeriodPicker
            }
        }
    }

    /// A platform's own ranking periods; a plugin platform without any has none.
    private var ownRankingPeriods: (any PlatformRankingPeriods)? {
        (account.provider.platform as? any PlatformRankingPeriods).flatMap { $0.rankingPeriods.isEmpty ? nil : $0 }
    }

    @ViewBuilder
    private var rankingPeriodPicker: some View {
        if let ranking = ownRankingPeriods {
            Picker("排行时间", selection: $rankPeriod) {
                ForEach(ranking.rankingPeriods, id: \.value) { period in
                    Text(period.title).tag(period.value)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 180)
        } else {
            Picker("排行时间", selection: $week) {
                Text("最近一周").tag(true)
                Text("全部时间").tag(false)
            }
            .pickerStyle(.segmented)
            .frame(width: 180)
        }
    }

    /// Fades between periods and between the spinner and the loaded ranking.
    private var rankingSongs: some View {
        rankingSongsContent
            .contentCrossfade(on: "\(week)|\(rankPeriod)|\(isLoadingRecords)|\(recordError != nil)|\(records.isEmpty)")
    }

    @ViewBuilder
    private var rankingSongsContent: some View {
        if isLoadingRecords {
            ProgressView("正在加载排行")
                .frame(maxWidth: .infinity, minHeight: 220)
        } else if let recordError {
            ErrorStateView(message: recordError) { Task { await loadRecords() } }
                .frame(maxWidth: .infinity, minHeight: 220)
        } else if records.isEmpty {
            EmptyStateView(icon: "chart.bar.xaxis", title: "暂无听歌排行")
                .frame(maxWidth: .infinity, minHeight: 220)
        } else {
            let playCounts = Dictionary(records.map { ($0.song.id, $0.playCount) },
                                        uniquingKeysWith: { first, _ in first })
            MusicTrackPanel(tracks: records.map(\.song), scrollsHorizontally: !usesVerticalRanking,
                            context: .recents, showsRowSeparators: false, trailingText: { track in
                playCounts[track.id].map { String(localized: "\($0) 次") }
            })
            .accessibilityIdentifier("accountRankingScroll")
        }
    }

    private func playRecords(startAt track: Track? = nil) {
        PlayerService.shared.play(tracks: records.map(\.song), source: .none,
                                  startAt: track, context: .recents)
    }

    @MainActor
    private func loadRecords(force: Bool = true) async {
        guard account.provider.supports(.playRanking), account.isLoggedIn, let uid = account.profile?.userId else {
            isLoadingRecords = false
            return
        }
        let requestedWeek = week
        let period = rankPeriod
        let binding = MusicProviderContext.shared.authenticationKey
        let key = "\(binding ?? "guest"):\(uid):\(week):\(period)"
        guard let ticket = recordsRefresh.begin(key: "\(key):\(SidebarResources.playbackRevision):\(statisticsRevision)", lifetime: 300, force: force) else { return }
        if displayedRecordsKey != key { records = []; displayedRecordsKey = key }
        recordError = nil
        isLoadingRecords = records.isEmpty
        var success = false
        defer {
            if recordsRefresh.isCurrent(ticket) { isLoadingRecords = false }
            recordsRefresh.finish(ticket, success: success)
        }
        do {
            let ranking = ownRankingPeriods
            let fetched = try await (ranking != nil ? ranking!.listeningRank(period: period)
                : MusicLibrary.playRecords(uid: uid, week: requestedWeek))
            guard recordsRefresh.accepts(ticket), MusicProviderContext.shared.authenticationKey == binding, week == requestedWeek, rankPeriod == period else { return }
            records = fetched
            success = true
            isLoadingRecords = false
        } catch {
            guard recordsRefresh.accepts(ticket), MusicProviderContext.shared.authenticationKey == binding, week == requestedWeek, rankPeriod == period else { return }
            recordError = "听歌排行加载失败，请重试"
            isLoadingRecords = false
        }
    }
}

/// Compact 1-row floating glass capsule displaying all 3 native platforms inline
/// (QQ / B站 / YouTube) for direct single-click toggling in Mac/iPad wide windows.
struct AccountSwitcherGlassPill: View {
    @ObservedObject private var accountManager = MusicAccountManager.shared
    @ObservedObject private var aggregateMode = AggregateMode.shared
    @Environment(\.openLogin) private var openLogin
    @Environment(\.openDestination) private var openDestination

    private var height: CGFloat { FloatingGlassCircleButton.defaultDiameter }

    private var currentAccount: MusicAccount? {
        guard let id = accountManager.currentID else { return nil }
        return accountManager.accounts.first { $0.id == id }
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(aggregateMode.order) { provider in
                platformChip(for: provider)
            }
            if accountManager.isSwitching {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 14, height: 14)
                    .padding(.trailing, 4)
            }
        }
        .padding(3)
        .frame(height: height)
        .modifier(FloatingGlassSurface(shape: Capsule(), interactive: false))
        .blocksTouchPassThrough(in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("切换音乐平台")
        .accessibilityIdentifier("sidebarPlatformMenu")
        .task(id: "\(accountManager.currentID ?? "guest")|\(currentAccount?.credentials.hashValue ?? 0)") {
            try? accountManager.rememberCurrent()
            if let current = currentAccount { await accountManager.refreshStatus(of: current) }
        }
    }

    private func platformChip(for provider: MusicProvider) -> some View {
        let owned = accountManager.accounts.filter { $0.provider == provider }
        let activeAccount = preferredAccount(for: provider, in: owned)
        let isEnabled = activeAccount.map { aggregateMode.isUsing($0) } ?? aggregateMode.isUsingGuest(provider)
        let label = Self.inlineLabel(for: provider)
        let helpText = tooltip(for: provider, account: activeAccount, isEnabled: isEnabled)

        return InlinePlatformChip(
            provider: provider,
            title: label,
            isEnabled: isEnabled,
            height: height - 6,
            isDisabled: accountManager.isSwitching
        ) {
            togglePlatform(provider, account: activeAccount)
        }
        #if os(macOS)
        .help(helpText)
        #endif
        .accessibilityLabel(provider.name)
        .accessibilityValue(isEnabled ? "已启用" : "已关闭")
        .accessibilityAddTraits(isEnabled ? .isSelected : [])
        .contextMenu {
            Button(isEnabled ? "关闭\(provider.name)" : "启用\(provider.name)",
                   systemImage: isEnabled ? "minus.circle" : "checkmark.circle") {
                togglePlatform(provider, account: activeAccount)
            }
            if owned.count > 1 {
                Divider()
                ForEach(owned) { item in
                    let selected = aggregateMode.isUsing(item)
                    Button {
                        toggleAccount(item)
                    } label: {
                        if selected {
                            Label(item.nickname, systemImage: "checkmark")
                        } else {
                            Text(item.nickname)
                        }
                    }
                }
            }
            Divider()
            if owned.isEmpty {
                Button("登录\(provider.name)…", systemImage: "person.badge.plus") {
                    openLogin()
                }
            }
            Button("切换/管理账号…", systemImage: "gearshape") {
                openDestination(.sidebar(.settings))
            }
        }
    }

    private func preferredAccount(for provider: MusicProvider, in owned: [MusicAccount]) -> MusicAccount? {
        owned.first(where: { aggregateMode.isUsing($0) })
            ?? owned.first(where: { $0.id == accountManager.currentID })
            ?? owned.first(where: { $0.userID == accountManager.liveUserID(of: provider) })
            ?? owned.first
    }

    private func togglePlatform(_ provider: MusicProvider, account: MusicAccount?) {
        if let account {
            toggleAccount(account)
        } else {
            aggregateMode.toggleGuest(provider)
        }
    }

    private func toggleAccount(_ item: MusicAccount) {
        Task {
            do {
                try await aggregateMode.toggle(item)
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private func tooltip(for provider: MusicProvider, account: MusicAccount?, isEnabled: Bool) -> String {
        if let account {
            let identity = [provider.name, account.nickname, accountManager.membershipTitle(for: account)]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            return "\(identity)（\(isEnabled ? "已启用" : "已关闭")）"
        }
        return "\(provider.name) · 未登录（\(isEnabled ? "游客浏览已启用" : "已关闭")）"
    }

    private static func inlineLabel(for provider: MusicProvider) -> String {
        switch provider {
        case .qq: return "QQ"
        case .bilibili: return "B站"
        case .youtubeMusic: return "YouTube"
        default: return provider.shortName
        }
    }
}

private struct InlinePlatformChip: View {
    let provider: MusicProvider
    let title: String
    let isEnabled: Bool
    let height: CGFloat
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    private var brandColor: Color {
        provider.palette.first ?? Theme.accent
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                PlatformMark(provider: provider, size: 13)
                    .foregroundStyle(isEnabled ? brandColor : Color.primary)
                Text(title)
                    .font(.system(size: 12, weight: isEnabled ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(height: height)
            .background {
                Capsule()
                    .fill(isEnabled
                          ? Theme.accent.opacity(isHovered ? 0.22 : 0.16)
                          : (isHovered ? Color.primary.opacity(0.06) : Color.clear))
            }
            .opacity(isEnabled ? 1 : (isHovered ? 0.72 : 0.45))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        #if os(macOS)
        .onHover { isHovered = $0 }
        #endif
    }
}

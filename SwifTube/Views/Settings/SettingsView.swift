import AppKit
import SwiftUI

struct SettingsView: View {
    let initialSection: SettingsSection
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var section: SettingsSection
    @State private var newKeyword = ""
    @State private var showResetConfirmation = false

    init(initialSection: SettingsSection) {
        self.initialSection = initialSection
        _section = State(initialValue: initialSection)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            settingsSidebar
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    Text(section.title)
                        .font(.system(size: 25, weight: .heavy))
                        .foregroundStyle(theme.textPrimary)
                        .padding(.bottom, 2)
                    switch section {
                    case .general: generalSection
                    case .appearance: appearanceSection
                    case .player: playerSection
                    case .sponsorblock: sponsorBlockSection
                    case .filters: filtersSection
                    case .downloads: downloadsSection
                    case .about: aboutSection
                    }
                }
                .frame(maxWidth: 840, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.top, TopBarView.minimalContentTopInset)
                .padding(.bottom, 44)
                .frame(maxWidth: .infinity, alignment: .leading)
                .preserveTabScrollPosition(.settings(section))
            }
        }
        .onChange(of: initialSection) { _, newValue in section = newValue }
        .onChange(of: app.settings.data.language) { _, _ in app.applyLocale() }
        .onChange(of: app.settings.data.region) { _, _ in app.applyLocale() }
        .onChange(of: app.settings.data.autoCheckForUpdates) { _, enabled in
            app.updater.setAutomaticallyChecksForUpdates(enabled)
        }
        .confirmationDialog("Reset all settings to their defaults?", isPresented: $showResetConfirmation) {
            Button("Reset Settings", role: .destructive) {
                app.settings.reset()
                app.applyLocale()
                app.showToast("Settings reset to defaults", style: .success)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Appearance, playback, filters and download preferences return to their defaults. Your subscriptions, history and playlists are kept.")
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<AppSettingsData, T>) -> Binding<T> {
        Binding(
            get: { app.settings.data[keyPath: keyPath] },
            set: { app.settings.data[keyPath: keyPath] = $0 }
        )
    }

    // MARK: - Navigation

    private var settingsSidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(SettingsSection.allCases) { item in
                let selected = item == section
                Button {
                    withAnimation(.easeInOut(duration: 0.12)) { section = item }
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(selected ? theme.accent : theme.textSecondary)
                            .frame(width: 20)
                        Text(item.title)
                            .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(theme.textPrimary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .glassSurface(
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous),
                        tint: selected ? theme.neutralGlassTint : nil,
                        interactive: selected,
                        active: selected,
                        fallbackFill: theme.selected
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, TopBarView.minimalContentTopInset)
        .frame(width: 218, alignment: .leading)
    }

    // MARK: - Reusable card pieces

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .cardSurface(theme)
    }

    private func toggleRow(_ title: String, subtitle: String? = nil, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                if let subtitle {
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            Toggle("", isOn: isOn).labelsHidden().toggleStyle(.switch).tint(theme.accent).controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private func pickerRow<Value: Hashable>(_ title: String, subtitle: String? = nil, selection: Binding<Value>, @ViewBuilder options: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                if let subtitle {
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            Picker(title, selection: selection) { options() }
                .labelsHidden()
                .tint(theme.accent)
                .frame(width: 190)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private func textFieldRow(_ title: String, subtitle: String? = nil, placeholder: String, text: Binding<String>) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                if let subtitle {
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(theme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(width: 260)
                .background(theme.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func sectionNote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(theme.textSecondary)
            .lineSpacing(2.5)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }

    private func cardHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(theme.textTertiary)
            .padding(.horizontal, 4)
            .padding(.top, 4)
    }

    // MARK: - Visual settings

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            cardHeader("Theme & Branding")
            card {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Theme").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                        Text("Dark is a true-black AMOLED look").font(.system(size: 12)).foregroundStyle(theme.textSecondary)
                    }
                    Spacer()
                    HStack(spacing: 2) {
                        ForEach(ThemeMode.allCases) { mode in
                            let selected = app.settings.data.themeMode == mode
                            Button {
                                app.settings.data.themeMode = mode
                            } label: {
                                Text(mode.label)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(selected ? Color.white : theme.textSecondary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .glassSurface(
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous),
                                        tint: selected ? theme.accent : nil,
                                        interactive: selected,
                                        active: selected,
                                        fallbackFill: theme.accent
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(theme.chip, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
                DividerLine()
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Accent color").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                        Text("Buttons, highlights, progress and the seek bar").font(.system(size: 12)).foregroundStyle(theme.textSecondary)
                    }
                    Spacer()
                    HStack(spacing: 9) {
                        ForEach(AccentOption.all) { option in
                            let selected = app.settings.data.accentHex == option.hex
                            Button {
                                app.settings.data.accentHex = option.hex
                            } label: {
                                Circle()
                                    .fill(Color(hex: option.hex))
                                    .frame(width: 22, height: 22)
                                    .overlay {
                                        if selected {
                                            Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                                        }
                                    }
                                    .overlay(Circle().strokeBorder(selected ? theme.textPrimary : theme.hairline, lineWidth: selected ? 2 : 1).padding(-3))
                            }
                            .buttonStyle(.plain)
                            .help(option.name)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
                DividerLine()
                pickerRow("Branding", subtitle: "SwifTube's logo and name, or YouTube's play button and wordmark in the About page and window title.", selection: binding(\.brandingMode)) {
                    Text("SwifTube").tag(BrandingMode.swiftube)
                    Text("YouTube").tag(BrandingMode.youtube)
                }
                DividerLine()
                pickerRow("Dock icon", subtitle: "The icon shown in the Dock and app switcher. The YouTube option mirrors YouTube's app icon and is drawn in-app; the installed app itself stays SwifTube.", selection: binding(\.appIcon)) {
                    Text("SwifTube").tag(AppIconChoice.swiftube)
                    Text("YouTube").tag(AppIconChoice.youtube)
                }
                DividerLine()
                pickerRow("Start page", selection: binding(\.startPage)) {
                    Text("Home").tag("home")
                    Text("Subscriptions").tag("subscriptions")
                    Text("History").tag("history")
                    Text("Playlists").tag("playlists")
                }
            }
            cardHeader("Sidebar")
            card {
                toggleRow(
                    "Sidebar icons only",
                    subtitle: "Show only sidebar icons, without labels or branding.",
                    isOn: binding(\.sidebarIconsOnly)
                )
            }
            sectionNote("The same options are available from the View menu in the menu bar.")
        }
    }

    // MARK: - Account

    @ViewBuilder
    private var accountCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            cardHeader("Account")
            card {
                if let account = app.account.account {
                    HStack(alignment: .center, spacing: 12) {
                        CompactAvatarView(url: account.avatar, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.name)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                            if let handle = account.handle, !handle.isEmpty {
                                Text(handle).font(.system(size: 12)).foregroundStyle(theme.textSecondary)
                            }
                            Text("Signed in with Google · Your Home feed, subscriptions, likes, playlists and watch history use this account.")
                                .font(.system(size: 11.5))
                                .foregroundStyle(theme.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 12)
                        Button("Sign out") { app.signOutAccount() }
                            .buttonStyle(HoverButtonStyle(theme: theme, radius: 9, horizontalPadding: 11, verticalPadding: 7))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(theme.danger)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    DividerLine()
                    HStack(spacing: 8) {
                        Button {
                            app.presentSignIn()
                        } label: {
                            Label("Add account", systemImage: "person.badge.plus")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .buttonStyle(HoverButtonStyle(theme: theme, radius: 9, horizontalPadding: 11, verticalPadding: 7))
                        .foregroundStyle(theme.textPrimary)
                        Button {
                            app.syncAccount(announce: true)
                        } label: {
                            HStack(spacing: 6) {
                                if app.account.isSyncing || app.account.isImportingHistory {
                                    ProgressView().controlSize(.mini).tint(theme.textPrimary)
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 12, weight: .semibold))
                                }
                                Text((app.account.isSyncing || app.account.isImportingHistory) ? "Syncing…" : "Sync now").font(.system(size: 12.5, weight: .semibold))
                            }
                        }
                        .buttonStyle(HoverButtonStyle(theme: theme, radius: 9, horizontalPadding: 11, verticalPadding: 7))
                        .foregroundStyle(theme.textPrimary)
                        .disabled(app.account.isSyncing || app.account.isImportingHistory)
                        Spacer()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    if !app.account.otherAccounts.isEmpty {
                        DividerLine()
                        VStack(spacing: 0) {
                            ForEach(Array(app.account.otherAccounts.enumerated()), id: \.offset) { index, other in
                                Button {
                                    app.account.switchAccount(to: index)
                                } label: {
                                    HStack(spacing: 10) {
                                        CompactAvatarView(url: other.avatar, size: 26)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(other.name)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(theme.textPrimary)
                                            if let handle = other.handle, !handle.isEmpty {
                                                Text(handle).font(.system(size: 11.5)).foregroundStyle(theme.textTertiary)
                                            }
                                        }
                                        Spacer()
                                        Text("Switch")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(theme.accent)
                                    }
                                    .padding(.horizontal, 16).padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Switch to \(other.name)")
                            }
                        }
                    }
                } else {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: "person.crop.circle")
                            .font(.system(size: 30, weight: .regular))
                            .foregroundStyle(theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sign in to YouTube")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                            Text("Get your own Home feed, subscriptions, likes, playlists and watch history. Sign in with a browser window or YouTube's TV activation code; your password is only entered on Google's page.")
                                .font(.system(size: 12))
                                .foregroundStyle(theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 12)
                        Button("Sign in") { app.presentSignIn() }
                            .buttonStyle(AccentButtonStyle(theme: theme, radius: 10))
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    if !app.account.otherAccounts.isEmpty {
                        DividerLine()
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Saved accounts")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(theme.textSecondary)
                                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 3)
                            ForEach(Array(app.account.otherAccounts.enumerated()), id: \.offset) { index, other in
                                Button {
                                    app.account.switchAccount(to: index)
                                } label: {
                                    HStack(spacing: 10) {
                                        CompactAvatarView(url: other.avatar, size: 26)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(other.name)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(theme.textPrimary)
                                            if let handle = other.handle, !handle.isEmpty {
                                                Text(handle).font(.system(size: 11.5)).foregroundStyle(theme.textTertiary)
                                            }
                                        }
                                        Spacer()
                                        Text("Switch")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(theme.accent)
                                    }
                                    .padding(.horizontal, 16).padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Switch to \(other.name)")
                            }
                        }
                        .padding(.bottom, 4)
                    }
                }
            }
            sectionNote("Signing in is optional. Without an account, SwifTube stays local-first: subscriptions, history and playlists live only on this Mac.")
        }
    }

    // MARK: - General

    @ViewBuilder
    private var generalSection: some View {
        accountCard

        VStack(alignment: .leading, spacing: 8) {
            cardHeader("Region & language")
            card {
                pickerRow("Interface language", subtitle: "YouTube results and suggestions use this language", selection: binding(\.language)) {
                    Text("English").tag("en")
                    Text("Español").tag("es")
                    Text("Français").tag("fr")
                    Text("Deutsch").tag("de")
                    Text("Português").tag("pt")
                    Text("日本語").tag("ja")
                    Text("한국어").tag("ko")
                    Text("हिन्दी").tag("hi")
                }
                DividerLine()
                pickerRow("Content region", subtitle: "Popular videos and search results come from this country", selection: binding(\.region)) {
                    Text("United States").tag("US")
                    Text("United Kingdom").tag("GB")
                    Text("Canada").tag("CA")
                    Text("Australia").tag("AU")
                    Text("India").tag("IN")
                    Text("Germany").tag("DE")
                    Text("France").tag("FR")
                    Text("Japan").tag("JP")
                    Text("Brazil").tag("BR")
                }
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            cardHeader("Tabs")
            card {
                pickerRow(
                    "Middle-clicked videos",
                    subtitle: "Choose whether middle-clicking a video opens its new tab focused or unfocused in the background.",
                    selection: binding(\.middleClickTabOpening)
                ) {
                    Text(MiddleClickTabOpening.focused.label)
                        .tag(MiddleClickTabOpening.focused)
                    Text(MiddleClickTabOpening.background.label)
                        .tag(MiddleClickTabOpening.background)
                }
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            cardHeader("Privacy")
            card {
                toggleRow("Save watch history", subtitle: "Remember progress and resume positions in a local SQLite database.", isOn: binding(\.historyEnabled))
                DividerLine()
                toggleRow("Save search history", subtitle: "Show recent searches below the search bar.", isOn: binding(\.searchHistoryEnabled))
                DividerLine()
                HStack(spacing: 10) {
                    Button("Clear watch history") {
                        app.library.clearHistory()
                        app.showToast("Watch history cleared", style: .success)
                    }
                    .buttonStyle(HoverButtonStyle(theme: theme, radius: 9, horizontalPadding: 11, verticalPadding: 7))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .disabled(app.library.history.isEmpty)
                    .opacity(app.library.history.isEmpty ? 0.45 : 1)
                    Button("Clear search history") {
                        app.library.clearSearchHistory()
                        app.showToast("Search history cleared", style: .success)
                    }
                    .buttonStyle(HoverButtonStyle(theme: theme, radius: 9, horizontalPadding: 11, verticalPadding: 7))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .disabled(app.library.searchHistory.isEmpty)
                    .opacity(app.library.searchHistory.isEmpty ? 0.45 : 1)
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            sectionNote("SwifTube is local-first. No Google account is required; subscriptions, history and playlists stay on this Mac unless you sign in above.")
        }

        Button("Reset All Settings…") { showResetConfirmation = true }
            .buttonStyle(HoverButtonStyle(theme: theme, radius: 10, horizontalPadding: 12, verticalPadding: 8))
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(theme.danger)
    }

    // MARK: - Player

    private func theaterDarknessRow(_ title: String, isWindowFullScreen: Bool) -> some View {
        TheaterDarknessSliderRow(title: title, isWindowFullScreen: isWindowFullScreen)
    }

    @ViewBuilder
    private var playerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            cardHeader("Playback")
            card {
                pickerRow("Default quality", subtitle: "AVPlayer adapts to your connection; this sets the preferred ceiling.", selection: binding(\.defaultQualityHeight)) {
                    Text("Auto").tag(0)
                    Text("720p").tag(720)
                    Text("1080p").tag(1080)
                    Text("1440p").tag(1440)
                    Text("2160p (4K)").tag(2160)
                }
                DividerLine()
                toggleRow("HDR playback", subtitle: "Prefer HDR10/HLG streams in Auto when an HDR display is connected and this Mac can decode them. SDR displays stay SDR in Auto; HDR qualities remain selectable manually.", isOn: binding(\.preferHDR))
                DividerLine()
                toggleRow("Autoplay next video", subtitle: "Start the next recommendation or playlist item when a video ends.", isOn: binding(\.autoplayNext))
                DividerLine()
                toggleRow("Resume where you left off", subtitle: "Continue from your saved position when reopening a video.", isOn: binding(\.resumePlayback))
                DividerLine()
                toggleRow("Most replayed graph", subtitle: "Show YouTube's heat line above the seek bar while hovering or dragging it.", isOn: binding(\.showHeatmap))
                DividerLine()
                pickerRow("Auto Picture in Picture", subtitle: "Float playback in a PiP window when you switch desktops or leave the app. It docks back when you return.", selection: binding(\.autoPiP)) {
                    Text("Off").tag(AutoPiPMode.off)
                    Text("Space switch").tag(AutoPiPMode.spaceSwitch)
                    Text("Focus loss").tag(AutoPiPMode.focusLoss)
                    Text("Both").tag(AutoPiPMode.both)
                }
                DividerLine()
                pickerRow("Default speed", selection: binding(\.defaultSpeed)) {
                    Text("0.5×").tag(0.5)
                    Text("0.75×").tag(0.75)
                    Text("Normal (1×)").tag(1.0)
                    Text("1.25×").tag(1.25)
                    Text("1.5×").tag(1.5)
                    Text("1.75×").tag(1.75)
                    Text("2×").tag(2.0)
                }
                DividerLine()
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Default volume").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                        Text("\(Int(app.player.volume * 100))%").font(.system(size: 12)).foregroundStyle(theme.textSecondary)
                    }
                    Slider(value: Binding(get: { app.player.volume }, set: { app.player.setVolume($0) }), in: 0...1,
                           onEditingChanged: { editing in
                               if !editing { app.settings.data.volume = app.player.volume }
                           })
                        .tint(theme.accent)
                        .frame(width: 190)
                    Image(systemName: app.player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.textSecondary)
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
                DividerLine()
                theaterDarknessRow("Windowed theater darkness", isWindowFullScreen: false)
                DividerLine()
                theaterDarknessRow("Full-screen theater darkness", isWindowFullScreen: true)
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            cardHeader("Captions")
            card {
                toggleRow("Turn on captions by default", subtitle: "Captions are rendered by SwifTube over the video and can be changed from the CC menu anytime.", isOn: binding(\.captionsEnabled))
                DividerLine()
                pickerRow("Preferred caption language", selection: binding(\.captionLanguage)) {
                    Text("English").tag("en")
                    Text("Español").tag("es")
                    Text("Français").tag("fr")
                    Text("Deutsch").tag("de")
                    Text("Português").tag("pt")
                    Text("日本語").tag("ja")
                    Text("한국어").tag("ko")
                    Text("हिन्दी").tag("hi")
                    Text("Arabic").tag("ar")
                }
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            cardHeader("Keyboard shortcuts (watch page)")
            card {
                VStack(spacing: 0) {
                    shortcutRow("Space / K", "Play or pause")
                    DividerLine()
                    shortcutRow("← / →", "Seek back or forward 5 seconds")
                    DividerLine()
                    shortcutRow("J / L", "Seek back or forward 10 seconds")
                    DividerLine()
                    shortcutRow("↑ / ↓", "Volume up or down")
                    DividerLine()
                    shortcutRow("0 – 9", "Jump to 0% – 90% of the video")
                    DividerLine()
                    shortcutRow(", / .", "Step one second backward or forward")
                    DividerLine()
                    shortcutRow("- / +", "Decrease or increase playback speed")
                    DividerLine()
                    shortcutRow("F / T / P", "Fullscreen / Theater mode / Picture in Picture")
                    DividerLine()
                    shortcutRow("C / M", "Captions / Mute")
                }
            }
        }
    }

    private func shortcutRow(_ keys: String, _ label: String) -> some View {
        HStack(spacing: 14) {
            Text(keys)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .foregroundStyle(theme.textPrimary)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(theme.chip, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .frame(width: 98, alignment: .center)
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(theme.textSecondary)
            Spacer()
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    // MARK: - SponsorBlock & DeArrow

    @ViewBuilder
    private var sponsorBlockSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            cardHeader("SponsorBlock")
            card {
                toggleRow("Enable SponsorBlock", subtitle: "Skip sponsor reads, self-promotions and interaction reminders using community submissions.", isOn: binding(\.sponsorBlockEnabled))
                DividerLine()
                toggleRow("Show skip notifications", subtitle: "Show a brief “Skipped” banner with an Undo button inside the player.", isOn: binding(\.sponsorBlockNotify))
                DividerLine()
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Minimum segment duration").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                        Text("Ignore submissions shorter than this many seconds.").font(.system(size: 12)).foregroundStyle(theme.textSecondary)
                    }
                    Spacer()
                    Stepper(value: binding(\.sponsorBlockMinDuration), in: 0...120, step: 1) {
                        Text("\(Int(app.settings.data.sponsorBlockMinDuration)) s")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                            .monospacedDigit()
                            .frame(minWidth: 44, alignment: .trailing)
                    }
                    .fixedSize()
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                DividerLine()
                textFieldRow("Server", subtitle: "SponsorBlock-compatible API server", placeholder: "https://sponsor.ajay.app", text: binding(\.sponsorBlockServer))
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            cardHeader("Categories")
            card {
                ForEach(Array(SponsorCategory.all.enumerated()), id: \.element.id) { index, category in
                    if index > 0 { DividerLine() }
                    HStack(spacing: 12) {
                        Circle().fill(Color(hex: category.color)).frame(width: 9, height: 9)
                        Text(category.name)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Picker(category.name, selection: Binding(
                            get: { app.settings.data.sponsorBlockActions[category.id] ?? "off" },
                            set: { app.settings.data.sponsorBlockActions[category.id] = $0 }
                        )) {
                            Text("Auto skip").tag("skip")
                            Text("Ask").tag("ask")
                            Text("Mark on seek bar").tag("show")
                            Text("Off").tag("off")
                        }
                        .labelsHidden()
                        .tint(theme.accent)
                        .frame(width: 170)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
            sectionNote("Auto skip jumps straight past a segment. Ask shows a Skip button while the segment plays. Mark on seek bar only draws colored markers. Segments are also shown on the timeline in their category color.")
        }

        VStack(alignment: .leading, spacing: 8) {
            cardHeader("DeArrow")
            card {
                toggleRow("DeArrow titles", subtitle: "Replace clickbait titles with community-submitted titles across Home, Search, Up Next, playlists, history and the watch page.", isOn: binding(\.dearrowTitles))
                DividerLine()
                toggleRow("DeArrow thumbnails", subtitle: "Show DeArrow's representative frames instead of YouTube thumbnails across the app. Falls back to YouTube's thumbnail when DeArrow has no frame.", isOn: binding(\.dearrowThumbnails))
                DividerLine()
                toggleRow("Show original title on the watch page", subtitle: "Keep the creator's original title visible under a replaced DeArrow title.", isOn: binding(\.dearrowShowOriginalTitle))
                DividerLine()
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("DeArrow data").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                        Text(deArrowCacheSummary).font(.system(size: 12)).foregroundStyle(theme.textSecondary)
                    }
                    Spacer(minLength: 12)
                    Button("Clear cache") {
                        DeArrowService.shared.clear()
                        ImageLoader.shared.clearDeArrowFailures()
                        app.deArrowRefreshID += 1
                        app.showToast("DeArrow cache cleared", style: .success)
                    }
                    .buttonStyle(HoverButtonStyle(theme: theme, radius: 9, horizontalPadding: 11, verticalPadding: 7))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .disabled(DeArrowService.shared.cachedCount == 0 && DeArrowService.shared.missCount == 0)
                    .opacity(DeArrowService.shared.cachedCount == 0 && DeArrowService.shared.missCount == 0 ? 0.45 : 1)
                    linkButton("dearrow.ajay.app", symbol: "arrow.up.right.square", url: "https://dearrow.ajay.app")
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            sectionNote("DeArrow is a crowdsourced project by the SponsorBlock team that replaces clickbait titles and thumbnails with community submissions and representative frames (dearrow.ajay.app). Title lookups ask sponsor.ajay.app for the hashed prefix of each video ID; chosen frames load from dearrow-thumb.ajay.app. Answers are cached for this session and shown as soon as they arrive.")
        }

        VStack(alignment: .leading, spacing: 8) {
            cardHeader("Return YouTube Dislike")
            card {
                toggleRow("Return YouTube Dislike", subtitle: "Show dislikes and ratings from the Return YouTube Dislike API.", isOn: binding(\.rydEnabled))
            }
        }
    }

    private var deArrowCacheSummary: String {
        let cached = DeArrowService.shared.cachedCount
        let misses = DeArrowService.shared.missCount
        let settings = app.settings.data
        let state = settings.dearrowTitles || settings.dearrowThumbnails ? "active" : "titles and thumbnails are off"
        if cached == 0 && misses == 0 { return "No videos looked up yet · \(state)" }
        var parts: [String] = []
        if cached > 0 { parts.append("\(cached) video\(cached == 1 ? "" : "s") with DeArrow data") }
        if misses > 0 { parts.append("\(misses) without") }
        return parts.joined(separator: " · ") + " · \(state)"
    }

    // MARK: - Content filters

    @ViewBuilder
    private var filtersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            cardHeader("Feeds & recommendations")
            card {
                toggleRow("Hide Shorts", subtitle: "Remove Shorts from feeds and search, and hide the Shorts page.", isOn: binding(\.hideShorts))
                DividerLine()
                toggleRow("Hide live streams", isOn: binding(\.hideLive))
                DividerLine()
                toggleRow("Hide upcoming premieres", isOn: binding(\.hideUpcoming))
                DividerLine()
                toggleRow("Hide members-only videos", isOn: binding(\.hideMembersOnly))
                DividerLine()
                toggleRow("Hide watched videos", subtitle: "Hide videos that already have an entry in your local history.", isOn: binding(\.hideWatched))
                DividerLine()
                toggleRow("Hide view counts", isOn: binding(\.hideViewCounts))
                DividerLine()
                toggleRow("Hide comments", isOn: binding(\.hideComments))
            }
            sectionNote("Filters apply immediately across Home, Search, Channels, Playlists and Up Next.")
        }

        VStack(alignment: .leading, spacing: 8) {
            cardHeader("Blocked keywords")
            card {
                VStack(alignment: .leading, spacing: 12) {
                    if app.settings.data.blockedKeywords.isEmpty {
                        Text("No blocked keywords. Any video whose title or channel name contains a blocked word is hidden everywhere.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.textSecondary)
                    } else {
                        FlowLayout(spacing: 8, lineSpacing: 8) {
                            ForEach(app.settings.data.blockedKeywords, id: \.self) { keyword in
                                HStack(spacing: 6) {
                                    Text(keyword)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(theme.textPrimary)
                                    Button {
                                        app.settings.data.blockedKeywords.removeAll { $0 == keyword }
                                    } label: {
                                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(theme.textSecondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(theme.chip, in: Capsule(style: .continuous))
                            }
                        }
                    }
                    HStack(spacing: 8) {
                        TextField("Add a word or phrase to hide", text: $newKeyword)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .padding(.horizontal, 11).padding(.vertical, 8)
                            .background(theme.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
                            .onSubmit(addKeyword)
                        Button("Add Keyword", action: addKeyword)
                            .buttonStyle(AccentButtonStyle(theme: theme, radius: 9))
                            .disabled(newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(16)
            }
        }
    }

    private func addKeyword() {
        let keyword = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        if !app.settings.data.blockedKeywords.contains(where: { $0.caseInsensitiveCompare(keyword) == .orderedSame }) {
            app.settings.data.blockedKeywords.append(keyword)
        }
        newKeyword = ""
    }

    // MARK: - Downloads

    @ViewBuilder
    private var downloadsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            cardHeader("yt-dlp")
            card {
                if let path = app.downloads.ytDlpPath {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.seal.fill").font(.system(size: 18)).foregroundStyle(theme.success)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("yt-dlp found").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                            Text(path).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(theme.textSecondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button("Check Again") {
                            app.downloads.refreshTools()
                            app.showToast(app.downloads.ytDlpPath != nil ? "yt-dlp found" : "yt-dlp was not found", style: app.downloads.ytDlpPath != nil ? .success : .info)
                        }
                        .buttonStyle(HoverButtonStyle(theme: theme, radius: 9, horizontalPadding: 10, verticalPadding: 7))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                } else {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 18)).foregroundStyle(theme.warning)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("yt-dlp was not found").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                            Text(app.downloads.brewPath == nil ? "Install yt-dlp manually and enter its path below." : "Install it with Homebrew, or enter the path to an existing binary below.").font(.system(size: 12)).foregroundStyle(theme.textSecondary)
                        }
                        Spacer()
                        if app.downloads.isInstallingYtDlp {
                            ProgressView().controlSize(.small).tint(theme.accent)
                        } else {
                            if app.downloads.brewPath != nil {
                                Button("Install with Homebrew") {
                                    Task {
                                        await app.downloads.installYtDlp()
                                        if app.downloads.ytDlpPath != nil { app.showToast("yt-dlp installed", style: .success) }
                                        else { app.showToast("Homebrew could not install yt-dlp", style: .error) }
                                    }
                                }
                                .buttonStyle(AccentButtonStyle(theme: theme, radius: 9))
                            }
                            Button("Check Again") { app.downloads.refreshTools() }
                                .buttonStyle(HoverButtonStyle(theme: theme, radius: 9, horizontalPadding: 10, verticalPadding: 7))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
                DividerLine()
                textFieldRow("Custom yt-dlp path", subtitle: "Optional. Leave empty to search Homebrew, /usr/local/bin and the app folder.", placeholder: "/opt/homebrew/bin/yt-dlp", text: binding(\.ytDlpPath))
                    .onChange(of: app.settings.data.ytDlpPath) { _, _ in app.downloads.refreshTools() }
                if app.downloads.isInstallingYtDlp || (!app.downloads.installLog.isEmpty && app.downloads.ytDlpPath == nil) {
                    DividerLine()
                    ScrollView {
                        Text(app.downloads.installLog)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(10)
                    }
                    .frame(maxHeight: 120)
                    .padding(12)
                }
            }
            sectionNote(app.downloads.ffmpegPath == nil
                        ? "Downloads run through the external yt-dlp tool, like the original Stream Tube app. Without ffmpeg, SwifTube uses single-file muxed streams (usually up to 360p). Install ffmpeg with Homebrew and click Check Again to unlock 720p, 1080p and higher merged downloads."
                        : "Downloads run through the external yt-dlp tool, like the original Stream Tube app. ffmpeg is available, so high-resolution video and audio streams are merged automatically.")
        }

        VStack(alignment: .leading, spacing: 8) {
            cardHeader("Save location & format")
            card {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Download folder").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                        Text(app.settings.data.downloadDirectory)
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 12)
                    Button("Choose…") { chooseDownloadFolder() }
                        .buttonStyle(HoverButtonStyle(theme: theme, radius: 9, horizontalPadding: 10, verticalPadding: 7))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                    Button("Open") { openDownloadFolder() }
                        .buttonStyle(HoverButtonStyle(theme: theme, radius: 9, horizontalPadding: 10, verticalPadding: 7))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.textSecondary)
                }
                .padding(.horizontal, 16).padding(.vertical, 11)
                DividerLine()
                pickerRow("Default quality", subtitle: "Used by the quick Download item at the top of every download menu.", selection: binding(\.downloadQuality)) {
                    ForEach(DownloadQuality.allCases) { quality in
                        Text(quality.rawValue).tag(quality.rawValue)
                    }
                }
            }
        }
    }

    private func chooseDownloadFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let folder = app.settings.resolvedDownloadFolder()
        let access = folder.beginAccess()
        panel.directoryURL = folder.url
        panel.prompt = "Choose"
        let response = withExtendedLifetime(access) { panel.runModal() }
        guard response == .OK, let url = panel.url else { return }
        do {
            try app.settings.setDownloadDirectory(url)
        } catch {
            app.showToast("Could not save folder access: \(error.localizedDescription)", style: .error)
        }
    }

    private func openDownloadFolder() {
        app.downloads.openDownloadFolder()
    }

    // MARK: - About

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    private var appBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
    }

    @ViewBuilder
    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 18) {
                if app.settings.data.brandingMode == .youtube {
                    Image(nsImage: YouTubeBrandArt.playButton(size: 140))
                        .resizable().interpolation(.high).frame(width: 70, height: 70)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("YouTube")
                            .foregroundStyle(theme.textPrimary)
                            .font(.system(size: 28, weight: .heavy, design: .rounded))
                        Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0") · Native macOS client")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(theme.textSecondary)
                    }
                } else {
                    Image("Logo").resizable().interpolation(.high).frame(width: 70, height: 70)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 0) {
                            Text("Swif").foregroundStyle(theme.textPrimary)
                            Text("Tube").foregroundStyle(theme.accent)
                        }
                        .font(.system(size: 28, weight: .heavy, design: .rounded))
                        Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0") · Native macOS client")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(theme.textSecondary)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(theme)

            VStack(alignment: .leading, spacing: 8) {
                cardHeader("Software Update")
                card {
                    VStack(spacing: 0) {
                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Version \(appVersion) (build \(appBuild))")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(theme.textPrimary)
                                Text("Updates are downloaded from GitHub Releases and verified with Sparkle's EdDSA signature before installing.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 12)
                            Button {
                                app.updater.checkForUpdates()
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                        .font(.system(size: 12, weight: .semibold))
                                    Text("Check for Updates…")
                                        .font(.system(size: 12.5, weight: .semibold))
                                }
                                .foregroundStyle(theme.textPrimary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(theme.chip))
                                .overlay(Capsule().strokeBorder(theme.hairline, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(!app.updater.canCheckForUpdates)
                            .opacity(app.updater.canCheckForUpdates ? 1 : 0.5)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        DividerLine()
                        toggleRow(
                            "Check for updates automatically",
                            subtitle: "Looks for a new release about once a day while SwifTube is running.",
                            isOn: binding(\.autoCheckForUpdates)
                        )
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                cardHeader("About this fork")
                card {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("SwifTube is a fully native macOS Swift YouTube client built on top of Stream Tube by Avaneesh Inamdar. The interface is drawn with SwiftUI and AppKit, and video plays through AVFoundation's AVPlayer with YouTube's HLS manifests — playback needs no browser engine or web view; a web view is only used for the optional browser sign-in.")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.textSecondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("The original Rust/GPUI desktop app and Android sources remain in this repository for reference. SwifTube's sources live in SwifTube/ and are generated into SwifTube.xcodeproj with XcodeGen.")
                            .font(.system(size: 13))
                            .foregroundStyle(theme.textSecondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(16)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                cardHeader("Included in this build")
                card {
                    VStack(alignment: .leading, spacing: 0) {
                        featureRow("Home feed with Explore categories", "sparkles")
                        DividerLine()
                        featureRow("Search with suggestions, URL opening and filters", "magnifyingglass")
                        DividerLine()
                        featureRow("Native HLS playback with HDR10/HLG, quality, speed, captions, chapters, Most replayed graph and PiP", "play.rectangle.fill")
                        DividerLine()
                        featureRow("SponsorBlock auto-skip, DeArrow titles/thumbnails and Return YouTube Dislike", "checkmark.shield.fill")
                        DividerLine()
                        featureRow("Local subscriptions via RSS, history with resume, Favorites, Watch Later and playlists", "books.vertical.fill")
                        DividerLine()
                        featureRow("Channel pages, remote playlists, comments and Shorts", "bolt.fill")
                        DividerLine()
                        featureRow("Offline downloads through yt-dlp", "arrow.down.circle.fill")
                    }
                }
            }

            HStack(spacing: 10) {
                linkButton("Upstream Stream Tube", symbol: "arrow.up.right.square", url: "https://github.com/Avaneesh-Inamdar/Stream-Tube-Desktop")
                linkButton("This Fork", symbol: "chevron.left.forwardslash.chevron.right", url: "https://github.com/Tethgar/Stream-Tube-Desktop")
                linkButton("MIT License", symbol: "doc.text", url: "https://github.com/Avaneesh-Inamdar/Stream-Tube-Desktop/blob/main/LICENSE")
            }

            sectionNote("This app is not affiliated with YouTube or Google. It uses YouTube's public web endpoints, which may change over time. Stream Tube and SwifTube are open source under the MIT License.")
        }
    }

    private func featureRow(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.accent)
                .frame(width: 22)
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(theme.textPrimary)
            Spacer()
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(theme.success)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func linkButton(_ title: String, symbol: String, url: String) -> some View {
        Button {
            if let url = URL(string: url) { NSWorkspace.shared.open(url) }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                Text(title).font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(theme.textPrimary)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(Capsule().fill(theme.chip))
            .overlay(Capsule().strokeBorder(theme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

private struct TheaterDarknessSliderRow: View {
    let title: String
    let isWindowFullScreen: Bool
    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @State private var draftValue: Double?

    private var currentValue: Double {
        draftValue ?? app.settings.data.theaterFadeDarkness(isWindowFullScreen: isWindowFullScreen)
    }

    private func commit(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        var data = app.settings.data
        data.setTheaterFadeDarkness(clamped, isWindowFullScreen: isWindowFullScreen)
        if clamped > 0.001 { data.theaterDimmingEnabled = true }
        app.settings.data = data
        draftValue = nil
    }

    var body: some View {
        let percentage = Int((currentValue * 100).rounded())
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Text("\(percentage)% black when the pointer isn't over the page")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.textSecondary)
            }
            Slider(
                value: Binding(
                    get: { currentValue },
                    set: { draftValue = min(max($0, 0), 1) }
                ),
                in: 0...1,
                onEditingChanged: { editing in
                    if !editing, let draftValue {
                        commit(draftValue)
                    }
                }
            )
            .tint(theme.accent)
            .frame(width: 190)
            Image(systemName: "moon.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.textSecondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .onDisappear {
            if let draftValue { commit(draftValue) }
        }
    }
}

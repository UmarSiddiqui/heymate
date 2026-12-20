//
//  DesktopSettingsView.swift
//  HeyMate
//
//  Settings: a section rail with search, and one page per section.
//
//  The old five-tab bar split topics across tabs (voice lived in three
//  places) and could not be searched. Sections now follow what a person is
//  trying to change — see docs/settings-redesign.md for the audit and the
//  map from old placement to new.
//
//  Two hosts, one set of pieces:
//    • the desktop window shows `SettingsSidebar` as its own sidebar while
//      Settings is open, so there is never a sidebar beside a sidebar;
//    • the Cmd-, Settings window shows `DesktopSettingsView`, which puts
//      the same rail and pages side by side.
//
//  The selected section is stored under `desktopSettingsSelectedTab`, so
//  other code can deep-link to a section by writing that key first.
//

import SwiftUI

/// The standalone Settings window (Cmd-,): rail and pages side by side.
struct DesktopSettingsView: View {
    @ObservedObject var companionManager: CompanionManager
    @StateObject private var navigation = SettingsNavigationModel()

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(navigation: navigation)
                .frame(width: DS.SettingsLayout.railWidth)

            Rectangle()
                .fill(DS.Colors.borderSubtle)
                .frame(width: 1)
                .accessibilityHidden(true)

            SettingsDetailView(companionManager: companionManager, navigation: navigation)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(WorkspaceBackground())
        .preferredColorScheme(.dark)
    }
}

// MARK: - Detail

/// The page for the selected section.
struct SettingsDetailView: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var navigation: SettingsNavigationModel

    /// AppStorage, not State, so a deep link that writes the key while this
    /// view is on screen switches the page.
    @AppStorage(DesktopSettingsTab.storageKey) private var selectedTabRawValue = DesktopSettingsTab.first.rawValue

    private var selectedTab: DesktopSettingsTab {
        DesktopSettingsTab.resolve(selectedTabRawValue)
    }

    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    /// Pages cross-fade with a few points of lift, so moving between
    /// sections feels like turning a page rather than a hard cut.
    private var pageTransition: AnyTransition {
        accessibilityReduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(y: 8)),
                removal: .opacity
            )
    }

    var body: some View {
        ZStack(alignment: .top) {
            page
                .id(selectedTab)
                .transition(pageTransition)
        }
            .animation(accessibilityReduceMotion ? DS.Animation.reducedMotionFade : DS.Animation.settingsPage, value: selectedTab)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(WorkspaceBackground())
            .task {
                // Model catalogs and sign-in status feed the AI and Agents
                // pages, so they load once for Settings, not per page.
                await AISettingsRefresh.refreshCatalogsAndReadiness(companionManager)
            }
    }

    @ViewBuilder
    private var page: some View {
        switch selectedTab {
        case .brain:
            DesktopSettingsAccountsTab(companionManager: companionManager, navigation: navigation)
        case .voice:
            SettingsVoicePane(companionManager: companionManager, navigation: navigation)
        case .control:
            SettingsControlPane(navigation: navigation)
        case .shortcuts:
            SettingsShortcutsPane(companionManager: companionManager, navigation: navigation)
        case .notch:
            SettingsLookPane(companionManager: companionManager, navigation: navigation)
        case .utilities:
            SettingsUtilitiesPane(companionManager: companionManager, navigation: navigation)
        case .devices:
            SettingsPage(tab: .devices, navigation: navigation) {
                PhonePilotSettings(worker: companionManager.phonePilot)
                SettingsPhoneAccessSection(companionManager: companionManager)
            }
        case .general:
            SettingsGeneralPane(companionManager: companionManager, navigation: navigation)
        case .permissions:
            SettingsPermissionsPane(navigation: navigation)
        case .privacy:
            SettingsPrivacyPane(companionManager: companionManager, navigation: navigation)
        }
    }
}

// MARK: - Rail

/// The section rail: search on top, then sections under their group
/// headings. While searching, the rail lists matching settings instead;
/// Return opens the first one, Esc clears the search, Cmd-F focuses it.
struct SettingsSidebar: View {
    @ObservedObject var navigation: SettingsNavigationModel

    /// "HeyMate 1.4.2 (87)" at the foot of the rail, for bug reports.
    static var versionLine: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "HeyMate \(version) (\(build))"
    }
    /// Rows above the search field. The desktop window puts "Back to chat"
    /// and "Integrations" here.
    var header: AnyView?
    /// False while the window shows a page from the header (Integrations),
    /// so no Settings row looks selected.
    var isShowingSettingsPage = true
    /// Called when a Settings row or search result is picked, so the window
    /// can switch back from a header page to Settings.
    var onOpenSettingsPage: (() -> Void)?

    @AppStorage(DesktopSettingsTab.storageKey) private var selectedTabRawValue = DesktopSettingsTab.first.rawValue
    @FocusState private var isSearchFieldFocused: Bool

    // The essentials show their current value beside their name, so the
    // model, voice and approval mode can be checked without opening a page.
    @ObservedObject private var brain = MateAgentSetupController.shared
    @AppStorage(ApprovalMode.preferenceKey) private var approvalModeRawValue = ApprovalMode.askMe.rawValue
    @AppStorage(SpeechStylePreferences.onDeviceVoiceKey) private var onDeviceVoiceRawValue = ""
    @AppStorage(CompanionManager.speakPreferenceKey) private var speakProviderRawValue = ""
    @AppStorage(SilentModePreferences.userDefaultsKey) private var isSilent = false
    @Namespace private var selectionNamespace
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    private var selectedTab: DesktopSettingsTab {
        DesktopSettingsTab.resolve(selectedTabRawValue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let header {
                header
                    .padding(.horizontal, DS.Spacing.sm)
                    .padding(.top, DS.Spacing.sm)
            }

            searchField
                .padding(.horizontal, DS.Spacing.sm + 2)
                .padding(.top, header == nil ? DS.Spacing.md : DS.Spacing.sm)
                .padding(.bottom, DS.Spacing.sm)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if navigation.isSearching {
                        searchResults
                    } else {
                        sectionList
                    }
                }
                .padding(.horizontal, DS.Spacing.sm + 2)
                .padding(.bottom, DS.Spacing.lg)
            }
            .scrollIndicators(.never)

            Text(Self.versionLine)
                .font(DS.Fonts.caption)
                .foregroundColor(DS.Colors.textTertiary)
                .padding(.horizontal, DS.Spacing.md + 2)
                .padding(.bottom, DS.Spacing.md)
                .textSelection(.enabled)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(WorkspaceBackground().ignoresSafeArea())
        .background(
            // Cmd-F from anywhere in Settings.
            Button("Search settings") { isSearchFieldFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        )
    }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(DS.Glyph.small)
                .foregroundColor(DS.Colors.textTertiary)
                .accessibilityHidden(true)
            TextField("Search settings", text: $navigation.searchQuery)
                .textFieldStyle(.plain)
                .font(DS.Fonts.body)
                .foregroundColor(DS.Colors.textPrimary)
                .focused($isSearchFieldFocused)
                .onSubmit {
                    if let first = navigation.searchResults.first {
                        onOpenSettingsPage?()
                        navigation.reveal(first)
                    }
                }
                .onExitCommand { navigation.searchQuery = "" }
                .accessibilityLabel("Search settings")
            if navigation.isSearching {
                Button {
                    navigation.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(DS.Glyph.small)
                        .foregroundColor(DS.Colors.textTertiary)
                        .dsIconHitArea()
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("Clear search")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: DS.ControlSize.regular)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .fill(DS.Colors.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .stroke(isSearchFieldFocused ? DS.Colors.focusRing : DS.Colors.borderSubtle, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var searchResults: some View {
        let results = navigation.searchResults
        if results.isEmpty {
            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text("No matching settings")
                    .font(DS.Fonts.headline)
                    .foregroundColor(DS.Colors.textPrimary)
                Text("Try another word, like “microphone” or “sign in”.")
                    .font(DS.Fonts.caption)
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, DS.Spacing.sm)
            .padding(.top, DS.Spacing.sm)
            .accessibilityElement(children: .combine)
        } else {
            Text(results.count == 1 ? "1 result" : "\(results.count) results")
                .font(DS.Fonts.sectionLabel)
                .foregroundColor(DS.Colors.textTertiary)
                .padding(.horizontal, DS.Spacing.sm)
                .padding(.vertical, DS.Spacing.xs)
                .accessibilityAddTraits(.isHeader)
            ForEach(results) { item in
                SettingsSidebarResultButton(item: item) {
                    onOpenSettingsPage?()
                    navigation.reveal(item)
                }
            }
        }
    }

    // MARK: Sections

    private var sectionList: some View {
        ForEach(DesktopSettingsTabGroup.allCases) { group in
            Text(group.title)
                .font(DS.Fonts.sectionLabel)
                .textCase(.uppercase)
                .tracking(0.8)
                .foregroundColor(DS.Colors.textTertiary)
                .padding(.horizontal, DS.Spacing.sm)
                .padding(.top, group == DesktopSettingsTabGroup.allCases.first ? DS.Spacing.sm : DS.Spacing.xl)
                .padding(.bottom, DS.Spacing.xs)
                .accessibilityAddTraits(.isHeader)

            ForEach(group.tabs) { tab in
                SettingsSidebarItem(
                    title: tab.title,
                    symbolName: tab.symbolName,
                    isSelected: isShowingSettingsPage && tab == selectedTab,
                    detail: detail(for: tab),
                    // Under Reduce Motion the pill fades between items instead.
                    selectionNamespace: accessibilityReduceMotion ? nil : selectionNamespace
                ) {
                    onOpenSettingsPage?()
                    // The selection pill slides and the page turns together.
                    withAnimation(accessibilityReduceMotion ? DS.Animation.reducedMotionFade : DS.Animation.settingsPage) {
                        selectedTabRawValue = tab.rawValue
                    }
                }
            }
        }
    }
}

extension SettingsSidebar {
    /// The live value a rail row shows beside its name, if any.
    func detail(for tab: DesktopSettingsTab) -> String? {
        switch tab {
        case .brain:
            return brain.currentModel.isEmpty ? nil : brain.currentModelName
        case .voice:
            if isSilent { return "Silent" }
            if speakProviderRawValue == VoiceSpeakProvider.elevenLabs.rawValue { return "ElevenLabs" }
            _ = onDeviceVoiceRawValue // Re-read when the voice changes.
            return SpeechStylePreferences.onDeviceVoice
        case .control:
            return (ApprovalMode(rawValue: approvalModeRawValue) ?? .askMe).title
        default:
            return nil
        }
    }
}

/// One rail row. Also used for the desktop window's "Back to chat" and
/// "Integrations" links so the whole rail reads as one list.
struct SettingsSidebarItem: View {
    let title: String
    let symbolName: String
    var isSelected = false
    /// The setting's current value, in small type at the trailing edge.
    var detail: String?
    /// A count that needs attention, such as integrations with errors.
    var badge = 0
    /// When set, the selected fill is one shape that slides between items.
    var selectionNamespace: Namespace.ID?
    let action: () -> Void

    @State private var isHovered = false

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Spacing.sm + 2) {
                Image(systemName: symbolName)
                    .font(DS.Glyph.regular)
                    .foregroundColor(isSelected ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                    .frame(width: DS.SettingsLayout.rowIconWidth)
                    .accessibilityHidden(true)
                Text(title)
                    .font(DS.Fonts.bodyLarge)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundColor(isSelected ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let detail, badge == 0 {
                    Text(detail)
                        .font(DS.Fonts.caption)
                        .foregroundColor(DS.Colors.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(-1)
                }
                if badge > 0 {
                    Text("\(badge)")
                        .font(DS.Fonts.caption)
                        .monospacedDigit()
                        .foregroundColor(isSelected ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                }
            }
            .padding(.horizontal, DS.Spacing.sm + 2)
            .frame(minHeight: DS.SettingsLayout.railItemHeight)
            .background(selectionBackground)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(detail ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .animation(.easeOut(duration: DS.Animation.fast), value: isHovered)
    }

    @ViewBuilder
    private var selectionBackground: some View {
        if isSelected {
            if let selectionNamespace {
                DSSelectionSurface(cornerRadius: DS.CornerRadius.medium)
                    .matchedGeometryEffect(id: "settingsRailSelection", in: selectionNamespace)
            } else {
                DSSelectionSurface(cornerRadius: DS.CornerRadius.medium)
            }
        } else if isHovered {
            shape.fill(Color.white.opacity(0.07))
        }
    }
}

/// A search result: the setting, and the section it lives in.
private struct SettingsSidebarResultButton: View {
    let item: SettingsItem
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Spacing.sm + 2) {
                Image(systemName: item.tab.symbolName)
                    .font(DS.Glyph.small)
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(width: DS.SettingsLayout.rowIconWidth)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(DS.Fonts.bodyLarge)
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(1)
                    Text(item.tab.title)
                        .font(DS.Fonts.caption)
                        .foregroundColor(DS.Colors.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Spacing.sm)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(isHovered ? DS.Colors.surface2 : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .onHover { isHovered = $0 }
        .accessibilityLabel("\(item.title), in \(item.tab.title)")
    }
}

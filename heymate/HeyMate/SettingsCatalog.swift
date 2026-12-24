//
//  SettingsCatalog.swift
//  HeyMate
//
//  The shape of Settings as data: which sections exist and in what order,
//  every setting a person can search for, and the shortcut defaults that
//  "Restore defaults" goes back to.
//
//  Views read titles from here, so the word a row shows and the word search
//  matches can never drift apart. Nothing in this file touches UserDefaults
//  except `SettingsNavigationModel.reveal`, which writes the same selected-
//  section key a deep link does.
//
//  The full audit and the reasoning behind this layout are in
//  docs/settings-redesign.md.
//

import Combine
import Foundation

// MARK: - Sections

/// The Settings sections, in rail order. Raw values are persisted under
/// `storageKey` and written by deep links — never rename one.
///
/// Essentials come first: the brain, the voice, what HeyMate may do, and
/// the shortcuts. Anything that changes what HeyMate does sits on one of
/// those pages, never under an "Advanced" fold.
enum DesktopSettingsTab: String, CaseIterable, Identifiable {
    case brain
    case voice
    case control
    case shortcuts
    case notch
    case utilities
    case devices
    case general
    case permissions
    case privacy

    /// UserDefaults key holding the selected section's raw value.
    static let storageKey = "desktopSettingsSelectedTab"

    /// The page Settings opens on when nothing was picked before.
    static let first: DesktopSettingsTab = .brain

    /// Raw values earlier versions wrote that no longer name a section.
    /// AI usage and File shelf were pages of their own; they are sections
    /// of Utilities now.
    static let legacyAliases: [String: DesktopSettingsTab] = [
        "accounts": .brain, "agents": .brain,
        "aiUsage": .utilities, "fileShelf": .utilities
    ]

    static var accounts: Self { .brain }
    static var agents: Self { .brain }

    /// Settings sections that became the Integrations page. "advanced" was
    /// a catch-all whose only in-app writer was the Composio prompt.
    static let movedToIntegrations: Set<String> = ["connections", "advanced"]

    /// The section a stored or deep-linked raw value means. Unknown values
    /// fall back to the first page rather than an empty pane.
    static func resolve(_ rawValue: String) -> DesktopSettingsTab {
        DesktopSettingsTab(rawValue: rawValue) ?? legacyAliases[rawValue] ?? first
    }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .brain: return "Brain"
        case .voice: return "Voice & captions"
        case .control: return "Control"
        case .shortcuts: return SetupLocalization.text("Shortcuts")
        case .notch: return "Look & notch"
        case .utilities: return "Utilities"
        case .devices: return "Devices"
        case .general: return "General"
        case .permissions: return SetupLocalization.text("Permissions")
        case .privacy: return "Privacy & Data"
        }
    }

    var symbolName: String {
        switch self {
        case .brain: return "brain"
        case .voice: return "waveform"
        case .control: return "cursorarrow.click.2"
        case .shortcuts: return "command"
        case .notch: return "paintpalette"
        case .utilities: return "square.grid.2x2"
        case .devices: return "laptopcomputer.and.iphone"
        case .general: return "gearshape"
        case .permissions: return "lock.shield"
        case .privacy: return "hand.raised"
        }
    }

    var group: DesktopSettingsTabGroup {
        switch self {
        case .brain, .voice, .control, .shortcuts: return .essentials
        case .notch, .utilities, .devices, .general: return .app
        case .permissions, .privacy: return .privacy
        }
    }
}

/// Headings in the section rail.
enum DesktopSettingsTabGroup: String, CaseIterable, Identifiable {
    case essentials
    case app
    case privacy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .essentials: return "Essentials"
        case .app: return "App"
        case .privacy: return "Privacy"
        }
    }

    var tabs: [DesktopSettingsTab] {
        DesktopSettingsTab.allCases.filter { $0.group == self }
    }
}

// MARK: - Searchable settings

/// Every setting search can find. The raw value doubles as the row's scroll
/// anchor, so it must be unique (an enum guarantees that).
enum SettingsItem: String, CaseIterable, Identifiable {
    // General
    case accentColor
    case launchAtLogin
    case showInDock
    case noNotchPlacement
    case cursorCompanion
    case softwareUpdates
    case helpAndFeedback
    case replayIntroduction

    // Shortcuts
    case talkShortcut
    case chatShortcut
    case dictateShortcut
    case doubleTapText
    case doubleTapHandsFree
    case restoreShortcuts

    // Talk & Voice
    case silentMode
    case dictationMode
    case dictationLanguage
    case learnedWords
    case focusedWindow
    case interactionSounds
    case captions
    case captionStyle
    case microphone
    case listenProvider
    case speakProvider
    case onDeviceVoice
    case speechSpeed
    case onDeviceVoiceStyle
    case macVoice
    case elevenLabsKey
    case elevenLabsVoice

    // Notch
    case microApps
    case hoverOpensCard
    case shakeToOpenShelf

    // AI
    case yourAI
    case model
    case effort
    case voiceChat
    case otherEngines
    case helperApps

    // Agents & Control
    case agentSignIn
    case projectFolder
    case computerControl
    case approvalMode
    case chrome
    case backgroundAppControl
    case behaviorContract


    // Permissions
    case permissionList
    case repairShortcuts

    // Devices
    case iphoneCompanion
    case phoneAccess

    // Privacy & Data
    case excludedApps
    case screenRecordings
    case saveChats
    case memories
    case usageAnalytics
    case whatLeavesThisMac
    case eraseData

    var id: String { rawValue }

    var tab: DesktopSettingsTab {
        switch self {
        case .launchAtLogin, .showInDock, .softwareUpdates, .helpAndFeedback, .replayIntroduction:
            return .general
        case .accentColor, .cursorCompanion, .noNotchPlacement, .hoverOpensCard:
            return .notch
        case .talkShortcut, .chatShortcut, .dictateShortcut,
             .doubleTapText, .doubleTapHandsFree, .restoreShortcuts:
            return .shortcuts
        case .silentMode, .dictationMode, .dictationLanguage, .learnedWords, .focusedWindow, .interactionSounds, .captions, .captionStyle,
             .microphone, .listenProvider, .speakProvider, .onDeviceVoice, .speechSpeed, .onDeviceVoiceStyle,
             .macVoice, .elevenLabsKey, .elevenLabsVoice:
            return .voice
        case .microApps, .shakeToOpenShelf:
            return .utilities
        case .yourAI, .model, .effort, .voiceChat, .otherEngines, .helperApps:
            return .brain
        case .approvalMode, .chrome, .computerControl, .backgroundAppControl, .behaviorContract:
            return .control
        case .agentSignIn, .projectFolder:
            return .brain
        case .permissionList, .repairShortcuts:
            return .permissions
        case .iphoneCompanion, .phoneAccess: return .devices
        case .excludedApps, .screenRecordings, .saveChats, .memories, .usageAnalytics, .whatLeavesThisMac, .eraseData:
            return .privacy
        }
    }

    /// The row's title, word for word.
    var title: String {
        switch self {
        case .accentColor: return "Accent color"
        case .launchAtLogin: return "Open at login"
        case .showInDock: return "Show in Dock"
        case .noNotchPlacement: return "Without a notch"
        case .cursorCompanion: return "Show buddy cursor"
        case .softwareUpdates: return "Software updates"
        case .helpAndFeedback: return "Help and feedback"
        case .replayIntroduction: return "Introduction"
        case .talkShortcut: return SetupLocalization.text("Talk")
        case .chatShortcut: return SetupLocalization.text("Chat")
        case .dictateShortcut: return SetupLocalization.text("Dictate")
        case .doubleTapText: return SetupLocalization.text("Typed ask")
        case .doubleTapHandsFree: return SetupLocalization.text("Hands-free talk")
        case .restoreShortcuts: return SetupLocalization.text("Restore default shortcuts")
        case .silentMode: return "Silent mode"
        case .dictationMode: return "Dictation style"
        case .dictationLanguage: return "Dictation language"
        case .learnedWords: return "Learned words"
        case .focusedWindow: return "Look at the front window only"
        case .interactionSounds: return "Interaction sounds"
        case .captions: return "Captions while HeyMate talks"
        case .captionStyle: return "Caption style"
        case .microphone: return "Microphone"
        case .listenProvider: return "Listen with"
        case .speakProvider: return "Speak with"
        case .onDeviceVoice: return "On-device voice"
        case .speechSpeed: return "Speech speed"
        case .onDeviceVoiceStyle: return "Voice"
        case .macVoice: return "Mac voice"
        case .elevenLabsKey: return "ElevenLabs API key"
        case .elevenLabsVoice: return "ElevenLabs voice"
        case .microApps: return "AI usage"
        case .hoverOpensCard: return "Open the card on hover"
        case .shakeToOpenShelf: return "Shake a dragged file to open the shelf"
        case .yourAI: return "Plan or API provider"
        case .model: return "Model"
        case .effort: return "Effort"
        case .voiceChat: return "Voice chat"
        case .otherEngines: return "Other engines"
        case .helperApps: return "Keep helper apps updated"
        case .agentSignIn: return "Agent sign-in"
        case .projectFolder: return "Project folder"
        case .computerControl: return "Let HeyMate use this Mac"
        case .approvalMode: return "Approvals"
        case .chrome: return "Chrome"
        case .backgroundAppControl: return "Background app control"
        case .behaviorContract: return "Honesty and safety rules"
        case .permissionList: return "Permissions"
        case .repairShortcuts: return "Repair keyboard shortcuts"
        case .excludedApps: return "Never capture these apps"
        case .screenRecordings: return "Show in screen recordings"
        case .saveChats: return "Save chats on this Mac"
        case .memories: return "Memories"
        case .usageAnalytics: return "Share usage analytics"
        case .iphoneCompanion: return "iPhone companion"
        case .phoneAccess: return "Reach your mates from a local browser"
        case .whatLeavesThisMac: return "What leaves this Mac"
        case .eraseData: return "Erase HeyMate data"
        }
    }

    /// Other words a person might type for this setting. Not shown.
    var keywords: String {
        switch self {
        case .accentColor: return "theme colour tint swatch appearance look"
        case .launchAtLogin: return "launch startup start login item boot"
        case .showInDock: return "dock icon menu bar app switcher"
        case .noNotchPlacement: return "fake notch menu bar external display monitor"
        case .cursorCompanion: return "pointer follow body companion overlay"
        case .softwareUpdates: return "update version check automatic sparkle release"
        case .helpAndFeedback: return "bug report feature request email support issue permissions github"
        case .replayIntroduction: return "onboarding tutorial welcome replay intro"
        case .talkShortcut: return "push to talk hold key hotkey ask screen circle area region spatial selection"
        case .chatShortcut: return "notch chat type hotkey"
        case .dictateShortcut: return "dictation transcribe type hotkey"
        case .doubleTapText: return "double tap control text box"
        case .doubleTapHandsFree: return "double tap hands free voice activity"
        case .restoreShortcuts: return "reset defaults keys"
        case .silentMode: return "quiet mute public work type no voice"
        case .dictationMode: return "smart literal dictation mode"
        case .dictationLanguage: return "transcription speech recognition locale multilingual automatic"
        case .learnedWords: return "dictionary vocabulary corrections custom words names spelling"
        case .focusedWindow: return "context screen capture focused window front app"
        case .interactionSounds: return "clicks chime blip sound effects feedback audio"
        case .captions: return "subtitles bottom screen read along transcript words hearing"
        case .captionStyle: return "reel punch ink calm big words subtitles look tiktok"
        case .microphone: return "mic input device audio headset airpods"
        case .listenProvider: return "speech recognition transcription parakeet apple elevenlabs stt"
        case .speakProvider: return "text to speech tts phonon kokoro elevenlabs reply voice"
        case .onDeviceVoice: return "download offline private parakeet kokoro model local"
        case .speechSpeed: return "rate fast slow talking pace"
        case .onDeviceVoiceStyle: return "voice character sound kokoro pick choose"
        case .macVoice: return "system voice premium spoken content"
        case .elevenLabsKey: return "elevenlabs api key cloud voice"
        case .elevenLabsVoice: return "elevenlabs voice id clone"
        case .microApps: return "codex claude cursor usage limits rings reset coding"
        case .hoverOpensCard: return "hover peek notch card expand"
        case .shakeToOpenShelf: return "file shelf shake drag drop notch mouth blob eat utility"
        case .yourAI: return "claude chatgpt codex gemini google opencode deepseek api provider model plan subscription sign in brain"
        case .model: return "claude chatgpt gpt sonnet opus haiku model"
        case .effort: return "reasoning thinking effort"
        case .voiceChat: return "voice conversation talk"
        case .otherEngines: return "opencode custom api server anthropic compatible endpoint"
        case .helperApps: return "cli codex claude opencode update helper"
        case .agentSignIn: return "agents jobs terminal sign out account login"
        case .projectFolder: return "sandbox projects folder finder"
        case .computerControl: return "computer use accessibility automation click type control"
        case .approvalMode: return "ask me full access approve approval permission prompts auto yolo"
        case .chrome: return "chrome browser extension tabs web pages signed in tab group brave edge"
        case .backgroundAppControl: return "cua driver background"
        case .behaviorContract: return "behavior contract rules honesty safety edit"
        case .permissionList: return "permission allow accessibility screen recording microphone speech notifications calendar reminders contacts"
        case .repairShortcuts: return "control option ctrl opt hotkey shortcut keyboard not working input monitoring accessibility reset repair"
        case .excludedApps: return "exclude bundle id password manager screenshot capture block"
        case .screenRecordings: return "screenshot share screen hide recording zoom"
        case .saveChats: return "chat history conversations remember save"
        case .memories: return "memory forget remember"
        case .usageAnalytics: return "analytics consent tracking usage privacy posthog opt in opt out turn off"
        case .iphoneCompanion: return "phone mobile iphone ios testflight pair qr sync workspace mac"
        case .phoneAccess: return "browser android phone pair qr wifi local network inbox"
        case .whatLeavesThisMac: return "cloud data privacy sent"
        case .eraseData: return "delete reset wipe erase remove all data"
        }
    }
}

// MARK: - Search

enum SettingsSearch {
    /// Folds case and diacritics so "usage" finds "Coding usage" and "resume"
    /// would find "résumé".
    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    /// Settings matching every word of `query`, best match first: titles
    /// that start with the query, then titles containing it, then matches
    /// only in a synonym or the section name. Ties keep catalog order.
    static func results(for query: String) -> [SettingsItem] {
        let words = normalized(query)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard !words.isEmpty else { return [] }

        let whole = words.joined(separator: " ")
        var scored: [(item: SettingsItem, score: Int, order: Int)] = []

        for (order, item) in SettingsItem.allCases.enumerated() {
            guard ![SettingsItem.macVoice, .model, .effort, .voiceChat, .otherEngines, .helperApps, .agentSignIn, .projectFolder, .computerControl, .backgroundAppControl, .behaviorContract].contains(item) else { continue }
            let title = normalized(item.title)
            let haystack = [title, normalized(item.keywords), normalized(item.tab.title)]
                .joined(separator: " ")
            guard words.allSatisfy({ haystack.contains($0) }) else { continue }

            let score: Int
            if title.hasPrefix(whole) {
                score = 0
            } else if title.contains(whole) {
                score = 1
            } else if words.allSatisfy({ title.contains($0) }) {
                score = 2
            } else {
                score = 3
            }
            scored.append((item, score, order))
        }

        return scored
            .sorted { ($0.score, $0.order) < ($1.score, $1.order) }
            .map(\.item)
    }
}

// MARK: - Navigation

/// Search text and "take me to this row" requests, shared by the section
/// rail and the page. The selected section itself stays in UserDefaults
/// (`DesktopSettingsTab.storageKey`) so deep links keep working.
@MainActor
final class SettingsNavigationModel: ObservableObject {
    struct RevealRequest: Equatable {
        let item: SettingsItem
        let id = UUID()
    }

    @Published var searchQuery = ""
    /// A row a page should scroll to. Cleared once a page has scrolled.
    @Published private(set) var revealRequest: RevealRequest?
    /// The row currently washed with the reveal highlight.
    @Published private(set) var highlightedItem: SettingsItem?

    private var highlightClearTask: Task<Void, Never>?

    var isSearching: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var searchResults: [SettingsItem] {
        SettingsSearch.results(for: searchQuery)
    }

    /// Opens the item's section and asks that page to scroll to it.
    func reveal(_ item: SettingsItem) {
        UserDefaults.standard.set(item.tab.rawValue, forKey: DesktopSettingsTab.storageKey)
        searchQuery = ""
        revealRequest = RevealRequest(item: item)
    }

    /// Called by the page once it has scrolled; starts the highlight.
    func didReveal(_ request: RevealRequest) {
        guard revealRequest == request else { return }
        revealRequest = nil
        highlightedItem = request.item
        highlightClearTask?.cancel()
        highlightClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(DS.SettingsLayout.revealHighlightSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.highlightedItem = nil
        }
    }
}

// MARK: - Shortcut defaults

/// The four hold-to-talk roles, their shipped defaults, and which of them
/// currently share a combo.
enum SettingsShortcutRole: String, CaseIterable, Identifiable {
    case talk
    case chat
    case dictate

    var id: String { rawValue }

    /// Must match the fallbacks in `PushToTalkShortcut`.
    var defaultOption: PushToTalkShortcut.Option {
        switch self {
        case .talk: return .controlOption
        case .chat: return .controlCommand
        case .dictate: return .function
        }
    }

    var item: SettingsItem {
        switch self {
        case .talk: return .talkShortcut
        case .chat: return .chatShortcut
        case .dictate: return .dictateShortcut
        }
    }

    /// Roles whose combo is also assigned to another role. Two roles on one
    /// combo means whichever press started first wins, so the UI warns.
    static func conflictingRoles(
        in assignments: [SettingsShortcutRole: PushToTalkShortcut.Option]
    ) -> Set<SettingsShortcutRole> {
        var rolesByOption: [PushToTalkShortcut.Option: [SettingsShortcutRole]] = [:]
        for role in allCases {
            guard let option = assignments[role] else { continue }
            rolesByOption[option, default: []].append(role)
        }
        return Set(rolesByOption.values.filter { $0.count > 1 }.flatMap { $0 })
    }
}

/// Shipped defaults for the double-tap channels. Must match the fallbacks in
/// `ModifierDoubleTapPreferences`.
enum SettingsDoubleTapDefaults {
    static let isTextEnabled = false
    static let textShortcut: ModifierDoubleTapShortcut = .control
    static let isHandsFreeEnabled = false
    static let handsFreeShortcut: ModifierDoubleTapShortcut = .controlFunction
}

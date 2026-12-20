//
//  SettingsControlPane.swift
//  HeyMate
//
//  Settings › Control: what HeyMate may do on this Mac and in Chrome.
//  Approvals, Chrome and app notes used to sit under Privacy › Permissions,
//  next to the macOS grants, where nobody looked for them. Permissions now
//  keeps only the macOS switches.
//

import SwiftUI

struct SettingsControlPane: View {
    @ObservedObject var navigation: SettingsNavigationModel
    @ObservedObject private var chrome = BrowserBridge.shared

    @AppStorage(ApprovalMode.preferenceKey) private var approvalMode = ApprovalMode.askMe.rawValue

    var body: some View {
        SettingsPage(tab: .control, navigation: navigation) {
            Text("What HeyMate may do on this Mac and in Chrome.")
                .font(DS.Fonts.bodyLarge)
                .foregroundStyle(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            approvalsSection
            whereItWorksSection
        }
    }

    // MARK: Approvals

    private var approvalsSection: some View {
        SettingsSection(
            "Approvals",
            footer: "Sending, deleting, paying, passwords and keys like ⌘Q always ask, in either mode."
        ) {
            SettingsChoiceRow(
                ApprovalMode.askMe.title,
                subtitle: "HeyMate asks before it clicks, types, edits an app, or starts a job.",
                systemImage: "hand.raised",
                isSelected: approvalMode != ApprovalMode.fullAccess.rawValue,
                item: .approvalMode
            ) {
                approvalMode = ApprovalMode.askMe.rawValue
            }
            SettingsDivider()
            SettingsChoiceRow(
                ApprovalMode.fullAccess.title,
                subtitle: "Clicks, typing, app edits and job plans run without asking.",
                systemImage: "bolt",
                isSelected: approvalMode == ApprovalMode.fullAccess.rawValue
            ) {
                approvalMode = ApprovalMode.fullAccess.rawValue
            }
        }
    }

    // MARK: Where it can work

    private var whereItWorksSection: some View {
        SettingsSection(
            "Where it can work",
            footer: chrome.isConnected
                ? "In Chrome, HeyMate reads any tab but clicks and types only in its own HeyMate tab group, and never into password or card fields. App notes are tips it reads before it clicks or types in an app; it still asks before sending, deleting or paying."
                : "Chrome setup: Set up opens Chrome's extensions page and the HeyMate folder (its path is copied). Turn on Developer mode, choose Load unpacked, and pick that folder."
        ) {
            SettingsRow(
                SettingsItem.chrome.title,
                subtitle: chrome.isConnected
                    ? "Connected" + (chrome.extensionVersion.map { ", extension \($0)" } ?? "")
                    : "Not connected",
                item: .chrome
            ) {
                Button(chrome.isConnected ? "Show folder" : "Set up…") { chrome.openSetup() }
                    .dsCapsuleButtonStyle(chrome.isConnected ? .secondary : .primary)
                    .help(BrowserBridge.extensionFolderPath)
            }
            SettingsDivider()
            SettingsRow(
                "App notes",
                subtitle: "Your own tips for each app, like where it keeps its Send button."
            ) {
                Button("Edit…") { AppNotes.openPersonalFile() }
                    .dsCapsuleButtonStyle(.secondary)
                    .help(AppNotes.fileURL.path)
            }
        }
    }
}

//
//  SettingsPermissionsPane.swift
//  HeyMate
//
//  Settings › Permissions: every permission in one place, and a way out
//  when the keyboard shortcuts go quiet. That happens most after an update,
//  when macOS keeps the switch for the old build and refuses the new one.
//

import AppKit
import SwiftUI

struct SettingsPermissionsPane: View {
    @ObservedObject var navigation: SettingsNavigationModel
    @ObservedObject private var guide = PermissionGuide.shared
    @ObservedObject private var chrome = BrowserBridge.shared

    @State private var repairNote: String?
    @AppStorage(ApprovalMode.preferenceKey) private var approvalMode = ApprovalMode.askMe.rawValue
    @State private var showsResetConfirmation = false
    @State private var showsTroubleshooting = false

    /// The shortcuts' event tap needs Accessibility and nothing else.
    private var shortcutsWork: Bool {
        guide.isGranted(.accessibility)
    }

    var body: some View {
        SettingsPage(tab: .permissions, navigation: navigation) {
            SetupCheckSection(navigation: navigation)
            if !shortcutsWork {
                shortcutsOffSection
            }
            approvalsSection
            appNotesSection
            chromeSection
            SettingsSection(SetupLocalization.text("All permissions")) {
                PermissionChecklist()
                    .settingsRowInsets()
                    .settingsAnchor(.permissionList)
            }
            repairSection
        }
        .environment(\.layoutDirection, SetupLocalization.isRightToLeft ? .rightToLeft : .leftToRight)
        .onChange(of: navigation.revealRequest, initial: true) { _, request in
            if request?.item == .repairShortcuts { showsTroubleshooting = true }
        }
        .onAppear { guide.startWatching() }
        .onDisappear { guide.stopWatching() }
        .confirmationDialog("Reset HeyMate's Accessibility permission?", isPresented: $showsResetConfirmation) {
            Button("Reset Accessibility", role: .destructive, action: repair)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Use this only if enabling the installed HeyMate app still fails. Reset removes its current Accessibility entry; you must allow it again in System Settings.")
        }
    }

    // MARK: Approvals

    private var approvalsSection: some View {
        SettingsSection(
            footer: "Sending, deleting, paying, passwords and keys like ⌘Q always ask, in either mode."
        ) {
            SettingsRow(
                SettingsItem.approvalMode.title,
                subtitle: approvalMode == ApprovalMode.fullAccess.rawValue
                    ? "Clicks, typing, app edits and job plans run without asking."
                    : "HeyMate asks before it clicks, types, edits an app, or starts a job.",
                item: .approvalMode
            ) {
                DSSegmentedControl(
                    accessibilityTitle: SettingsItem.approvalMode.title,
                    selection: $approvalMode,
                    segments: ApprovalMode.allCases.map { DSSegment(value: $0.rawValue, title: $0.title) },
                    width: DS.SettingsLayout.segmentedWidth
                )
            }
        }
    }

    // MARK: App notes

    private var appNotesSection: some View {
        SettingsSection(
            footer: "Short tips heyMate reads before it clicks or types in an app, like where an app keeps its Send button. A few are built in; yours are added after them. They're tips, so heyMate still asks before sending, deleting or paying."
        ) {
            SettingsRow(
                "App notes",
                subtitle: "Your own tips, one file, one section per app"
            ) {
                Button("Edit…") { AppNotes.openPersonalFile() }
                    .dsCapsuleButtonStyle(.secondary)
                    .help(AppNotes.fileURL.path)
            }
        }
    }

    // MARK: Chrome

    private var chromeSection: some View {
        SettingsSection(
            footer: chrome.isConnected
                ? "HeyMate works in a HeyMate tab group in your Chrome. It reads any tab, but clicks and types only in its own tabs, and never into password or card fields."
                : "One-time setup: Set up opens Chrome's extensions page and the HeyMate folder (its path is copied). Turn on Developer mode, choose Load unpacked, and pick that folder."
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
        }
    }

    // MARK: Shortcuts off

    private var shortcutsOffSection: some View {
        SettingsSection {
            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                HStack(spacing: DS.Spacing.sm) {
                    Image(systemName: "keyboard.badge.exclamationmark")
                        .font(DS.Glyph.regular)
                        .foregroundColor(DS.Colors.warningText)
                    Text("Keyboard shortcuts are off")
                        .font(DS.Fonts.headline)
                        .foregroundColor(DS.Colors.textPrimary)
                }
                Text("⌃⌥ and the other shortcuts only work while HeyMate is in front. To hear them in every app, HeyMate needs Accessibility.")
                    .font(DS.Fonts.body)
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 4) {
                    step(1, "Press Open System Settings below.")
                    step(2, "Enable /Applications/HeyMate.app in the list.")
                    step(3, "Not listed? Use + to add that app, or drag it from the card below.")
                    step(4, "If macOS asks, quit and reopen HeyMate to apply the grant.")
                }
                Button("Open System Settings") {
                    Task { await guide.request(.accessibility) }
                }
                .dsCapsuleButtonStyle(.primary)
                NotchAppDropTile(
                    missingAccessibility: !guide.isGranted(.accessibility),
                    missingScreenRecording: false
                )
                .padding(.top, 4)
            }
            .settingsRowInsets()
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(number).")
                .font(DS.Fonts.caption.weight(.semibold))
                .foregroundColor(DS.Colors.textTertiary)
                .frame(width: 14, alignment: .trailing)
            Text(text)
                .font(DS.Fonts.caption)
                .foregroundColor(DS.Colors.textSecondary)
        }
    }

    // MARK: Repair

    private var repairSection: some View {
        SettingsSection {
            SettingsDisclosureRow(
                "Troubleshoot keyboard shortcuts",
                subtitle: "For shortcuts that still fail after you enable Accessibility.",
                isExpanded: $showsTroubleshooting
            ) {
                SettingsDivider()
                SettingsRow(
                    SettingsItem.repairShortcuts.title,
                    subtitle: "Removes HeyMate’s current Accessibility entry so you can allow it again.",
                    systemImage: "wrench.and.screwdriver",
                    item: .repairShortcuts
                ) {
                    Button("Reset Accessibility…") { showsResetConfirmation = true }
                        .dsCapsuleButtonStyle(.secondary)
                }
                if let repairNote {
                    SettingsInlineHelp(repairNote)
                        .settingsRowContentInsets()
                        .padding(.bottom, DS.Spacing.sm)
                }
            }
        }
    }

    private func repair() {
        let didReset = MacPermissions.resetAndRequestAccessibility()
        PermissionGuide.markAsked(.accessibility)
        repairNote = didReset
            ? "Done. Allow HeyMate in the prompt, or switch it on in System Settings."
            : "Couldn't clear the old entry. In System Settings, select HeyMate, press −, then add it again with +."
        Task { await guide.refresh() }
    }
}

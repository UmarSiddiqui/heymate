//
//  DesktopSupportingViews.swift
//  HeyMate
//
//  The Memory page. The notch micro-apps and privacy pages that used to live
//  here are Settings sections now (SettingsNotchPane, SettingsPrivacyPane).
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Profile

/// What HeyMate has organised about the person: goals, projects and the
/// rest. Each line can be removed; a rebuild never adds it back.
struct PersonProfileCard: View {
    @ObservedObject var companionManager: CompanionManager
    @State private var isConfirmingClear = false

    private var profile: PersonProfile { companionManager.personProfile }

    var body: some View {
        DesktopCard(title: "Your profile") {
            VStack(alignment: .leading, spacing: 12) {
                Text(profile.isEmpty
                     ? "Once HeyMate has a few memories, your AI organises them here: your goals, projects, people and boundaries. Mates use it to suggest work across everything you're working on, not just the last thing you said."
                     : "Your AI organises this from your memories and recent asks. Mates use it to spread suggestions across your goals. Remove anything that's wrong.")
                    .font(DS.Fonts.body)
                    .foregroundColor(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !profile.isEmpty {
                    group("Goals", profile.goals.map { goal in
                        (goal.status == "active" ? goal.text : "\(goal.text) (\(goal.status))", goal.text)
                    }) { profile, text in profile.goals.removeAll { $0.text == text } }
                    group("Projects", profile.projects.map { project in
                        let line = project.detail.isEmpty ? project.name : "\(project.name): \(project.detail)"
                        return (line, project.name)
                    }) { profile, name in profile.projects.removeAll { $0.name == name } }
                    group("Who you are", profile.about.map { ($0, $0) }) { profile, text in profile.about.removeAll { $0 == text } }
                    group("People", profile.people.map { ($0, $0) }) { profile, text in profile.people.removeAll { $0 == text } }
                    group("Routines", profile.routines.map { ($0, $0) }) { profile, text in profile.routines.removeAll { $0 == text } }
                    group("Tools", profile.tools.map { ($0, $0) }) { profile, text in profile.tools.removeAll { $0 == text } }
                    group("Boundaries", profile.boundaries.map { ($0, $0) }) { profile, text in profile.boundaries.removeAll { $0 == text } }
                }

                HStack(spacing: 10) {
                    Button(companionManager.isRebuildingPersonProfile ? "Updating…" : (profile.isEmpty ? "Build it now" : "Rebuild now")) {
                        companionManager.refreshPersonProfileIfNeeded(force: true)
                    }
                    .buttonStyle(DSSecondaryButtonStyle(isFullWidth: false))
                    .disabled(companionManager.isRebuildingPersonProfile || companionManager.memoryItems.isEmpty)
                    if let updated = profile.updatedAt {
                        Text("Updated \(updated.formatted(.relative(presentation: .named)))")
                            .font(DS.Fonts.caption)
                            .foregroundColor(DS.Colors.textTertiary)
                    }
                    Spacer()
                    if !profile.isEmpty {
                        Button("Clear profile") { isConfirmingClear = true }
                            .buttonStyle(DSDestructiveButtonStyle())
                    }
                }
            }
        }
        .confirmationDialog("Clear your profile?", isPresented: $isConfirmingClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { companionManager.clearPersonProfile() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your memories stay. HeyMate builds a new profile from them later.")
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ lines: [(shown: String, key: String)],
                       remove: @escaping (inout PersonProfile, String) -> Void) -> some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(DS.Fonts.sectionLabel)
                    .foregroundColor(DS.Colors.textTertiary)
                ForEach(lines, id: \.key) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(line.shown)
                            .font(DS.Fonts.body)
                            .foregroundColor(DS.Colors.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button {
                            companionManager.updatePersonProfile { profile in
                                remove(&profile, line.key)
                                profile.removed.append(line.shown)
                            }
                        } label: {
                            Image(systemName: "xmark").font(DS.Glyph.small)
                        }
                        .buttonStyle(.plain)
                        .foregroundColor(DS.Colors.textTertiary)
                        .pointerCursor()
                        .help("Remove this line. HeyMate won't add it back.")
                        .accessibilityLabel("Remove \(line.shown)")
                    }
                }
            }
        }
    }
}

// MARK: - Memory

struct DesktopMemoryView: View {
    @ObservedObject var companionManager: CompanionManager
    @State private var editingMemoryID: UUID?
    @State private var editingDraft = ""
    @State private var memoryIDPendingForget: UUID?
    @State private var isConfirmingForgetOne = false
    @State private var isConfirmingForgetEverything = false
    @State private var isConfirmingDeleteSavedChats = false

    var body: some View {
        DesktopPage(
            title: "Memory",
            subtitle: "Text only, on this Mac. Screenshots are never kept."
        ) {
            DesktopCard(title: "Behavior") {
                VStack(alignment: .leading, spacing: 10) {
                    // Same switch as Settings › Privacy & Data, bound to the
                    // same property.
                    Toggle(isOn: $companionManager.rememberConversationsEnabled) {
                        SettingsRowLabel(
                            title: SettingsItem.saveChats.title,
                            subtitle: "Off stops new saves; stored chats stay."
                        )
                    }
                    .toggleStyle(DSSwitchToggleStyle())

                    Button("Delete saved chats") {
                        isConfirmingDeleteSavedChats = true
                    }
                    .buttonStyle(DSDestructiveButtonStyle())
                }
            }

            PersonProfileCard(companionManager: companionManager)

            if companionManager.memoryItems.isEmpty {
                DesktopEmptyState(
                    symbolName: "brain",
                    title: "Nothing remembered yet",
                    message: "HeyMate writes a memory when something is worth carrying between conversations."
                )
            } else {
                DesktopCard(title: "Stored memories") {
                    VStack(spacing: 0) {
                        ForEach(companionManager.memoryItems) { item in
                            memoryRow(item)
                            Divider().opacity(0.2)
                        }
                        HStack {
                            Button("Export") { exportMemories() }
                                .buttonStyle(DSSecondaryButtonStyle(isFullWidth: false))
                            Spacer()
                            Button("Forget everything") { isConfirmingForgetEverything = true }
                                .buttonStyle(DSDestructiveButtonStyle())
                        }
                        .padding(.top, 8)
                    }
                }
            }
        }
        .confirmationDialog(
            "Delete saved chats?",
            isPresented: $isConfirmingDeleteSavedChats,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                companionManager.clearAllChats()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Chats already stored on this Mac are removed. Memories stay.")
        }
        .confirmationDialog(
            "Delete everything HeyMate remembers?",
            isPresented: $isConfirmingForgetEverything,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                editingMemoryID = nil
                editingDraft = ""
                companionManager.clearAllMemory()
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Forget this memory?",
            isPresented: $isConfirmingForgetOne,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let id = memoryIDPendingForget {
                    if editingMemoryID == id {
                        editingMemoryID = nil
                        editingDraft = ""
                    }
                    companionManager.deleteMemory(id: id)
                }
                memoryIDPendingForget = nil
            }
            Button("Cancel", role: .cancel) { memoryIDPendingForget = nil }
        }
    }

    @ViewBuilder
    private func memoryRow(_ item: MemoryItem) -> some View {
        if editingMemoryID == item.id {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Memory", text: $editingDraft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .font(DS.Fonts.body)
                HStack(spacing: 8) {
                    Button("Save") { saveEditingMemory(id: item.id) }
                        .buttonStyle(DSSecondaryButtonStyle(isFullWidth: false))
                        .disabled(editingDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Cancel") {
                        editingMemoryID = nil
                        editingDraft = ""
                    }
                    .buttonStyle(.plain)
                    .font(DS.Fonts.body)
                    .foregroundColor(DS.Colors.textSecondary)
                    .pointerCursor()
                    Spacer(minLength: 0)
                }
            }
            .padding(.vertical, 6)
        } else {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.text)
                        .font(DS.Fonts.body)
                        .fixedSize(horizontal: false, vertical: true)
                    Text((item.updatedAt == nil ? "Saved " : "Edited ") + (item.updatedAt ?? item.createdAt).formatted(date: .abbreviated, time: .shortened))
                        .font(DS.Fonts.micro)
                        .foregroundColor(DS.Colors.textTertiary)
                    Text(memoryScopeLabel(item))
                        .font(DS.Fonts.micro)
                        .foregroundColor(DS.Colors.textTertiary)
                    if let conversationID = item.sourceConversationID,
                       conversationID == companionManager.currentChat.id || companionManager.savedChats.contains(where: { $0.id == conversationID }) {
                        Button("View conversation") { companionManager.openChat(id: conversationID) }
                            .buttonStyle(.plain)
                            .font(DS.Fonts.micro)
                            .foregroundColor(DS.Colors.textSecondary)
                    }
                }
                Spacer(minLength: 0)
                Button("Edit") {
                    editingMemoryID = item.id
                    editingDraft = item.text
                }
                .buttonStyle(.plain)
                .font(DS.Fonts.caption)
                .foregroundColor(DS.Colors.textSecondary)
                .pointerCursor()
                Button {
                    memoryIDPendingForget = item.id
                    isConfirmingForgetOne = true
                } label: {
                    Image(systemName: "trash")
                        .foregroundColor(DS.Colors.destructiveText)
                        .dsIconHitArea()
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("Forget this")
            }
            .padding(.vertical, 6)
        }
    }

    private func memoryScopeLabel(_ item: MemoryItem) -> String {
        if item.mateID == MemoryContext.heyMateTalkOwnerID { return "Only HeyMate Talk" }
        if let mateID = item.mateID {
            let name = companionManager.mates.first { $0.id == mateID }?.name ?? "Deleted agent"
            return "Only \(name)"
        }
        if item.kind == .sessionSummary {
            return "Older unassigned summary · kept here, not used in replies"
        }
        return "Shared with all agents"
    }

    private func saveEditingMemory(id: UUID) {
        let trimmed = editingDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        companionManager.updateMemory(id: id, text: trimmed)
        editingMemoryID = nil
        editingDraft = ""
    }

    private func exportMemories() {
        let exported = memoryExportText(companionManager.memoryItems)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(exported, forType: .string)
        presentMemoryExportSavePanel(exported)
    }

    private func memoryExportText(_ items: [MemoryItem]) -> String {
        items.map { item in
            let stamp = (item.updatedAt ?? item.createdAt).formatted(date: .abbreviated, time: .shortened)
            let source = item.sourceConversationID.map { "\nConversation: \($0.uuidString)" } ?? ""
            return "\(stamp) · \(memoryScopeLabel(item))\n\(item.text)\(source)"
        }
        .joined(separator: "\n\n")
    }

    private func presentMemoryExportSavePanel(_ exported: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "HeyMate-memories.txt"
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            try? exported.write(to: destination, atomically: true, encoding: .utf8)
        }
    }
}

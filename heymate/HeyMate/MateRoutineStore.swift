//
//  MateRoutineStore.swift
//  HeyMate
//
//  Application Support/heymate/routines.json, plus routines-more.json for
//  schedules added in 1.0.92 (weekdays, one day a week, minutes). A build
//  from before then decodes routines.json as one array and loses all of it
//  on a case it does not know, so the new kinds never go in that file.
//

import Foundation

@MainActor
final class FileMateRoutineStore {

    private let fileURL: URL
    private let extendedFileURL: URL
    private var routines: [MateRoutine]

    init(fileURL: URL) {
        self.fileURL = fileURL
        self.extendedFileURL = Self.extendedFileURL(for: fileURL)
        self.routines = Self.read(fileURL) + Self.read(extendedFileURL)
    }

    nonisolated static func extendedFileURL(for fileURL: URL) -> URL {
        let stem = fileURL.deletingPathExtension().lastPathComponent
        return fileURL.deletingLastPathComponent().appendingPathComponent("\(stem)-more.json")
    }

    /// Reads what it can: one unreadable routine does not cost the rest.
    private static func read(_ url: URL) -> [MateRoutine] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(LossyArray<MateRoutine>.self, from: data) else { return [] }
        return decoded.elements
    }

    func loadAll() -> [MateRoutine] {
        routines.sorted { $0.nextRunAt < $1.nextRunAt }
    }

    @discardableResult
    func upsert(_ routine: MateRoutine) -> Bool {
        let isExtended = routine.schedule.isExtended
        let target = isExtended ? extendedFileURL : fileURL
        let updated = routines.filter { $0.id != routine.id } + [routine]
        let originalTarget = routines.filter { $0.schedule.isExtended == isExtended }
        let previous = routines.first { $0.id == routine.id }
        do {
            try Self.encode(updated.filter { $0.schedule.isExtended == isExtended }).write(to: target, options: .atomic)
            if let previous, previous.schedule.isExtended != isExtended {
                let oldFile = isExtended ? fileURL : extendedFileURL
                do {
                    try Self.encode(updated.filter { $0.schedule.isExtended != isExtended }).write(to: oldFile, options: .atomic)
                } catch {
                    // Keep the original routine in its old file if moving it fails.
                    try Self.encode(originalTarget).write(to: target, options: .atomic)
                    throw error
                }
            }
            routines = updated
            return true
        } catch {
            reportPersistenceError(error)
            return false
        }
    }

    /// A proposal creates one routine. Commit its file before reporting success.
    func insertProposalRoutine(_ routine: MateRoutine) -> Bool {
        guard !routines.contains(where: { $0.id == routine.id }) else { return false }
        return upsert(routine)
    }

    @discardableResult
    func delete(id: UUID) -> Bool {
        guard let existing = routines.first(where: { $0.id == id }) else { return false }
        let retained = routines.filter { $0.id != id }
        let isExtended = existing.schedule.isExtended
        let target = isExtended ? extendedFileURL : fileURL
        let partition = retained.filter { $0.schedule.isExtended == isExtended }
        do {
            try Self.encode(partition).write(to: target, options: .atomic)
            if isExtended, partition.isEmpty {
                try? FileManager.default.removeItem(at: target)
            }
            routines = retained
            return true
        } catch {
            reportPersistenceError(error)
            return false
        }
    }

    func deleteAll(mateID: UUID) {
        routines.removeAll { $0.mateID == mateID }
        persist()
    }

    nonisolated static func appSupportFileURL() -> URL {
        let applicationSupportDirectory = HeyMateDataDirectory.applicationSupportURL
        let heymateDirectory = applicationSupportDirectory.appendingPathComponent("heymate", isDirectory: true)
        try? FileManager.default.createDirectory(at: heymateDirectory, withIntermediateDirectories: true)
        return heymateDirectory.appendingPathComponent("routines.json")
    }

    private func persist() {
        do {
            let extended = routines.filter(\.schedule.isExtended)
            try Self.encode(routines.filter { !$0.schedule.isExtended }).write(to: fileURL, options: .atomic)
            if extended.isEmpty {
                try? FileManager.default.removeItem(at: extendedFileURL)
            } else {
                try Self.encode(extended).write(to: extendedFileURL, options: .atomic)
            }
        } catch {
            // Best-effort: an unwritable volume should not crash the app.
            reportPersistenceError(error)
        }
    }

    private static func encode(_ routines: [MateRoutine]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(routines)
    }

    private func reportPersistenceError(_ error: Error) {
        UserDefaults.standard.set(error.localizedDescription, forKey: "heymate.lastPersistError")
        NotificationCenter.default.post(name: Notification.Name("heymate.persistFailed"), object: nil)
    }
}

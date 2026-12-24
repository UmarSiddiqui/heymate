//
//  MemoryRepositoryTests.swift
//  HeyMateTests
//
//  Tests for the JSON-file memory store: ordering, cross-instance
//  persistence, targeted delete, deleteAll, session-summary trimming that
//  spares preferences/projectFacts, and corrupt-file resilience. Every
//  suite writes into its own temporary directory so parallel tests never
//  share state and the user's real Application Support store is untouched.
//

import Foundation
import Testing
@testable import HeyMate

@MainActor
struct MemoryRepositoryTests {

    @Test func legacyMemoriesDecodeWithoutAssigningAnUnprovenOwner() throws {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }
        let summary = makeItem(kind: .sessionSummary, text: "old conversation", minutesAfterEpochBase: 1)
        let preference = makeItem(kind: .preference, text: "prefer short answers", minutesAfterEpochBase: 2)
        let data = try JSONEncoder().encode([summary, preference])
        let records = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        #expect(records.allSatisfy { $0["mateID"] == nil })
        try data.write(to: storeFileURL)

        let restored = FileMemoryRepository(fileURL: storeFileURL).loadAll()
        #expect(restored == [summary, preference])
        #expect(MemoryContext.items(restored, for: UUID()) == [preference])
    }

    @Test func promptContextSharesDurableKnowledgeButScopesConversationSummaries() {
        let firstID = UUID()
        let secondID = UUID()
        let sharedPreference = makeItem(kind: .preference, text: "shared preference", minutesAfterEpochBase: 1)
        let sharedFact = makeItem(kind: .projectFact, text: "shared fact", minutesAfterEpochBase: 2)
        let legacySummary = makeItem(kind: .sessionSummary, text: "unknown owner", minutesAfterEpochBase: 3)
        var firstSummary = makeItem(kind: .sessionSummary, text: "first conversation", minutesAfterEpochBase: 4)
        firstSummary.mateID = firstID
        var secondSummary = makeItem(kind: .sessionSummary, text: "second conversation", minutesAfterEpochBase: 5)
        secondSummary.mateID = secondID
        var firstPreference = makeItem(kind: .preference, text: "first preference", minutesAfterEpochBase: 6)
        firstPreference.mateID = firstID
        let all = [sharedPreference, sharedFact, legacySummary, firstSummary, secondSummary, firstPreference]

        #expect(MemoryContext.items(all, for: firstID) == [sharedPreference, sharedFact, firstSummary, firstPreference])
        #expect(MemoryContext.items(all, for: secondID) == [sharedPreference, sharedFact, secondSummary])
        #expect(MemoryContext.items(all, for: nil) == [sharedPreference, sharedFact])
    }

    @Test func updatingOneMateSummaryPreservesOtherMatesAndLegacyRecords() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }
        let firstID = UUID()
        let secondID = UUID()
        let repository = FileMemoryRepository(fileURL: storeFileURL)
        let legacy = makeItem(kind: .sessionSummary, text: "unassigned history", minutesAfterEpochBase: 1)
        let shared = makeItem(kind: .preference, text: "shared preference", minutesAfterEpochBase: 2)
        repository.append(legacy)
        repository.append(shared)
        repository.updateSessionSummary(mateID: firstID, text: "first old", now: Date(timeIntervalSinceReferenceDate: 200))
        repository.updateSessionSummary(mateID: secondID, text: "second unchanged", now: Date(timeIntervalSinceReferenceDate: 300))
        repository.updateSessionSummary(mateID: firstID, text: " first new ", now: Date(timeIntervalSinceReferenceDate: 400))

        let restored = FileMemoryRepository(fileURL: storeFileURL).loadAll()
        #expect(restored.count == 4)
        #expect(restored.contains(legacy))
        #expect(restored.contains(shared))
        #expect(restored.filter { $0.mateID == firstID }.map(\.text) == ["first new"])
        #expect(restored.filter { $0.mateID == secondID }.map(\.text) == ["second unchanged"])
        repository.updateSessionSummary(mateID: firstID, text: " \n ")
        #expect(repository.loadAll() == restored)
    }

    @Test func talkMemoryMergesIntoHeyMateKeepingTheNewerSummary() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }
        let talk = MemoryContext.heyMateTalkOwnerID
        let heyMate = UUID()
        let other = UUID()
        let repository = FileMemoryRepository(fileURL: storeFileURL)
        var fact = makeItem(kind: .preference, text: "likes short answers", minutesAfterEpochBase: 1)
        fact.mateID = talk
        repository.append(fact)
        repository.updateSessionSummary(mateID: heyMate, text: "typed older", now: Date(timeIntervalSinceReferenceDate: 100))
        repository.updateSessionSummary(mateID: talk, text: "talk newer", now: Date(timeIntervalSinceReferenceDate: 200))
        repository.updateSessionSummary(mateID: other, text: "other mate", now: Date(timeIntervalSinceReferenceDate: 300))

        #expect(repository.reassignOwner(from: talk, to: heyMate))
        let restored = FileMemoryRepository(fileURL: storeFileURL).loadAll()
        #expect(!restored.contains { $0.mateID == talk })
        #expect(restored.filter { $0.mateID == heyMate }.map(\.text).sorted() == ["likes short answers", "talk newer"])
        #expect(restored.filter { $0.mateID == other }.map(\.text) == ["other mate"])
        #expect(!repository.reassignOwner(from: talk, to: heyMate))
    }

    @Test func scopedMemoryAddsOnlyATextIdentifierToItsPayload() throws {
        var item = makeItem(kind: .sessionSummary, text: "text only", minutesAfterEpochBase: 1)
        item.mateID = UUID()
        let data = try JSONEncoder().encode(item)
        let encoded = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(encoded.keys) == Set(["id", "kind", "text", "createdAt", "mateID"]))
        #expect(encoded["mateID"] as? String == item.mateID?.uuidString)
        #expect(try JSONDecoder().decode(MemoryItem.self, from: data) == item)
    }

    /// Unique subdirectory per suite instance: parallel test runs each get a
    /// private file, and the defer removes everything even when tests fail.
    private func makeTemporaryStoreFileURL() -> URL {
        let uniqueSubdirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoryRepositoryTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: uniqueSubdirectory, withIntermediateDirectories: true)
        return uniqueSubdirectory.appendingPathComponent("memory.json")
    }

    private func removeTemporaryFile(at fileURL: URL) {
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
    }

    private func makeItem(
        kind: MemoryKind,
        text: String,
        minutesAfterEpochBase: Int,
        id: UUID = UUID()
    ) -> MemoryItem {
        MemoryItem(
            id: id,
            kind: kind,
            text: text,
            createdAt: Date(timeIntervalSinceReferenceDate: TimeInterval(minutesAfterEpochBase * 60))
        )
    }

    // MARK: - Append + loadAll ordering

    @Test func loadAllReturnsAppendedItemsOldestFirstRegardlessOfAppendOrder() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }

        let repository = FileMemoryRepository(fileURL: storeFileURL)

        // Appended newest-first on purpose to prove loadAll sorts by date.
        let newestSummary = makeItem(kind: .sessionSummary, text: "newest summary", minutesAfterEpochBase: 3)
        let middleSummary = makeItem(kind: .sessionSummary, text: "middle summary", minutesAfterEpochBase: 2)
        let oldestSummary = makeItem(kind: .sessionSummary, text: "oldest summary", minutesAfterEpochBase: 1)

        repository.append(newestSummary)
        repository.append(middleSummary)
        repository.append(oldestSummary)

        #expect(repository.loadAll().map(\.text) == ["oldest summary", "middle summary", "newest summary"])
    }

    @Test func emptyFreshStoreLoadsAsEmpty() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }

        let repository = FileMemoryRepository(fileURL: storeFileURL)

        #expect(repository.loadAll().isEmpty)
    }

    // MARK: - Persistence across instances

    @Test func newInstanceReadingSameFileSeesPriorAppends() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }

        let firstInstance = FileMemoryRepository(fileURL: storeFileURL)
        let preference = makeItem(kind: .preference, text: "prefers concise answers", minutesAfterEpochBase: 1)
        firstInstance.append(preference)

        let secondInstance = FileMemoryRepository(fileURL: storeFileURL)
        #expect(secondInstance.loadAll() == [preference])
    }

    @Test func deletePersistsAcrossInstancesAndDeleteAllEmptiesTheFile() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }

        let writerInstance = FileMemoryRepository(fileURL: storeFileURL)
        let keepMe = makeItem(kind: .projectFact, text: "uses Swift Testing", minutesAfterEpochBase: 1)
        let deleteMe = makeItem(kind: .projectFact, text: "legacy note", minutesAfterEpochBase: 2)
        writerInstance.append(keepMe)
        writerInstance.append(deleteMe)

        // Delete exactly one record via a fresh reader to prove persistence.
        FileMemoryRepository(fileURL: storeFileURL).delete(id: deleteMe.id)

        let afterDelete = FileMemoryRepository(fileURL: storeFileURL).loadAll()
        #expect(afterDelete == [keepMe])

        FileMemoryRepository(fileURL: storeFileURL).deleteAll()

        // Emptiness must itself be persisted: a brand-new instance must see
        // an empty store, not resurrect the pre-deleteAll contents.
        let afterDeleteAll = FileMemoryRepository(fileURL: storeFileURL).loadAll()
        #expect(afterDeleteAll.isEmpty)
    }

    // MARK: - Delete

    @Test func deleteRemovesExactlyOneRecordById() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }

        let repository = FileMemoryRepository(fileURL: storeFileURL)
        let firstItem = makeItem(kind: .preference, text: "first", minutesAfterEpochBase: 1)
        let secondItem = makeItem(kind: .preference, text: "second", minutesAfterEpochBase: 2)
        let thirdItem = makeItem(kind: .projectFact, text: "third", minutesAfterEpochBase: 3)
        repository.append(firstItem)
        repository.append(secondItem)
        repository.append(thirdItem)

        repository.delete(id: secondItem.id)

        let remainingItems = repository.loadAll()
        #expect(remainingItems.count == 2)
        #expect(remainingItems.map(\.text) == ["first", "third"])
        #expect(!remainingItems.contains(where: { $0.id == secondItem.id }))
    }

    @Test func deleteWithUnknownIdLeavesStoreUnchanged() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }

        let repository = FileMemoryRepository(fileURL: storeFileURL)
        let onlyItem = makeItem(kind: .preference, text: "only", minutesAfterEpochBase: 1)
        repository.append(onlyItem)

        repository.delete(id: UUID())

        #expect(repository.loadAll() == [onlyItem])
    }

    // MARK: - Session summary trimming

    @Test func trimmingKeepsNewestSessionSummariesUpToCap() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }

        let maximumSummaries = 3
        let repository = FileMemoryRepository(fileURL: storeFileURL, maxSessionSummaries: maximumSummaries)

        for minuteOffset in 1...5 {
            let summary = makeItem(
                kind: .sessionSummary,
                text: "summary \(minuteOffset)",
                minutesAfterEpochBase: minuteOffset
            )
            repository.append(summary)
        }

        let survivingSummaries = repository.loadAll()
        #expect(survivingSummaries.count == maximumSummaries)
        // Oldest three must be gone; newest three must survive in order.
        #expect(survivingSummaries.map(\.text) == ["summary 3", "summary 4", "summary 5"])
    }

    @Test func trimmingNeverTouchesPreferencesOrProjectFacts() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }

        // Cap of 1 while appending many durable records proves trimming is
        // scoped strictly to session summaries.
        let repository = FileMemoryRepository(fileURL: storeFileURL, maxSessionSummaries: 1)

        for minuteOffset in 1...4 {
            repository.append(makeItem(kind: .preference, text: "preference \(minuteOffset)", minutesAfterEpochBase: minuteOffset))
            repository.append(makeItem(kind: .projectFact, text: "fact \(minuteOffset)", minutesAfterEpochBase: minuteOffset))
            repository.append(makeItem(kind: .sessionSummary, text: "summary \(minuteOffset)", minutesAfterEpochBase: minuteOffset))
        }

        let allMemories = repository.loadAll()
        #expect(allMemories.filter { $0.kind == .preference }.count == 4)
        #expect(allMemories.filter { $0.kind == .projectFact }.count == 4)
        // Compare by text: MemoryItem equality includes the UUID, and a
        // rebuilt fixture would carry a different id than the survivor.
        #expect(allMemories.filter { $0.kind == .sessionSummary }.map(\.text) == ["summary 4"])
        #expect(allMemories.count == 9)
    }

    @Test func trimmingResultSurvivesIntoANewInstance() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }

        let writerInstance = FileMemoryRepository(fileURL: storeFileURL, maxSessionSummaries: 2)
        for minuteOffset in 1...4 {
            writerInstance.append(makeItem(kind: .sessionSummary, text: "summary \(minuteOffset)", minutesAfterEpochBase: minuteOffset))
        }
        writerInstance.append(makeItem(kind: .preference, text: "durable", minutesAfterEpochBase: 10))

        let freshReader = FileMemoryRepository(fileURL: storeFileURL)
        let reloadedMemories = freshReader.loadAll()
        #expect(reloadedMemories.count == 3)
        #expect(reloadedMemories.filter { $0.kind == .sessionSummary }.map(\.text) == ["summary 3", "summary 4"])
    }

    // MARK: - Corrupt-file resilience

    @Test func corruptFileLoadsAsEmptyInsteadOfCrashing() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }

        // Garbage bytes simulate any unreadable/damaged file on disk.
        try? Data("not json at all {{{".utf8).write(to: storeFileURL)

        let repository = FileMemoryRepository(fileURL: storeFileURL)

        #expect(repository.loadAll().isEmpty)
    }

    @Test func storeHealsCorruptFileOnNextAppend() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }

        try? Data("\u{0}\u{1}\u{2} garbage".utf8).write(to: storeFileURL)
        let repository = FileMemoryRepository(fileURL: storeFileURL)

        let recoveredItem = makeItem(kind: .preference, text: "written over corruption", minutesAfterEpochBase: 1)
        repository.append(recoveredItem)

        let freshReader = FileMemoryRepository(fileURL: storeFileURL)
        #expect(freshReader.loadAll() == [recoveredItem])
    }

    // MARK: - Privacy invariant (structural)

    @Test func memoryItemCarriesNoBinaryPayloadFields() {
        // Guards the invariant by construction: if someone adds an image or
        // audio field to MemoryItem, this round-trip through Codable still
        // compiles — but the encoded payload of a text-only item can no
        // longer grow keys beyond these four without failing this check.
        let item = makeItem(kind: .sessionSummary, text: "text only", minutesAfterEpochBase: 1)
        let encodedData = try? JSONEncoder().encode(item)
        let decodedKeys = (try? JSONSerialization.jsonObject(with: encodedData ?? Data())) as? [String: Any]

        let encodedKeys = decodedKeys.map { Set($0.keys) } ?? []
        #expect(encodedKeys == Set(["id", "kind", "text", "createdAt"]))
    }

    // MARK: - Update

    @Test func updateReplacesTextPersistsAndKeepsIdentity() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }

        let repository = FileMemoryRepository(fileURL: storeFileURL)
        let original = makeItem(kind: .preference, text: "original", minutesAfterEpochBase: 4)
        repository.append(original)

        repository.update(id: original.id, text: "  revised note  ")

        let updated = repository.loadAll()
        #expect(updated.count == 1)
        #expect(updated[0].id == original.id)
        #expect(updated[0].kind == original.kind)
        #expect(updated[0].createdAt == original.createdAt)
        #expect(updated[0].text == "revised note")

        let reloaded = FileMemoryRepository(fileURL: storeFileURL).loadAll()
        #expect(reloaded == updated)
    }

    @Test func updateRejectsEmptyText() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }

        let repository = FileMemoryRepository(fileURL: storeFileURL)
        let original = makeItem(kind: .projectFact, text: "keep me", minutesAfterEpochBase: 2)
        repository.append(original)

        repository.update(id: original.id, text: "")
        repository.update(id: original.id, text: " \n\t ")

        #expect(repository.loadAll() == [original])
        let reloaded = FileMemoryRepository(fileURL: storeFileURL).loadAll()
        #expect(reloaded == [original])
    }

    @Test func updateWithUnknownIdLeavesStoreUnchanged() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }

        let repository = FileMemoryRepository(fileURL: storeFileURL)
        let original = makeItem(kind: .preference, text: "only", minutesAfterEpochBase: 1)
        repository.append(original)

        repository.update(id: UUID(), text: "nope")

        #expect(repository.loadAll() == [original])
        let reloaded = FileMemoryRepository(fileURL: storeFileURL).loadAll()
        #expect(reloaded == [original])
    }

    @Test func persistFailureRecordsUserDefaultsAndPostsNotification() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MemoryRepositoryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let blocker = directory.appendingPathComponent("blocker")
        try Data("not a directory".utf8).write(to: blocker)
        let storeFileURL = blocker.appendingPathComponent("memory.json")

        let defaultsKey = "heymate.lastPersistError"
        let previousError = UserDefaults.standard.string(forKey: defaultsKey)
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        defer {
            if let previousError {
                UserDefaults.standard.set(previousError, forKey: defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: defaultsKey)
            }
        }

        let box = MemoryPersistNotificationBox()
        let observer = NotificationCenter.default.addObserver(
            forName: Notification.Name("heymate.persistFailed"),
            object: nil,
            queue: nil
        ) { _ in
            box.didPost = true
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let repository = FileMemoryRepository(fileURL: storeFileURL)
        let item = makeItem(kind: .preference, text: "kept in memory only", minutesAfterEpochBase: 1)
        repository.append(item)

        #expect(repository.loadAll() == [item])
        #expect(FileMemoryRepository(fileURL: storeFileURL).loadAll().isEmpty)
        let recorded = UserDefaults.standard.string(forKey: defaultsKey)
        #expect(recorded?.isEmpty == false)
        #expect(box.didPost)
    }

    // MARK: - Proposed appends

    @Test func proposedAppendsSkipsSameKindNearDuplicatesAndKeepsTheStore() {
        let storeFileURL = makeTemporaryStoreFileURL()
        defer { removeTemporaryFile(at: storeFileURL) }
        let repository = FileMemoryRepository(fileURL: storeFileURL)

        let existingPreference = makeItem(kind: .preference, text: "Prefers dark mode", minutesAfterEpochBase: 1)
        let existingFact = makeItem(kind: .projectFact, text: "Northwind is the billing rewrite", minutesAfterEpochBase: 2)
        repository.append(existingPreference)
        repository.append(existingFact)
        let before = repository.loadAll()

        let sameWords = makeItem(kind: .preference, text: "prefers   dark mode", minutesAfterEpochBase: 3)
        let nearDuplicate = makeItem(kind: .preference, text: "Prefers dark modes", minutesAfterEpochBase: 4)
        let shortFragment = makeItem(kind: .projectFact, text: "Northwind", minutesAfterEpochBase: 5)
        let fresh = makeItem(kind: .preference, text: "Wants replies in one sentence", minutesAfterEpochBase: 6)
        let sameTextOtherKind = makeItem(kind: .projectFact, text: "Prefers dark mode", minutesAfterEpochBase: 7)
        let repeatedFresh = makeItem(kind: .preference, text: "wants replies in one sentence", minutesAfterEpochBase: 8)

        let proposed = repository.proposedAppends(
            [sameWords, nearDuplicate, shortFragment, fresh, sameTextOtherKind, repeatedFresh],
            existing: before
        )

        #expect(proposed.map(\.id) == [shortFragment.id, fresh.id, sameTextOtherKind.id])
        #expect(repository.loadAll() == before)
        #expect(before.filter { $0.kind == .preference }.count == 1)
        #expect(FileMemoryRepository.textsAreSameMemory("use vim", "use vim now") == false)
        #expect(FileMemoryRepository.textsAreSameMemory("Prefers dark mode", "Prefers dark modes"))
    }
}

private nonisolated final class MemoryPersistNotificationBox: @unchecked Sendable {
    var didPost = false
}

//
//  AnalyticsConsentNudgeTests.swift
//  HeyMateTests
//
//  The second analytics ask appears after the first answered question,
//  only on builds that can send analytics, only to people not yet opted in,
//  and never again once answered either way.
//

import Testing
@testable import HeyMate

struct AnalyticsConsentNudgeTests {

    private func offer(count: Int, resolved: Bool = false,
                       available: Bool = true, optedIn: Bool = false) -> Bool {
        AnalyticsConsentNudgePreferences.shouldOffer(
            answeredQuestionCount: count, isResolved: resolved,
            isAnalyticsAvailable: available, isOptedIn: optedIn)
    }

    @Test func waitsForTheFirstAnsweredQuestion() {
        #expect(!offer(count: 0))
        #expect(offer(count: AnalyticsConsentNudgePreferences.answersBeforeOffering))
        #expect(AnalyticsConsentNudgePreferences.answersBeforeOffering
                < StarNudgePreferences.answersBeforeOffering)
    }

    @Test func neverReturnsOnceAnswered() {
        #expect(!offer(count: 1, resolved: true))
        #expect(!offer(count: 50, resolved: true))
    }

    @Test func skipsBuildsWithoutAnalyticsAndPeopleAlreadyOptedIn() {
        #expect(!offer(count: 3, available: false))
        #expect(!offer(count: 3, optedIn: true))
    }
}

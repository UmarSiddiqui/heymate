//
//  AnalyticsConsentNudge.swift
//  HeyMate
//
//  A second, one-time ask to share usage analytics, for people who never
//  gave an answer: those who passed by the question on the tour's first
//  screen (Europe) and installs from before analytics was on by default.
//  It comes right after HeyMate answers the user's first own question.
//  Analytics stays off unless the user taps Share, either button retires the
//  ask for good, and anyone who has already chosen is never asked.
//

import Foundation

nonisolated enum AnalyticsConsentNudgePreferences {

    static let isResolvedKey = "isAnalyticsConsentNudgeResolved"

    /// Answers to the user's own questions before the ask appears.
    static let answersBeforeOffering = 1

    /// Set by either button, so the ask is shown at most once per Mac.
    static var isResolved: Bool {
        get { UserDefaults.standard.bool(forKey: isResolvedKey) }
        set { UserDefaults.standard.set(newValue, forKey: isResolvedKey) }
    }

    /// Only builds that can send analytics ask, and only people who have
    /// not already said yes or no.
    static func shouldOffer(answeredQuestionCount: Int, isResolved: Bool,
                            isAnalyticsAvailable: Bool, hasMadeChoice: Bool) -> Bool {
        isAnalyticsAvailable && !hasMadeChoice && !isResolved
            && answeredQuestionCount >= answersBeforeOffering
    }
}

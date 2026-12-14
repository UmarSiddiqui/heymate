//
//  AnalyticsConsentNudge.swift
//  HeyMate
//
//  A second, one-time ask to share usage analytics. Onboarding offers the
//  same toggle on its first screen, before the user has seen HeyMate do
//  anything, and most people pass it by. This asks once more right after
//  HeyMate answers the user's first own question. Analytics stays off unless
//  the user taps Share, and either button retires the ask for good.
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
    /// not already opted in.
    static func shouldOffer(answeredQuestionCount: Int, isResolved: Bool,
                            isAnalyticsAvailable: Bool, isOptedIn: Bool) -> Bool {
        isAnalyticsAvailable && !isOptedIn && !isResolved
            && answeredQuestionCount >= answersBeforeOffering
    }
}

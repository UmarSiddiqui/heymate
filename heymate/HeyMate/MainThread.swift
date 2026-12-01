//
//  MainThread.swift
//  HeyMate
//
//  AppKit, Carbon, CoreFoundation and GCD callbacks run on the main thread,
//  but they are not Swift main-actor jobs. `MainActor.assumeIsolated` asks the
//  Swift runtime which executor is current, and on macOS 27 that lookup can
//  trap inside the runtime (swift_task_isMainExecutorImpl -> swift_getObjectType
//  -> a pointer-authentication fault) instead of answering. Holding
//  Control+Option to talk, then clicking, crashed HeyMate that way.
//
//  `MainThread.run` keeps the synchronous, same-turn behaviour those callbacks
//  need (event taps return a value, Metal draws now) but checks the thread
//  with pthread instead of asking the Swift runtime.
//

import Foundation

nonisolated enum MainThread {
    /// Runs main-actor code from a callback that AppKit delivers on the main
    /// thread. Traps with a clear message if it is ever called off the main
    /// thread, the same contract `MainActor.assumeIsolated` has.
    @discardableResult
    static func run<T>(_ body: @MainActor () throws -> T) rethrows -> T {
        precondition(pthread_main_np() != 0, "MainThread.run called off the main thread")
        // A @MainActor synchronous function has the same calling convention
        // as a nonisolated one; isolation is only a compile-time promise,
        // which the thread check above keeps.
        return try withoutActuallyEscaping(body) { body in
            try unsafeBitCast(body, to: (() throws -> T).self)()
        }
    }
}

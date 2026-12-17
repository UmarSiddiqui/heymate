//
//  SynthesizedInput.swift
//  HeyMate
//
//  The tag stamped into the source user data of every event HeyMate posts,
//  so take-back watchers can tell them from the person's own input. Kept in
//  its own file so the standalone script builds can compile senders that
//  stamp it without pulling in the whole computer-use executor.
//

nonisolated enum SynthesizedInput {
    static let eventTag: Int64 = 0x4865_794D
}

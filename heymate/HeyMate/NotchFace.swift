//
//  NotchFace.swift
//  HeyMate
//
//  HeyMate's own face in the notch: the one the person picked, or the mint
//  Blobatar until they pick one.
//

import SwiftUI

struct NotchFace: View {
    let mate: Mate?
    let size: CGFloat
    var expression: MateFaceExpression = .idle

    static let defaultToken = "BlobatarMint"

    var body: some View {
        if let mate, MateFace.persistedName(mate.faceAssetName) != nil {
            MateFaceView(mate: mate, size: size, expression: expression)
        } else {
            BlobatarLiveView(mate: mate ?? Self.standIn, token: Self.defaultToken, size: size, expression: expression)
                .accessibilityHidden(true)
        }
    }

    /// Before the mate list loads there is still a face to show.
    private static let standIn = Mate(
        id: UUID(), name: "HeyMate", job: "", pinned: false, archived: false, unreadCount: 0,
        createdAt: .distantPast, updatedAt: .distantPast, memoryNote: "", soul: "")

    /// The job's state only shows on the face while nobody is talking.
    static func expression(state: CompanionState, streaming: Bool, isWorking: Bool, needsYou: Bool) -> MateFaceExpression {
        switch state {
        case .idle, .agentRunning: break
        default: return .live(state)
        }
        if streaming { return .speaking }
        if needsYou { return .attention }
        return isWorking ? .thinking : .idle
    }
}

import Foundation

/// Validates and accepts one Quick Actions to editor handoff.
///
/// This core state machine carries the immutable handoff payload. It does not
/// create windows, focus an editor, render annotations or deliver AppKit events.
public struct EditorHandoffCoordinator: Sendable {
    public enum Failure: Error, Equatable, Sendable {
        case transitionAlreadyFinished
        case duplicateSession
        case unsupportedSource
        case unsupportedDestination
        case sourceNotDismissed
        case destinationNotFocused
        case draftFocusMismatch
    }

    public enum Phase: Equatable, Sendable {
        case idle
        case ready(sessionID: UUID)
        case failed(Failure)
    }

    public enum Outcome: Equatable, Sendable {
        case ready(AnnotationHandoff)
        case failed(Failure)
    }

    public private(set) var phase: Phase = .idle
    private var acceptedSessionID: UUID?

    public init() {}

    /// Accept the first valid handoff and retain the payload for the editor.
    /// Every later transition is rejected so a late callback cannot replace it.
    public mutating func transition(_ handoff: AnnotationHandoff) -> Outcome {
        guard case .idle = phase else {
            if case let .ready(sessionID) = phase, sessionID == handoff.sessionID {
                return .failed(.duplicateSession)
            }
            return .failed(.transitionAlreadyFinished)
        }
        guard handoff.source == .quickActions else {
            return fail(.unsupportedSource)
        }
        guard handoff.destination == .editor else {
            return fail(.unsupportedDestination)
        }
        guard handoff.sourceDismissed else {
            return fail(.sourceNotDismissed)
        }
        guard handoff.destinationFocused else {
            return fail(.destinationNotFocused)
        }
        guard draftFocusMatches(handoff) else {
            return fail(.draftFocusMismatch)
        }
        guard acceptedSessionID != handoff.sessionID else {
            return fail(.duplicateSession)
        }

        acceptedSessionID = handoff.sessionID
        phase = .ready(sessionID: handoff.sessionID)
        return .ready(handoff)
    }

    private func draftFocusMatches(_ handoff: AnnotationHandoff) -> Bool {
        (handoff.draft == nil && handoff.focus == .canvas)
            || (handoff.draft != nil && handoff.focus == .annotationInput)
    }

    private mutating func fail(_ failure: Failure) -> Outcome {
        phase = .failed(failure)
        return .failed(failure)
    }
}

import Foundation

/// Arbitrates one segment's finalization when stream and file callbacks race.
/// The caller still validates SCStream/SCRecordingOutput identity and confirms
/// file completion; claiming finalization does not establish that a file is valid.
struct RecordingCompletion {
    enum Reason: Equatable { case pause, finish }
    enum Stage: Equatable { case receiving, stopping, settling, complete }

    let generation: UUID
    private(set) var stage: Stage = .receiving
    private(set) var reason: Reason?

    init(generation: UUID = UUID()) {
        self.generation = generation
    }

    /// A finish request can upgrade a pending pause, but a claimed outcome is fixed.
    @discardableResult
    mutating func requestStop(_ requested: Reason, generation: UUID? = nil) -> Bool {
        guard matches(generation), stage == .receiving || stage == .stopping else { return false }
        if reason == nil || requested == .finish { reason = requested }
        stage = .stopping
        return true
    }

    /// Successful output completion, failure, and timeout must all use this gate.
    /// Unsolicited completion ends the session rather than starting more capture.
    mutating func claimFinalization(generation: UUID? = nil) -> Reason? {
        guard matches(generation), stage == .receiving || stage == .stopping else { return nil }
        let result = reason ?? .finish
        reason = result
        stage = .settling
        return result
    }

    @discardableResult
    mutating func markComplete(generation: UUID? = nil) -> Bool {
        guard matches(generation), stage == .settling else { return false }
        stage = .complete
        return true
    }

    private func matches(_ callbackGeneration: UUID?) -> Bool {
        callbackGeneration == nil || callbackGeneration == generation
    }
}

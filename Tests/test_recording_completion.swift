import Foundation

@main struct RecordingCompletionTests {
    static func main() throws {
        var passed: [String] = []
        func check(_ condition: Bool, _ name: String) throws {
            guard condition else {
                throw NSError(domain: "RecordingCompletionTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: name])
            }
            passed.append(name)
        }

        var stoppedFirst = RecordingCompletion()
        stoppedFirst.requestStop(.finish)
        try check(stoppedFirst.claimFinalization() == .finish && stoppedFirst.stage == .settling,
                  "system_stop_then_file_finish_claims_once")
        try check(stoppedFirst.claimFinalization() == nil,
                  "repeated_file_finish_is_ignored")

        var fileFirst = RecordingCompletion()
        let firstResult = fileFirst.claimFinalization()
        let lateStopAccepted = fileFirst.requestStop(.finish)
        try check(firstResult == .finish && !lateStopAccepted && fileFirst.claimFinalization() == nil,
                  "file_finish_then_system_stop_does_not_finalize_twice")

        var beforeStart = RecordingCompletion()
        try check(beforeStart.claimFinalization() == .finish,
                  "immediate_stop_without_start_callback_can_settle")

        var paused = RecordingCompletion()
        paused.requestStop(.pause)
        try check(paused.claimFinalization() == .pause,
                  "manual_pause_remains_pause")

        var upgraded = RecordingCompletion()
        upgraded.requestStop(.pause)
        upgraded.requestStop(.finish)
        try check(upgraded.claimFinalization() == .finish,
                  "finish_upgrades_pending_pause")

        var neverDowngraded = RecordingCompletion()
        neverDowngraded.requestStop(.finish)
        neverDowngraded.requestStop(.pause)
        try check(neverDowngraded.claimFinalization() == .finish,
                  "pause_cannot_downgrade_pending_finish")

        // All terminal sources compete for the same gate. The caller decides
        // whether to validate/process a file or report a failure after winning it.
        let orders = [
            ["finish", "error", "timeout"], ["finish", "timeout", "error"],
            ["error", "finish", "timeout"], ["error", "timeout", "finish"],
            ["timeout", "finish", "error"], ["timeout", "error", "finish"]
        ]
        for order in orders {
            var completion = RecordingCompletion()
            completion.requestStop(.finish)
            let accepted = order.filter { _ in completion.claimFinalization() != nil }
            try check(accepted == [order[0]], "only_first_terminal_source_wins_" + order.joined(separator: "_"))
        }

        let oldGeneration = UUID(), newGeneration = UUID()
        var resumed = RecordingCompletion(generation: newGeneration)
        let staleStop = resumed.requestStop(.finish, generation: oldGeneration)
        let staleClaim = resumed.claimFinalization(generation: oldGeneration)
        let staleComplete = resumed.markComplete(generation: oldGeneration)
        try check(!staleStop && staleClaim == nil && !staleComplete && resumed.stage == .receiving && resumed.reason == nil,
                  "previous_segment_callbacks_cannot_change_new_generation")
        resumed.requestStop(.pause, generation: newGeneration)
        try check(resumed.claimFinalization(generation: newGeneration) == .pause,
                  "current_generation_still_settles_after_stale_callbacks")
        try check(!resumed.markComplete(generation: oldGeneration) && resumed.stage == .settling,
                  "stale_completion_cannot_finish_current_settlement")
        try check(resumed.markComplete(generation: newGeneration) && resumed.stage == .complete,
                  "current_settlement_can_complete")

        var premature = RecordingCompletion()
        try check(!premature.markComplete() && premature.stage == .receiving,
                  "completion_requires_a_claim")

        var lockedOutcome = RecordingCompletion()
        lockedOutcome.requestStop(.pause)
        _ = lockedOutcome.claimFinalization()
        try check(!lockedOutcome.requestStop(.finish) && lockedOutcome.reason == .pause,
                  "settling_cannot_change_already_claimed_outcome")
        lockedOutcome.markComplete()
        try check(!lockedOutcome.requestStop(.finish) && lockedOutcome.claimFinalization() == nil
                  && !lockedOutcome.markComplete() && lockedOutcome.stage == .complete,
                  "complete_is_terminal_and_cannot_reopen_capture")

        print(String(data: try JSONSerialization.data(withJSONObject: [
            "ok": true, "count": passed.count, "cases": passed,
            "scope": "Production completion arbitration only; native system-stop and media finalization need integration testing."
        ], options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
    }
}

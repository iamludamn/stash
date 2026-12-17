import Foundation

/// A tap is measured from the first key down to the last key up.
/// A hold requires continuous overlap. Anything in between is a cancellation.
struct ShiftChord {
    static let tapLimit: TimeInterval = 0.30
    static let holdDuration: TimeInterval = 0.80

    private enum Phase {
        case idle
        case single(TimeInterval)
        case holding(first: TimeInterval, both: TimeInterval, recording: Bool)
        case releasing(first: TimeInterval)
        case consumed
    }
    private var phase: Phase = .idle

    enum Effect: Equatable {
        case beginHold
        case capture
        case toggleRecording
        case consume
        case passThrough
    }

    mutating func interrupt() {
        if case .idle = phase { return }
        phase = .consumed
    }

    mutating func update(left: Bool, right: Bool, at time: TimeInterval, recording: Bool) -> Effect {
        let released = !left && !right
        defer { if released { phase = .idle } }
        switch phase {
        case .idle, .single:
            if released { return .passThrough }
            let first: TimeInterval
            if case .single(let start) = phase { first = start } else { first = time }
            guard left && right else {
                phase = .single(first)
                return .passThrough
            }
            phase = .holding(first: first, both: time, recording: recording)
            return .beginHold

        case .holding(let first, let both, let wasRecording):
            if left && right { return .consume }
            phase = .consumed
            guard wasRecording == recording else { return .consume }
            // A delayed main queue may deliver the release before the timer.
            if time - both >= Self.holdDuration { return .toggleRecording }
            guard !recording, time - first <= Self.tapLimit else { return .consume }
            phase = .releasing(first: first)
            return released ? .capture : .consume

        case .releasing(let first):
            if left && right { phase = .consumed }
            return released && !recording && time - first <= Self.tapLimit ? .capture : .consume

        case .consumed:
            return .consume
        }
    }

    mutating func completeHold(recording: Bool) -> Bool {
        guard case .holding(_, _, let wasRecording) = phase else { return false }
        phase = .consumed
        return wasRecording == recording
    }
}

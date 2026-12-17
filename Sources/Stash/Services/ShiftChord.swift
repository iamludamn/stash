import Foundation

/// Both gestures measure only the time the two Shifts overlap.
/// Once the recording hint appears, releasing early cancels instead of capturing.
struct ShiftChord {
    static let tapLimit: TimeInterval = 0.45
    static let holdDuration: TimeInterval = 0.80

    private enum Phase {
        case idle
        case single
        case holding(both: TimeInterval, recording: Bool)
        case releasing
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
            guard left && right else {
                phase = .single
                return .passThrough
            }
            phase = .holding(both: time, recording: recording)
            return .beginHold

        case .holding(let both, let wasRecording):
            if left && right { return .consume }
            phase = .consumed
            guard wasRecording == recording else { return .consume }
            // A delayed main queue may deliver the release before the timer.
            if time - both >= Self.holdDuration { return .toggleRecording }
            guard !recording, time - both < Self.tapLimit else { return .consume }
            // Wait for clean modifiers before reading the selection or sending Cmd+C.
            phase = .releasing
            return released ? .capture : .consume

        case .releasing:
            if left && right { phase = .consumed }
            return released && !recording ? .capture : .consume

        case .consumed:
            return .consume
        }
    }

    mutating func completeHold(recording: Bool) -> Bool {
        guard case .holding(_, let wasRecording) = phase else { return false }
        phase = .consumed
        return wasRecording == recording
    }
}

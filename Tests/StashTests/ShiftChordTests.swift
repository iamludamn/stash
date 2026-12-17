import Testing
@testable import Stash

struct ShiftChordTests {
    @Test(arguments: [0.301, 0.45, 0.64, 0.799])
    func releasingAnIncompleteHoldDoesNothing(seconds: Double) {
        var chord = ShiftChord()
        #expect(chord.update(left: true, right: true, at: 0, recording: false) == .beginHold)
        #expect(chord.update(left: true, right: false, at: seconds, recording: false) == .consume)
        #expect(chord.update(left: false, right: false, at: seconds + 0.1, recording: false) == .consume)
        #expect(chord.completeHold(recording: false) == false)
    }

    @Test func tapRequiresBothKeysToBeReleasedQuickly() {
        var chord = ShiftChord()
        #expect(chord.update(left: true, right: false, at: 0, recording: false) == .passThrough)
        #expect(chord.update(left: true, right: true, at: 0.05, recording: false) == .beginHold)
        #expect(chord.update(left: false, right: true, at: 0.12, recording: false) == .consume)
        #expect(chord.update(left: false, right: false, at: 0.30, recording: false) == .capture)
        #expect(chord.update(left: true, right: true, at: 1, recording: false) == .beginHold)
        #expect(chord.update(left: false, right: true, at: 1.1, recording: false) == .consume)
        #expect(chord.update(left: false, right: false, at: 1.5, recording: false) == .consume)
    }

    @Test func lateSecondKeyDoesNotTurnAHoldIntoATap() {
        var chord = ShiftChord()
        #expect(chord.update(left: false, right: true, at: 0, recording: false) == .passThrough)
        #expect(chord.update(left: true, right: true, at: 0.75, recording: false) == .beginHold)
        #expect(chord.update(left: false, right: false, at: 0.90, recording: false) == .consume)
    }

    @Test(arguments: [true, false])
    func releaseAtDeadlineTogglesOnceEvenWhenTimerIsLate(recording: Bool) {
        var chord = ShiftChord()
        #expect(chord.update(left: true, right: true, at: 0, recording: recording) == .beginHold)
        #expect(chord.update(left: true, right: false, at: 0.8, recording: recording) == .toggleRecording)
        #expect(chord.completeHold(recording: recording) == false)
        #expect(chord.update(left: true, right: true, at: 0.9, recording: !recording) == .consume)
        #expect(chord.update(left: false, right: false, at: 1, recording: !recording) == .consume)
    }

    @Test func cannotRestartIfMovieFinishesWhileStopping() {
        var chord = ShiftChord()
        #expect(chord.update(left: true, right: true, at: 0, recording: true) == .beginHold)
        #expect(chord.completeHold(recording: false) == false)
        #expect(chord.update(left: false, right: false, at: 1, recording: false) == .consume)
    }
}

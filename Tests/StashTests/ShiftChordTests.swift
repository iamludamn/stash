import Testing
@testable import Stash

struct ShiftChordTests {
    @Test(arguments: [0.45, 0.5, 0.64, 0.799])
    func releasingAnIncompleteHoldDoesNothing(seconds: Double) {
        var chord = ShiftChord()
        #expect(chord.update(left: true, right: true, at: 0, recording: false) == .beginHold)
        #expect(chord.update(left: true, right: false, at: seconds, recording: false) == .consume)
        #expect(chord.update(left: false, right: false, at: seconds + 0.1, recording: false) == .consume)
        #expect(chord.completeHold(recording: false) == false)
    }

    @Test(arguments: [true, false])
    func tapMeasuresOverlapAndWaitsForTheLastRelease(leftFirst: Bool) {
        var chord = ShiftChord()
        #expect(chord.update(left: leftFirst, right: !leftFirst, at: 0, recording: false) == .passThrough)
        #expect(chord.update(left: true, right: true, at: 0.135, recording: false) == .beginHold)
        #expect(chord.update(left: leftFirst, right: !leftFirst, at: 0.340, recording: false) == .consume)
        #expect(chord.update(left: false, right: false, at: 0.450, recording: false) == .capture)
        #expect(chord.completeHold(recording: false) == false)
        #expect(chord.update(left: false, right: false, at: 0.460, recording: false) == .passThrough)
    }

    @Test func tapBeforeHintCapturesButRepressingDuringReleaseCancels() {
        var chord = ShiftChord()
        #expect(chord.update(left: true, right: true, at: 0, recording: false) == .beginHold)
        #expect(chord.update(left: false, right: false, at: 0.449, recording: false) == .capture)
        #expect(chord.update(left: true, right: true, at: 1, recording: false) == .beginHold)
        #expect(chord.update(left: false, right: true, at: 1.2, recording: false) == .consume)
        #expect(chord.update(left: true, right: true, at: 1.3, recording: false) == .consume)
        #expect(chord.update(left: false, right: false, at: 1.4, recording: false) == .consume)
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

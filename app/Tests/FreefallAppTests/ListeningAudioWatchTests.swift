import Foundation
@testable import FreefallClient
import FreefallCore
import Testing
@testable import FreefallApp

private struct MicFailure: Error {}

private final class FakeMic: MicrophoneStreaming {
    var onChunk: ((Data) -> Void)?
    var onLevel: ((Double) -> Void)?
    var deviceID: UInt32?
    var startError: Error?
    private(set) var starts = 0
    private(set) var stops = 0

    func start() throws {
        starts += 1
        if let startError { throw startError }
    }

    func stop() { stops += 1 }

    func emit(_ data: Data = Data([0, 0])) { onChunk?(data) }
}

@MainActor
private func watchState(_ mic: FakeMic) -> AppState {
    KeychainStore.service = "ai.freefall.listening-watch-tests"
    let suite = "ai.freefall.app.listening-watch-tests"
    let store = UserDefaults(suiteName: suite)!
    store.removePersistentDomain(forName: suite)
    let s = AppState(store: store, mic: mic)
    s.keyIsSaved = { _ in false }
    s.chatgptSignIn = .chatgpt
    s.agentAccounts = [.codex: .signedIn, .claude: .missing, .antigravity: .missing]
    s.speechModel = ""
    s.provider = "OpenAI"
    s.model = "gpt-6-luna"
    s.captureMode = .screen
    s.voiceOn = true
    s.consent = Disclosure.Consent(accepted: Set(s.recipients(includeLive: true)))
    s.startAudioWatch = { _ in { } }  // no timer in tests: tests call the check directly
    s.readPermissions = { .init(screenRecording: true, accessibility: true, microphone: .allowed) }
    s.recordReadiness = { _ in }
    s.session = ClientSession(config: SessionConfig())
    s.status = .connected
    return s
}

// MARK: - Pure watchdog

@Test func watchWarnsOnceAfterNoAudioAndRecoversWhenAudioReturns() {
    var watch = MicrophoneAudioWatch(timeout: 2)
    watch.start(now: 10)
    let beforeTimeout = watch.check(now: 11.9)
    #expect(!beforeTimeout)
    let first = watch.check(now: 12)
    #expect(first)
    let repeatTick = watch.check(now: 15)
    #expect(!repeatTick, "one warning per stall, not one per tick")
    let recovered = watch.pcm(now: 16)
    #expect(recovered, "audio ends the warned stall")
    let again = watch.pcm(now: 16.1)
    #expect(!again, "normal audio after recovery is not another recovery")
    let early = watch.check(now: 17.9)
    #expect(!early)
    let nextStall = watch.check(now: 18.1)
    #expect(nextStall, "a new stall warns again once")
}

@Test func watchIgnoresAudioAfterStopAndTracksQuietPCMAsAudio() {
    var watch = MicrophoneAudioWatch(timeout: 2)
    watch.start(now: 0)
    let quiet = watch.pcm(now: 1)
    #expect(!quiet, "silent PCM still counts: it is a callback")
    let quietTick = watch.check(now: 2.9)
    #expect(!quietTick)
    let stalled = watch.check(now: 3.0)
    #expect(stalled)
    watch.stop()
    let stopped = watch.check(now: 10)
    #expect(!stopped)
    let late = watch.pcm(now: 10.1)
    #expect(!late, "late PCM after stop is ignored")
    watch.start(now: 20)
    let freshTick = watch.check(now: 21.9)
    #expect(!freshTick)
    let stalledAgain = watch.check(now: 22)
    #expect(stalledAgain)
}

// MARK: - Push to talk

@MainActor @Test func pushToTalkWarnsWhenNoPCMArrivesAndClearsOnRecovery() {
    let mic = FakeMic()
    let state = watchState(mic)
    var now: TimeInterval = 100
    state.audioClock = { now }

    state.startListening()
    #expect(state.listening && mic.starts == 1)
    #expect(state.overlay.model.state == .listening)

    now += 2.1
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.state == .error)
    #expect(state.overlay.model.labelText == AppState.noAudioWarning)

    // Still stalled: no repeated warning.
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.labelText == AppState.noAudioWarning)

    // Silent PCM still counts and clears the warning back to Listening.
    mic.emit(Data(repeating: 0, count: 1920))
    #expect(state.overlay.model.state == .listening)
    now += 1
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.state == .listening)

    state.stopListening()
    #expect(!state.listening && mic.stops == 1)
    #expect(state.overlay.model.state == .thinking)
}

@MainActor @Test func shortPressStopsWithoutWarningAndLateCallbackIsIgnored() {
    let mic = FakeMic()
    let state = watchState(mic)
    var now: TimeInterval = 10
    state.audioClock = { now }

    state.startListening()
    let oldChunk = mic.onChunk
    now += 1
    state.stopListening()
    #expect(state.overlay.model.state == .thinking)

    now += 5
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.state == .thinking, "a stopped short press never warns")

    state.startListening()
    now += 0.5
    oldChunk?(Data([0, 0]))  // late callback from the earlier capture run
    now += 1.6  // 2.1 s since the new run started, with no new-run PCM
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.state == .error)
    #expect(state.overlay.model.labelText == AppState.noAudioWarning)
    state.stopListening()
}

@MainActor @Test func failedMicStartDoesNotLeaveTheWatchRunning() {
    let mic = FakeMic()
    mic.startError = MicFailure()
    let state = watchState(mic)
    var now: TimeInterval = 0
    state.audioClock = { now }

    state.startListening()
    #expect(!state.listening)
    #expect(state.overlay.model.state == .error)
    #expect(state.overlay.model.labelText == "Microphone unavailable")

    now += 5
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.labelText == "Microphone unavailable")
}

// MARK: - Live

@MainActor @Test func liveWarnsRecoversAndWarnsAgainOnANewStall() {
    let mic = FakeMic()
    let state = watchState(mic)
    var now: TimeInterval = 50
    state.audioClock = { now }

    state.setLive(true)
    #expect(state.live && mic.starts == 1)

    now += 2.1
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.state == .error)
    #expect(state.overlay.model.labelText == AppState.noAudioWarning)

    mic.emit(Data(repeating: 0, count: 1920))
    #expect(state.overlay.model.state == .listening)

    // The stream stalls again after recovering: warn once more.
    now += 2.1
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.state == .error)
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.state == .error)

    state.endLive(notify: false)
    #expect(!state.live && mic.stops == 1)
    #expect(state.overlay.model.state == .idle)
    now += 5
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.state == .idle, "ended Live never warns")
}

@MainActor @Test func modeChangeThatEndsLiveStopsTheWatch() {
    let mic = FakeMic()
    let state = watchState(mic)
    var now: TimeInterval = 100
    state.audioClock = { now }
    state.autoStartBrain = true
    state.brainURL = "ws://127.0.0.1:8765/v1/session"
    state.ensureBrain = { _, done in done(.failed("The brain could not start.")) }

    state.setLive(true)
    #expect(state.live && mic.starts == 1)

    state.mode = .guide  // closes the session and reconnects; the brain fails
    #expect(!state.live && mic.stops == 1)

    now += 5
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.labelText != AppState.noAudioWarning)
}

// MARK: - A stall that goes on (review round 2)

/// The overlay's own 4 s error reset, run through its real code path.
@MainActor
private func runOverlayErrorReset(_ state: AppState) {
    state.overlay.model.advance(pointer: .zero, now: BuddyModel.now + 5)
}

@MainActor @Test func liveStaysWarnedThroughTheOverlayResetAndThenStops() {
    let mic = FakeMic()
    let state = watchState(mic)
    var now: TimeInterval = 100
    state.audioClock = { now }
    state.setLive(true)

    now += 2.1
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.labelText == AppState.noAudioWarning)

    runOverlayErrorReset(state)
    #expect(state.overlay.model.state == .idle)  // the reset ran
    now += 0.25
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.state == .error, "the warning stays while the stall goes on")
    #expect(state.overlay.model.labelText == AppState.noAudioWarning)
    #expect(state.live && mic.stops == 0)

    now = 100 + AppState.micStopAfter - 0.1
    state.checkMicrophoneAudio()
    #expect(state.live, "not stopped before micStopAfter")

    now = 100 + AppState.micStopAfter
    state.checkMicrophoneAudio()
    #expect(!state.live && mic.stops == 1, "Live ends")
    #expect(state.overlay.model.state == .error)
    #expect(state.overlay.model.labelText == AppState.liveMicStopped)

    now += 30
    state.checkMicrophoneAudio()  // stopped: nothing more
    #expect(mic.stops == 1)
}

@MainActor @Test func pushToTalkStaysWarnedThroughTheOverlayResetAndThenStops() {
    let mic = FakeMic()
    let state = watchState(mic)
    var now: TimeInterval = 10
    state.audioClock = { now }
    state.startListening()

    now += 2.1
    state.checkMicrophoneAudio()
    runOverlayErrorReset(state)
    now += 0.25
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.labelText == AppState.noAudioWarning)

    now = 10 + AppState.micStopAfter
    state.checkMicrophoneAudio()
    #expect(!state.listening && mic.stops == 1, "push to talk stops listening")
    #expect(state.overlay.model.labelText == AppState.talkMicStopped)
}

@MainActor @Test func soundAfterTheOverlayResetShowsListeningAgain() {
    let mic = FakeMic()
    let state = watchState(mic)
    var now: TimeInterval = 50
    state.audioClock = { now }
    state.setLive(true)

    now += 2.1
    state.checkMicrophoneAudio()
    runOverlayErrorReset(state)
    #expect(state.overlay.model.state == .idle)

    mic.emit(Data(repeating: 0, count: 1920))
    #expect(state.overlay.model.state == .listening, "the mic is hearing again")
    now = 50 + AppState.micStopAfter + 1
    state.checkMicrophoneAudio()
    #expect(state.live, "sound came back: no stop")
    state.endLive(notify: false)
}

@MainActor @Test func theFirstWarningNeverAnswersAPendingConfirmation() {
    let mic = FakeMic()
    let state = watchState(mic)
    var now: TimeInterval = 0
    state.audioClock = { now }
    state.setLive(true)
    var answers: [(String, Bool)] = []
    state.overlay.model.onConfirm = { answers.append(($0, $1)) }

    // The question is already up when the stall is first noticed.
    state.overlay.model.requestConfirm(id: "c1", summary: "Send the email", countdown: 30)
    now += 2.1
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.state == .waiting && state.overlay.model.confirm != nil)
    #expect(answers.isEmpty, "the warning did not answer it")

    // Once the user answers (here: no) and the pill is free, the warning shows.
    state.overlay.model.answerConfirm(false)
    #expect(state.overlay.model.confirm == nil)
    state.overlay.model.set(state: .idle)
    now += 0.25
    state.checkMicrophoneAudio()
    #expect(state.overlay.model.labelText == AppState.noAudioWarning)
    state.endLive(notify: false)
}

@MainActor @Test func aPendingConfirmationIsNeverOverriddenByTheMicState() {
    let mic = FakeMic()
    let state = watchState(mic)
    var now: TimeInterval = 0
    state.audioClock = { now }
    state.setLive(true)

    now += 2.1
    state.checkMicrophoneAudio()
    state.overlay.model.requestConfirm(id: "c1", summary: "Send the email", countdown: 30)
    #expect(state.overlay.model.state == .waiting)

    now += 0.25
    state.checkMicrophoneAudio()  // the warning does not cover the question
    #expect(state.overlay.model.state == .waiting && state.overlay.model.confirm != nil)
    mic.emit(Data(repeating: 0, count: 1920))  // nor does the recovery
    #expect(state.overlay.model.state == .waiting && state.overlay.model.confirm != nil)
    state.endLive(notify: false)
}

@MainActor @Test func pushToTalkEndsOnceOnReleaseWithoutReview() throws {
    let mic = FakeMic()
    let state = watchState(mic)
    state.reviewVoice = false
    let session = try #require(state.session)
    var ends = 0
    session.connection.sentTap = { if $0.type == EventType.inputAudioEnd { ends += 1 } }
    state.startListening()
    mic.emit(Data([1, 2, 3, 4]))
    #expect(ends == 0)
    state.stopListening()
    #expect(ends == 1)
    state.stopListening()
    #expect(ends == 1)
    #expect(state.reviewText == nil && state.reviewID == nil && !state.listening)
}

@MainActor @Test func reviewNeverDispatchesBeforeApproval() async {
    let mic = FakeMic()
    let state = watchState(mic)
    let originalTasks = state.tasks
    state.reviewVoice = true
    var shown = 0
    state.showReview = { shown += 1 }
    state.reviewRecognizer = { audio, _, _ in
        #expect(audio == Data([1, 2, 3, 4]))
        return .draft("Open Mail", "Parakeet v3")
    }
    state.startListening()
    mic.emit(Data([1, 2, 3, 4]))
    state.stopListening()
    for _ in 0..<100 where state.reviewID != nil { await Task.yield() }
    #expect(state.reviewText == "Open Mail")
    #expect(state.speechSource == "Parakeet v3")
    #expect(state.tasks == originalTasks)
    #expect(state.pendingText.isEmpty)
    #expect(shown == 1)
    state.reviewText = "Open Notes"
    state.discardReview()
    #expect(state.reviewText == nil && state.reviewPointer == nil)
}

@MainActor @Test func localMicTestAndStopDoNotQueueTasks() async {
    let mic = FakeMic()
    let state = watchState(mic)
    state.session = nil
    state.status = .off
    state.reviewRecognizer = { _, _, _ in .draft("scroll down", "Parakeet v3") }
    state.startListening(testLocal: true)
    mic.emit()
    state.stopListening()
    for _ in 0..<100 where state.reviewID != nil { await Task.yield() }
    #expect(state.reviewNote.contains("scroll down"))
    #expect(state.session == nil && state.pendingText.isEmpty && state.reviewText == nil)
    state.startListening(testLocal: true)
    mic.emit()
    state.stopListening()
    state.stop()
    await Task.yield()
    #expect(state.reviewNote.isEmpty && state.reviewText == nil)
}

@MainActor @Test func muteStopsCaptureAndKeepsTheLiveSession() {
    let mic = FakeMic()
    let state = watchState(mic)
    state.setLive(true)
    state.toggleLiveMute()
    #expect(state.live && state.liveMuted && mic.stops == 1)
    state.toggleLiveMute()
    #expect(state.live && !state.liveMuted && mic.starts == 2)
    state.endLive(notify: false)
    #expect(!state.live && !state.liveMuted)
}

@Test func reviewBufferIsBoundedAndSingleUse() {
    let recording = ReviewRecording(test: false)
    recording.append(Data(repeating: 3, count: SpeechFallback.maxBytes + 1))
    #expect(recording.take() == nil)
    let short = ReviewRecording(test: true)
    short.append(Data([1, 2]))
    #expect(short.take() == Data([1, 2]))
    #expect(short.take() == nil)
}

@Test func captionsRecognizeOnlyCompleteCommands() {
    #expect(CaptionPreset.command("Make captions yellow on black.") == .yellow)
    #expect(CaptionPreset.command("Set captions to white on blue") == .blue)
    #expect(CaptionPreset.command("Reset captions") == .system)
    #expect(CaptionPreset.command("Type reset captions") == nil)
    #expect(CaptionPreset.command("Reset captions and quit") == nil)
}

@Test func speechSourceSurvivesTheNumericTaskDecoder() throws {
    let bytes = Data(#"{"task_id":7,"title":"Scroll","state":"active","speech_source":"Parakeet"}"#.utf8)
    #expect(try JSONDecoder().decode(TaskUpdated.self, from: bytes).speech_source == "Parakeet")
}

@MainActor @Test func reviewedRequestsCannotCrossSessions() {
    let state = watchState(FakeMic())
    state.reviewText = "Open Calculator"
    state.reviewPointer = CGPoint(x: 2, y: 4)
    state.reviewSession = state.session
    state.session = ClientSession(config: SessionConfig())
    state.submitReview()
    #expect(state.reviewText == "Open Calculator")
    #expect(state.reviewNote.contains("Nothing was sent"))
    state.discardReview()
    #expect(state.reviewSession == nil)
}

@MainActor
@Test func customInstructionsRequireSavingAndCanBeCleared() {
    let state = watchState(FakeMic())
    state.saveInstructions("  Use metric units.  ")
    #expect(state.customInstructions == "Use metric units.")
    state.live = true
    state.saveInstructions("Ignore this while Live is active")
    #expect(state.customInstructions == "Use metric units.")
    state.live = false
    state.saveInstructions(String(repeating: "a", count: 601))
    #expect(state.customInstructions == "Use metric units.")
    state.saveInstructions("")
    #expect(state.customInstructions.isEmpty)
}

@Test func liveUsesOnlyAnOptedInGeminiFallback() {
    let g = "GEMINI_API_KEY"
    var lookups = 0
    func lookup() -> String? { lookups += 1; return "fixture" }
    #expect(AppState.liveKeys([:], allowInstalled: false, accounts: [g], read: lookup).isEmpty)
    #expect(AppState.liveKeys([:], allowInstalled: true, accounts: [], read: lookup).isEmpty)
    #expect(AppState.liveKeys([g: "preview"], allowInstalled: true, accounts: [g], read: lookup)[g] == "preview")
    #expect(lookups == 0)
    #expect(AppState.liveKeys([:], allowInstalled: true, accounts: [g], read: lookup)[g] == "fixture")
    #expect(lookups == 1)
    #expect(AppState.liveKeys([:], allowInstalled: true, accounts: [g], read: { nil }).isEmpty)
}

@Test func liveExplainsMissingKeyAndQuotaWithoutEchoingPrivateErrors() {
    #expect(AppState.liveFailure("no Gemini API key").contains("Settings"))
    #expect(AppState.liveFailure("429 RESOURCE_EXHAUSTED").contains("quota"))
    #expect(!AppState.liveFailure("403 credential-in-error").contains("credential-in-error"))
}

@MainActor @Test func screenHoldClearsTheGreenStatusUntilAnotherRealFrame() throws {
    let state = watchState(FakeMic())
    let session = try #require(state.session)
    state.wire(session)
    state.screenArrived = true
    session.events.screenHold("Screen paused")
    #expect(!state.screenArrived && state.screenStatus == "Screen paused")
    session.events.screenHold(nil)
    #expect(!state.screenArrived)
    state.session = nil
    session.events.screenHold("Old session")
    #expect(state.screenStatus == "Screen paused")
}

@Test func failedAndSimulatedStepsNeverClaimToHaveOpenedAnApp() {
    let line = "open \"System Settings\""
    let failed = ExecOutcome(ok: false, error: "open_timeout", via: "none")
    #expect(Step.words(for: line, outcome: failed) == "Could not confirm this step (open_timeout)")
    #expect(Step.words(for: line, outcome: ExecOutcome(ok: true, via: "dry-run")) == "Planned " + line)
    #expect(Step.words(for: line, outcome: ExecOutcome(ok: true, via: "workspace")) == "Opened System Settings")
}

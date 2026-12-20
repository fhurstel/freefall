import AppKit
import FreefallClient
import FreefallCore
import SwiftUI

/// A separate recording destination. Once selected for a press it never
/// switches to a network session, even if settings change during capture.
final class ReviewRecording {
    private let lock = NSLock()
    private var audio = Data()
    private var sealed = false
    private var overflow = false
    let test: Bool
    init(test: Bool) { self.test = test }

    func append(_ chunk: Data) {
        lock.withLock {
            guard !sealed, !overflow else { return }
            guard chunk.count <= SpeechFallback.maxBytes - audio.count else {
                overflow = true
                audio.removeAll()
                return
            }
            audio.append(chunk)
        }
    }

    func take() -> Data? {
        lock.withLock {
            guard !sealed else { return nil }
            sealed = true
            defer { audio = Data() }
            return overflow ? nil : audio
        }
    }
}

enum ReviewResult: Equatable {
    case draft(String, String)
    case stop, silence, unavailable

    static func recognize(_ data: Data, model: String, language: String) async -> ReviewResult {
        guard !data.isEmpty else { return .silence }
        let selected = LocalSpeechModel.named(model) ?? LocalSpeechModel.named(LocalSpeechModel.defaultID)
        if let selected {
            let result = await Task.detached(priority: .userInitiated) {
                localModel(data, model: selected, language: language)
            }.value
            if result != .unavailable { return result }
        }
        let apple = AppleOnDeviceSpeech()
        let locale = SpeechFallback.locale(voiceLanguage: language)
        guard apple.supportsOnDevice(locale), await apple.authorize(),
              let words = try? await apple.transcribe(data, locale: locale),
              !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .unavailable }
        return .draft(words, "Apple on device")
    }

    private static func localModel(_ data: Data, model: LocalSpeechModel, language: String) -> ReviewResult {
        let child = Process(), input = Pipe(), output = Pipe()
        do {
            let cmd = try BrainProcess.tool(["speech-model", "preview", model.id, "--language", language])
            child.executableURL = URL(fileURLWithPath: cmd.executable)
            child.arguments = cmd.arguments
            child.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/opt/homebrew/bin",
                                 "HF_HUB_OFFLINE": "1", "PYTHONUTF8": "1"]
            child.standardInput = input
            child.standardOutput = output
            child.standardError = FileHandle.nullDevice
            try child.run()
            DispatchQueue.global().asyncAfter(deadline: .now() + 45) {
                if child.isRunning { child.terminate() }
            }
            let writer = input.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            do {
                defer { try? writer.close() }
                try writer.write(contentsOf: data)
            }
            let bytes = output.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            guard child.terminationReason == .exit else { return .unavailable }
            switch child.terminationStatus {
            case 0:
                let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? .silence : .draft(text, model.name)
            case 2: return .silence
            case 3: return .stop
            default: return .unavailable
            }
        } catch {
            if child.isRunning { child.terminate() }
            return .unavailable
        }
    }
}

extension AppState {
    func finishReview(_ recording: ReviewRecording) {
        reviewRecording = nil
        guard let data = recording.take() else {
            reviewNote = "Recording too long. Please try a shorter request."
            overlay.model.showError("Recording too long")
            return
        }
        let id = UUID()
        reviewID = id
        reviewPointer = Displays.pointer
        let model = speechModel, language = voiceLanguage
        reviewNote = "Transcribing on this Mac…"
        let recognize = reviewRecognizer
        Task { @MainActor [weak self] in
            let result = await recognize(data, model, language)
            guard let self, self.reviewID == id else { return }
            self.reviewID = nil
            self.overlay.model.set(state: .idle)
            switch result {
            case .draft(let text, let source):
                self.speechSource = source
                if recording.test {
                    self.reviewNote = "\(source) heard “\(text)”. No task started."
                } else if Self.stopPhrase(text) {
                    self.stop()
                } else {
                    self.reviewNote = ""
                    self.reviewText = text
                    self.showReview()
                }
            case .stop:
                if recording.test { self.reviewNote = "Heard a stop command. No task started." }
                else { self.stop() }
            case .silence, .unavailable:
                self.reviewNote = result == .silence ? "No speech heard. Try again." : "Check the microphone or install Parakeet in Voice settings."
                self.overlay.model.showError(self.reviewNote)
            }
        }
    }

    static func stopPhrase(_ text: String) -> Bool {
        ["stop", "stop stop", "cancel", "please stop", "stop please"].contains(
            text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines)))
    }

    func discardReview() {
        reviewID = nil
        reviewText = nil
        reviewNote = ""
        reviewPointer = nil
        reviewSession = nil
    }

    func submitReview() {
        guard let text = reviewText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        if Self.stopPhrase(text) { stop(); return }
        if applyCaptionCommand(text) { discardReview(); return }
        guard !live, let session, session === reviewSession, status == .connected, disclosureAccepted,
              !session.stopped, let point = reviewPointer else {
            reviewNote = "Reconnect and record a new request. Nothing was sent."
            return
        }
        guard checkReadiness(for: .typed) == nil else {
            reviewNote = "Check permissions in Settings before sending."
            return
        }
        guard session.sendReviewed(text, pointer: point) else {
            reviewNote = "Session unavailable. Nothing was sent."
            return
        }
        discardReview()
    }

    func applyCaptionCommand(_ text: String) -> Bool {
        guard let preset = CaptionPreset.command(text) else { return false }
        captionPreset = preset
        overlay.model.say("Captions · " + preset.rawValue)
        return true
    }
}

struct ReviewCard: View {
    @ObservedObject var state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(state.speechSource + " · Review before sending", systemImage: "waveform")
                .font(T.label)
            TextField("Edit your request", text: Binding(get: { state.reviewText ?? "" },
                                                          set: { state.reviewText = $0 }), axis: .vertical)
                .lineLimit(1...4).textFieldStyle(.roundedBorder)
            if state.letModelSeeFreefall {
                Text("Freefall windows are visible in screen captures.").font(T.caption).foregroundStyle(P.hold)
            }
            if !state.reviewNote.isEmpty { Text(state.reviewNote).font(T.callout) }
            HStack {
                Button("Discard") { state.discardReview() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Send request") { state.submitReview() }
                    .buttonStyle(.borderedProminent)
                    .disabled((state.reviewText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(12).background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 12))
    }
}

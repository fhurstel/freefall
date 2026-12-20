import Foundation
import Testing
@testable import FreefallApp

/// Settings kept in memory, so the test touches no file in ~/Library/Preferences.
private final class MemoryDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    init() { super.init(suiteName: "freefall.tests.memory")! }
    override func register(defaults registrationDictionary: [String: Any]) {
        values.merge(registrationDictionary) { saved, _ in saved }
    }
    override func object(forKey key: String) -> Any? { values[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func string(forKey key: String) -> String? { values[key] as? String }
}

/// Regression: `--shot onboarding-try` set the Demo model in the user's own
/// settings, so the real install kept planning without ever acting.
@Test func shotsNeverWriteTheUsersSettings() {
    let before = (AppState.store, HistoryStore.enabled)
    defer { (AppState.store, HistoryStore.enabled) = before }
    let marker = "shots-isolation-\(UUID().uuidString)"

    // A shot's own store is a named throwaway suite, never the standard settings.
    #expect(Shots.suite == "ai.freefall.app.shots")
    #expect(Shots.suite != Bundle.main.bundleIdentifier)

    Shots.isolateSettings(store: MemoryDefaults())
    #expect(AppState.store !== UserDefaults.standard)
    #expect(HistoryStore.enabled == false)

    // What a shot sets (provider Demo) lands in that store only.
    AppState.store.set("Demo", forKey: marker)
    #expect(AppState.store.string(forKey: marker) == "Demo")
    #expect(UserDefaults.standard.object(forKey: marker) == nil)
}

@Test func previewSubmitsOnReleaseAndPrefersInstalledAvaWithoutEnablingSpeech() {
    let store = MemoryDefaults()
    let ava = "com.apple.voice.premium.en-US.Ava"
    AppState.registerPreviewDefaults(in: store, hasVoice: { $0 == ava })
    #expect(store.object(forKey: "reviewVoice") as? Bool == false)
    #expect(store.string(forKey: "voiceName") == ava)
    #expect(store.object(forKey: "voiceOn") == nil)

    let missing = MemoryDefaults()
    AppState.registerPreviewDefaults(in: missing, hasVoice: { _ in false })
    #expect(missing.string(forKey: "voiceName") == nil)
}

@Test func previewRespectsReviewAndSavedVoiceChoices() {
    for name in ["", "other.voice"] {
        let store = MemoryDefaults()
        store.set(true, forKey: "reviewVoice")
        store.set(name, forKey: "voiceName")
        AppState.registerPreviewDefaults(in: store, hasVoice: { _ in true })
        #expect(store.object(forKey: "reviewVoice") as? Bool == true)
        #expect(store.string(forKey: "voiceName") == name)
    }
    let cloud = MemoryDefaults()
    cloud.set("openai", forKey: "voiceEngine")
    AppState.registerPreviewDefaults(in: cloud, hasVoice: { _ in true })
    #expect(cloud.string(forKey: "voiceName") == nil)
}

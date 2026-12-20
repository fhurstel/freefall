import Foundation
import Testing
@testable import FreefallClient
@testable import FreefallCore

@Suite struct MacNavigationTests {
    @Test func queryIsAnExactGoogleSearch() {
        func query(_ value: String) -> String? { URL(string: value).flatMap(MacNavigation.searchQuery) }
        #expect(query("https://www.google.com/search?q=weather+today") == "weather today")
        #expect(query("https://www.google.com/search?q=A%2BB&source=test") == "A+B")
        #expect(query("https://www.google.com/search?q=x&q=y") == nil)
        #expect(query("https://www.google.com.example.com/search?q=weather") == nil)
        #expect(query("https://www.google.com/url?q=weather") == nil)
        #expect(query("http://www.google.com/search?q=weather") == nil)
    }

    @Test func navigationNeverOpensIfStoppedOrOutsideUnrestrictedDrive() {
        for mode in [InputMode.dryRun, .guide, .background, .drive] {
            let executor = FreefallClient.Executor(mode: mode)
            executor.performOpen = { _, _ in Issue.record("Unexpected launch"); return "failed" }
            let result = MacNavigation.open("Wi-Fi Settings", backend: executor) { mode != .drive }
            #expect(!result.outcome.ok)
            executor.targetApp = "Safari"
            #expect(!MacNavigation.open("Wi-Fi Settings", backend: executor) { true }.outcome.ok)
        }
    }

    @Test func stalledCallbacksRequestNewPixelsAndNeverOverwriteANewerFrame() throws {
        let suite = QuietStreamTests()
        let (c, box) = try suite.capturer(quiet: 5, answer: false)
        c.lastCallback = c.clock.now()
        c.quietTick()
        #expect(box.asked == 1)
        c.lastSent = c.clock.now()
        box.pending?(try SecureFieldMaskTests.white())
        suite.drain(c)
        #expect(box.frames.isEmpty)
    }
}

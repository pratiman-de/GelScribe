import Foundation
import Testing
@testable import GelScribeApp

@MainActor @Suite struct UpdatesTests {
    private let key = Data(repeating: 7, count: 32).base64EncodedString()

    @Test func onlyACopyWithTheFeedAndTheKeyCanUpdate() {
        let feed = "https://example.com/appcast.xml"
        #expect(AppUpdates.canUpdate(["SUFeedURL": feed, "SUPublicEDKey": key]))
        #expect(AppUpdates.canUpdate(["SUFeedURL": "http://localhost:8417/appcast.xml", "SUPublicEDKey": key]))
        #expect(!AppUpdates.canUpdate([:]))
        #expect(!AppUpdates.canUpdate(["SUFeedURL": feed]))
        #expect(!AppUpdates.canUpdate(["SUPublicEDKey": key]))
        #expect(!AppUpdates.canUpdate(["SUFeedURL": feed, "SUPublicEDKey": "not a key"]))
        #expect(!AppUpdates.canUpdate(["SUFeedURL": "http://example.com/appcast.xml", "SUPublicEDKey": key]))
        #expect(AppUpdates(info: [:]).updater == nil)
    }

    @Test func aVersionThatWasJustInstalledChecksAtOnce() {
        let name = "UpdatesTests-\(UUID().uuidString)", d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        #expect(AppUpdates.isFirstLaunch(of: "909", d) && !AppUpdates.isFirstLaunch(of: "909", d))
        #expect(AppUpdates.isFirstLaunch(of: "10000", d) && !AppUpdates.isFirstLaunch(of: "10000", d))
    }

    @Test func checkingTurnedOffInAnOlderVersionStaysOff() {
        let name = "UpdatesTests-\(UUID().uuidString)", d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        #expect(!AppUpdates.takeOldSetting(d))   // never set: it was on
        d.set(true, forKey: AppUpdates.oldSettingKey)
        #expect(!AppUpdates.takeOldSetting(d))
        d.set(false, forKey: AppUpdates.oldSettingKey)
        #expect(AppUpdates.takeOldSetting(d))
        #expect(d.object(forKey: AppUpdates.oldSettingKey) == nil && !AppUpdates.takeOldSetting(d))   // asked once: Settings decides from here on
    }
}

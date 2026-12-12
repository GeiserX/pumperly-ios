import Combine
import CoreLocation
import XCTest
@testable import Pumperly

/// The watch app and its complications: targets, embedding, strings and the fuel sync.
final class WatchTargetsTests: XCTestCase {
    /// The repository root, from this file's path (tests run on the Mac that built them).
    private static let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    private func projectYml() throws -> String {
        try String(contentsOf: Self.repoRoot.appendingPathComponent("project.yml"), encoding: .utf8)
    }

    /// The lines of one top-level target block under `targets:` (indented by two spaces).
    private func targetBlock(_ name: String, in yaml: String) throws -> String {
        let lines = yaml.components(separatedBy: "\n")
        let start = try XCTUnwrap(lines.firstIndex(of: "  \(name):"), "target \(name) missing from project.yml")
        let rest = lines[(start + 1)...]
        // The block ends at the next target (two-space key) or the next top-level key.
        let end = rest.firstIndex { line in
            guard let first = line.first else { return false }
            if first != " " { return true }
            return line.hasPrefix("  ") && !line.hasPrefix("   ") && !line.dropFirst(2).hasPrefix("#")
        } ?? lines.endIndex
        return lines[start..<end].joined(separator: "\n")
    }

    func testProjectListsBothWatchTargetsWithTheirBundleIds() throws {
        let yaml = try projectYml()
        let app = try targetBlock("PumperlyWatch", in: yaml)
        XCTAssertTrue(app.contains("platform: watchOS"), app)
        XCTAssertTrue(app.contains("type: application"), app)
        XCTAssertTrue(app.contains("PRODUCT_BUNDLE_IDENTIFIER: com.pumperly.app.watchkitapp\n"), app)
        XCTAssertTrue(app.contains("WKCompanionAppBundleIdentifier: com.pumperly.app\n"), app)
        XCTAssertTrue(app.contains("WKApplication: true"), app)
        XCTAssertTrue(app.contains("PROVISIONING_PROFILE_SPECIFIER: Pumperly Watch App Store"), app)
        XCTAssertTrue(app.contains("- group.com.pumperly.app"), app)

        let widget = try targetBlock("PumperlyWatchWidget", in: yaml)
        XCTAssertTrue(widget.contains("platform: watchOS"), widget)
        XCTAssertTrue(widget.contains("type: app-extension"), widget)
        XCTAssertTrue(widget.contains("PRODUCT_BUNDLE_IDENTIFIER: com.pumperly.app.watchkitapp.widget"), widget)
        XCTAssertTrue(widget.contains("NSExtensionPointIdentifier: com.apple.widgetkit-extension"), widget)
        XCTAssertTrue(widget.contains("PROVISIONING_PROFILE_SPECIFIER: Pumperly Watch Widget App Store"), widget)

        let phone = try targetBlock("Pumperly", in: yaml)
        XCTAssertTrue(phone.contains("- target: PumperlyWatch\n"), phone)
    }

    /// The built iPhone app carries the watch app, as the App Store build must.
    func testIPhoneAppEmbedsTheWatchApp() throws {
        let watchApp = Bundle.main.bundleURL.appendingPathComponent("Watch/PumperlyWatch.app")
        let info = try XCTUnwrap(Bundle(url: watchApp)?.infoDictionary, "no watch app at \(watchApp.path)")
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, "com.pumperly.app.watchkitapp")
        XCTAssertEqual(info["WKCompanionAppBundleIdentifier"] as? String, "com.pumperly.app")
        XCTAssertEqual(info["CFBundleShortVersionString"] as? String, AppConfig.appVersion)
        let widget = watchApp.appendingPathComponent("PlugIns/PumperlyWatchWidget.appex")
        XCTAssertEqual(Bundle(url: widget)?.bundleIdentifier, "com.pumperly.app.watchkitapp.widget")
    }

    func testWatchStringsHaveTheSameKeysInEnglishAndSpanish() throws {
        func table(_ language: String) throws -> [String: String] {
            let url = Self.repoRoot.appendingPathComponent("PumperlyWatch/Common/Resources/\(language).lproj/Watch.strings")
            return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String], url.path)
        }
        let english = try table("en")
        let spanish = try table("es")
        XCTAssertFalse(english.isEmpty)
        XCTAssertEqual(Set(english.keys), Set(spanish.keys))
        XCTAssertTrue(spanish.values.allSatisfy { !$0.isEmpty })
        XCTAssertEqual(spanish["watch.title"], "Lo más barato cerca")
    }

    func testSyncContextRoundTripsTheFuel() {
        XCTAssertEqual(WatchSync.context(for: .ev) as? [String: String], ["fuel": "EV"])
        for fuel in FuelType.allCases {
            XCTAssertEqual(WatchSync.fuel(from: WatchSync.context(for: fuel)), fuel)
        }
        XCTAssertNil(WatchSync.fuel(from: ["fuel": "KEROSENE"]))
        XCTAssertNil(WatchSync.fuel(from: [:]))
        XCTAssertNil(WatchSync.fuel(from: ["fuel": 7]))
    }

    private func makeSettings() throws -> SharedSettings {
        let suite = "test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return SharedSettings(defaults: defaults)
    }

    @MainActor
    func testActivationSeedsAFreshWatchEvenWhenTheMapIsAlreadyInSync() throws {
        let phone = try makeSettings()
        phone.fuel = .e5
        phone.webFuel = .e5
        phone.hasChosenFuel = true
        let watch = try makeSettings()
        XCTAssertEqual(watch.fuel, .defaultFuel)
        WatchSync.publishCurrentFuel(settings: phone) { context in
            XCTAssertEqual(WatchSync().apply(context, settings: watch), .e5)
        }
        XCTAssertEqual(watch.fuel, .e5)
    }

    @MainActor
    func testRelaunchDoesNotRestampACarPlayChoiceOverALaterWatchPick() throws {
        let phone = try makeSettings()
        let watch = try makeSettings()
        WatchSync.publishCurrentFuel(settings: phone) { _ in }
        CarPlayMapping.choose(.e5, in: phone) { _ in
            WatchSync.recordPhoneChoice(defaults: phone.defaults, at: 10)
        }
        var queued: [String: Any] = [:]
        WatchSync.selectOnWatch(.lpg, settings: watch, at: 20) { queued = $0 }
        WatchSync.publishCurrentFuel(settings: phone) { context in
            XCTAssertEqual(context["fuelPickedAt"] as? TimeInterval, 10)
        }
        XCTAssertTrue(WatchSync.receiveWatchPick(queued, settings: phone, reload: {}, flush: {}))
        XCTAssertEqual(phone.fuel, .lpg)
    }

    @MainActor
    func testQueuedWatchPickNewerThanPhoneChoiceWinsAfterShellLaunch() throws {
        let phone = try makeSettings()
        let watch = try makeSettings()
        // The last published snapshot still refers to the previous fuel.
        phone.fuel = .b7
        WatchSync.publishCurrentFuel(settings: phone) { _ in }
        phone.fuel = .e5
        phone.hasChosenFuel = true
        phone.defaults.set(10.0, forKey: "fuelPickedAt")
        var queued: [String: Any] = [:]
        WatchSync.selectOnWatch(.lpg, settings: watch, at: 20) { queued = $0 }

        // The shell needs to sync before activation has published this fuel.
        var snapshot: [String: Any] = [:]
        let shell = ShellModel(settings: phone, notifyWatch: { _ in
            WatchSync.publishCurrentFuel(settings: phone) { snapshot = $0 }
        })
        shell.start(restoredURL: nil, restoredPendingURL: nil, restoredError: .offline)
        XCTAssertEqual(WatchSync.fuel(from: snapshot), .e5)
        XCTAssertEqual(snapshot["fuelPickedAt"] as? TimeInterval, 10)
        XCTAssertTrue(WatchSync.receiveWatchPick(queued, settings: phone, reload: {}, flush: {}))
        XCTAssertEqual(phone.fuel, .lpg)
        XCTAssertEqual(shell.requestedFuel, .lpg)
    }

    @MainActor
    func testRepublishingChangesTheContextButKeepsThePickTime() throws {
        let phone = try makeSettings()
        let watch = try makeSettings()
        let sync = WatchSync()
        phone.fuel = .e5
        var first: [String: Any] = [:]
        WatchSync.publishCurrentFuel(settings: phone) { first = $0 }
        let firstID = try XCTUnwrap(first["publicationID"] as? String)
        let pickedAt = try XCTUnwrap(first["fuelPickedAt"] as? TimeInterval)
        sync.apply(first, settings: watch)
        WatchSync.selectOnWatch(.lpg, settings: watch, at: pickedAt + 1) { _ in }
        var second: [String: Any] = [:]
        WatchSync.publishCurrentFuel(settings: phone) { second = $0 }
        XCTAssertNotEqual(firstID, try XCTUnwrap(second["publicationID"] as? String))
        XCTAssertEqual(second["fuelPickedAt"] as? TimeInterval, pickedAt)
        XCTAssertNil(sync.apply(second, settings: watch))
        XCTAssertEqual(watch.fuel, .lpg)
        let replacement = try makeSettings()
        XCTAssertEqual(sync.apply(second, settings: replacement), .e5)
    }

    @MainActor
    func testPendingPickSurvivesRelaunchUntilANewerPhoneChoiceArrives() throws {
        let watch = try makeSettings()
        WatchSync.selectOnWatch(.ev, settings: watch, at: 10) { _ in }
        WatchSync.selectOnWatch(.lpg, settings: watch, at: 20) { _ in }
        let restored = SharedSettings(defaults: watch.defaults)
        let sync = WatchSync()
        sync.apply(["fuel": "E5", "fuelPickedAt": 15.0], settings: restored)
        let pending = try XCTUnwrap(restored.pendingWatchPick)
        XCTAssertEqual(WatchSync.fuel(from: pending), .lpg)
        XCTAssertEqual(pending["fuelPickedAt"] as? TimeInterval, 20)
        sync.apply(["fuel": "E5", "fuelPickedAt": 25.0], settings: restored)
        XCTAssertNil(restored.pendingWatchPick)
        XCTAssertEqual(restored.fuel, .e5)
    }

    @MainActor
    func testIntentWaitEndsAtActivationOrTimeout() async {
        var pauses = 0
        await WatchSync.waitForActivation(isActive: { pauses == 2 }, pause: { pauses += 1 })
        XCTAssertEqual(pauses, 2)
        pauses = 0
        await WatchSync.waitForActivation(isActive: { false }, pause: { pauses += 1 })
        XCTAssertEqual(pauses, 15)
    }

    func testWatchTimeoutRequiresPermissionBeforeUsingSavedLocation() {
        let fix = WatchLocator.Outcome.coordinate(latitude: 1, longitude: 2, timestamp: Date())
        for status in [CLAuthorizationStatus.notDetermined, .denied, .restricted] {
            XCTAssertEqual(WatchLocator.authorizedOutcome(.unavailable, status: status), .denied)
            XCTAssertEqual(WatchLocator.authorizedOutcome(fix, status: status), .denied)
        }
        for status in [CLAuthorizationStatus.authorizedWhenInUse, .authorizedAlways] {
            XCTAssertEqual(WatchLocator.authorizedOutcome(.unavailable, status: status), .unavailable)
            XCTAssertEqual(WatchLocator.authorizedOutcome(fix, status: status), fix)
            XCTAssertEqual(WatchLocator.authorizedOutcome(.denied, status: status), .denied)
        }
    }

    @MainActor
    func testWatchReusesNonemptyLastKnownAreaUnlessForced() async throws {
        let watch = try makeSettings()
        let model = WatchModel(settings: watch, sendToPhone: { _ in }, reloadTimelines: {},
                               loadEntry: { fuel, _ in TimelineMapping.sample(fuel: fuel).inLastKnownArea(true) })
        let loaded = expectation(description: "Saved area loaded")
        let observation = model.$isLoading.dropFirst().filter { !$0 }.first().sink { _ in loaded.fulfill() }
        defer { observation.cancel() }
        model.refresh()
        await fulfillment(of: [loaded], timeout: 5)
        guard case .lastKnownArea(let rows) = model.content, !rows.isEmpty else {
            return XCTFail("Expected stations in the saved area")
        }
        model.refresh()
        XCTAssertFalse(model.isLoading)
        model.refresh(force: true)
        XCTAssertTrue(model.isLoading)
    }

    @MainActor
    func testWatchPickUpdatesPhoneWidgetAndMapWithoutBouncing() throws {
        let phone = try makeSettings()
        let watch = try makeSettings()
        let sync = WatchSync()
        let shell = ShellModel(settings: phone, notifyWatch: { _ in })
        shell.start(restoredURL: nil, restoredPendingURL: nil, restoredError: .offline)
        var reloads = 0
        var flushes = 0
        var messages: [[String: Any]] = []
        let model = WatchModel(settings: watch, sendToPhone: { messages.append($0) },
                               reloadTimelines: {}, loadEntry: { fuel, _ in TimelineMapping.sample(fuel: fuel) })
        model.select(.lpg)
        model.select(.lpg)
        XCTAssertEqual(model.fuel, .lpg)
        XCTAssertEqual(messages.count, 1)
        let message = try XCTUnwrap(messages.first)
        for _ in 0..<2 {
            WatchSync.receiveWatchPick(message, settings: phone, reload: { reloads += 1 }, flush: {
                XCTAssertEqual(phone.fuel, .lpg)
                flushes += 1
            })
        }
        XCTAssertEqual(flushes, 1)
        XCTAssertEqual(watch.fuel, .lpg)
        XCTAssertEqual(phone.fuel, .lpg)
        XCTAssertTrue(phone.hasChosenFuel)
        XCTAssertEqual(reloads, 1)
        XCTAssertNil(phone.webFuel)
        XCTAssertEqual(shell.requestedFuel, .lpg)
        sync.onFuelReceived = { _ in XCTFail("An acknowledgement must not trigger another change") }
        WatchSync.publishCurrentFuel(settings: phone) { context in
            XCTAssertNil(sync.apply(context, settings: watch))
        }
    }

    @MainActor
    func testQueuedWatchPickCannotReplaceANewerMessage() throws {
        let phone = try makeSettings()
        let watch = try makeSettings()
        var queued: [String: Any] = [:]
        WatchSync.selectOnWatch(.lpg, settings: watch, at: 10) { queued = $0 }
        WatchSync.selectOnWatch(.ev, settings: watch, at: 20) { message in
            WatchSync.receiveWatchPick(message, settings: phone, reload: {}, flush: {})
        }
        WatchSync.receiveWatchPick(queued, settings: phone, reload: {}, flush: { XCTFail("Stale pick") })
        WatchSync.receiveWatchPick(["fuel": "nonsense"], settings: phone, reload: {}, flush: { XCTFail("Invalid pick") })
        XCTAssertEqual(phone.fuel, .ev)
    }

    @MainActor
    func testNewPhoneChoiceCanReturnToThePreviousFuelAfterAWatchPick() throws {
        let phone = try makeSettings()
        let watch = try makeSettings()
        let sync = WatchSync()
        phone.fuel = .e5
        WatchSync.publishCurrentFuel(settings: phone) { sync.apply($0, settings: watch) }
        var queued: [String: Any] = [:]
        WatchSync.selectOnWatch(.lpg, settings: watch, at: 10) { queued = $0 }
        WatchSync.publishCurrentFuel(settings: phone) { sync.apply($0, settings: watch) }
        XCTAssertEqual(watch.fuel, .lpg)
        WatchSync.receiveWatchPick(queued, settings: phone, reload: {}, flush: {})
        phone.fuel = .e5
        WatchSync.recordPhoneChoice(defaults: phone.defaults, at: 30)
        WatchSync.publishCurrentFuel(settings: phone) { sync.apply($0, settings: watch) }
        XCTAssertEqual(watch.fuel, .e5)
        WatchSync.receiveWatchPick(queued, settings: phone, reload: {}, flush: { XCTFail("Stale pick") })
        XCTAssertEqual(phone.fuel, .e5)
    }

    /// A fuel picked on the watch stays until the iPhone's fuel really changes.
    @MainActor
    func testRepeatedContextDoesNotUndoAWatchPick() throws {
        let suite = "test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SharedSettings(defaults: defaults)
        let sync = WatchSync()

        XCTAssertEqual(sync.apply(["fuel": "E5"], settings: settings), .e5)
        XCTAssertEqual(settings.fuel, .e5)

        settings.fuel = .lpg // picked on the watch
        XCTAssertNil(sync.apply(["fuel": "E5"], settings: settings))
        XCTAssertEqual(settings.fuel, .lpg)

        XCTAssertEqual(sync.apply(["fuel": "B7"], settings: settings), .b7)
        XCTAssertEqual(settings.fuel, .b7)

        XCTAssertNil(sync.apply(["fuel": "nonsense"], settings: settings))
        XCTAssertNil(sync.apply([:], settings: settings))
        XCTAssertEqual(settings.fuel, .b7)
    }
}

import CoreLocation
import UIKit
import WebKit
import XCTest
@testable import Pumperly

final class GeolocationBridgeTests: XCTestCase {
    /// Records what the page posts and never answers, like CoreLocation when no new fix arrives.
    private final class SilentHandler: NSObject, WKScriptMessageHandler {
        var bodies: [[String: Any]] = []
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            if let body = message.body as? [String: Any] { bodies.append(body) }
        }
    }

    /// Stands in for CoreLocation with a chosen permission state, optional cached fix and call log.
    private final class FakeLocationManager: CLLocationManager {
        var status: CLAuthorizationStatus = .notDetermined
        var accuracy: CLAccuracyAuthorization = .fullAccuracy
        override var accuracyAuthorization: CLAccuracyAuthorization { accuracy }
        var calls: [String] = []
        override var authorizationStatus: CLAuthorizationStatus { status }
        var cachedFix: CLLocation?
        override var location: CLLocation? { cachedFix }
        override func requestWhenInUseAuthorization() { calls.append("ask") }
        override func requestLocation() { calls.append("request") }
        override func startUpdatingLocation() { calls.append("start") }
        override func stopUpdatingLocation() { calls.append("stop") }
    }

    @MainActor
    private final class PageNavigation: NSObject, WKNavigationDelegate {
        let finished = XCTestExpectation(description: "Geolocation fixture navigation")
        private(set) var error: Error?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finished.fulfill()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            self.error = error
            finished.fulfill()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            self.error = error
            finished.fulfill()
        }
    }

    @MainActor private var window: UIWindow?
    @MainActor private weak var previousKeyWindow: UIWindow?

    override func tearDown() async throws {
        await MainActor.run {
            window?.isHidden = true
            window?.rootViewController = nil
            window = nil
            previousKeyWindow?.makeKey()
            previousKeyWindow = nil
        }
        try await super.tearDown()
    }

    @MainActor
    private func loadPage(_ script: String, handler: WKScriptMessageHandler,
                          file: StaticString = #filePath, line: UInt = #line) async -> WKWebView? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
            XCTFail("No window scene available for the geolocation fixture", file: file, line: line)
            return nil
        }
        // Keep the page visible so WebKit doesn't suspend the fixture under load.
        previousKeyWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        self.window = window
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(GeolocationBridge.userScript)
        configuration.userContentController.add(handler, name: GeolocationBridge.handlerName)
        let webView = WKWebView(frame: window.bounds, configuration: configuration)
        (handler as? GeolocationBridge)?.webView = webView
        let controller = UIViewController()
        controller.view = webView
        window.rootViewController = controller
        window.makeKeyAndVisible()

        let navigation = PageNavigation()
        webView.navigationDelegate = navigation
        defer { webView.navigationDelegate = nil }
        webView.loadHTMLString("<script>\(script)</script>", baseURL: URL(string: "https://pumperly.com/"))
        let status = await XCTWaiter.fulfillment(of: [navigation.finished], timeout: 30)
        guard status == .completed else {
            XCTFail("Geolocation fixture did not finish loading within 30 seconds", file: file, line: line)
            return nil
        }
        if let error = navigation.error {
            XCTFail("Geolocation fixture failed to load: \(error)", file: file, line: line)
            return nil
        }
        return webView
    }

    @MainActor
    private func waitFor(_ event: String, file: StaticString = #filePath, line: UInt = #line,
                         _ condition: @MainActor () async throws -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if try await condition() { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out after 30 seconds waiting for \(event)", file: file, line: line)
        return false
    }

    @MainActor
    private func waitForResult(_ webView: WKWebView, file: StaticString = #filePath, line: UInt = #line) async throws -> Any? {
        var result: Any?
        let received = try await waitFor("window.result", file: file, line: line) {
            result = try await webView.evaluateJavaScript("window.result ?? null")
            return result != nil && !(result is NSNull)
        }
        return received ? result : nil
    }

    /// Both negative checks use callbacks that leave their result set once fired.
    @MainActor
    private func assertNoResultForOneSecond(_ webView: WKWebView, file: StaticString = #filePath,
                                            line: UInt = #line) async throws {
        try await Task.sleep(for: .seconds(1))
        let hasResult = try await webView.evaluateJavaScript("window.result !== undefined")
        XCTAssertEqual(hasResult as? Bool, false, file: file, line: line)
    }

    private func isolatedStorage() throws -> (SharedSettings, StationCache) {
        let suite = "test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try FileManager.default.removeItem(at: directory)
        }
        return (SharedSettings(defaults: defaults), StationCache(directory: directory))
    }

    @MainActor
    func testOfflineStationsRequireMatchingFuelAndProximityWhenKnown() throws {
        let (settings, cache) = try isolatedStorage()
        let manager = FakeLocationManager()
        manager.status = .authorizedWhenInUse
        let now = Date()
        try cache.save(.init(savedAt: now, fuel: .b7, latitude: 40, longitude: -3,
                             stations: TimelineMapping.sampleStations))
        @MainActor func load() -> StationCache.Snapshot? {
            OfflineStations.load(fuel: settings.fuel, manager: manager, settings: settings, cache: cache)
        }

        settings.fuel = .e5
        XCTAssertNil(load())
        settings.fuel = .b7
        XCTAssertNotNil(load(), "No known position")
        settings.saveLocation(latitude: 41, longitude: -3, at: now)
        XCTAssertNil(load(), "Distant saved position")
        settings.saveLocation(latitude: 41, longitude: -3, at: now.addingTimeInterval(-3 * 3600))
        XCTAssertNil(load(), "Distant saved position from 3 hours ago")
        settings.saveLocation(latitude: 41, longitude: -3, at: now)
        manager.cachedFix = CLLocation(latitude: 40, longitude: -3)
        XCTAssertNotNil(load(), "Current fix takes precedence")
        settings.saveLocation(latitude: 40, longitude: -3, at: now)
        manager.cachedFix = CLLocation(latitude: 41, longitude: -3)
        XCTAssertNil(load(), "Distant current fix")
        manager.cachedFix = nil
        XCTAssertNotNil(load(), "Nearby saved position")
        manager.status = .denied
        XCTAssertNil(load(), "Permission was revoked")
    }

    @MainActor
    func testFuelSwitchReplacesPendingPrefetchAtSamePosition() async throws {
        let (settings, cache) = try isolatedStorage()
        let manager = FakeLocationManager()
        manager.status = .authorizedWhenInUse
        let fix = CLLocation(latitude: 40, longitude: -3)
        var response: CheckedContinuation<[Station], Never>?
        let prefetcher = NearbyPrefetcher(settings: settings, cache: { cache }) { _, _, fuel in
            if fuel == .b7 { return await withCheckedContinuation { response = $0 } }
            return []
        }

        settings.fuel = .b7
        prefetcher.positionDelivered(fix, manager: manager)
        let first = try XCTUnwrap(prefetcher.inFlight)
        guard try await waitFor("B7 fetch", { response != nil }) else { return }
        let pending = try XCTUnwrap(response)
        settings.fuel = .e5
        prefetcher.positionDelivered(fix, manager: manager)
        XCTAssertTrue(first.isCancelled)
        // Release the old response last, even if the fetch ignored cancellation.
        if let replacement = prefetcher.inFlight, replacement != first {
            await replacement.value
        }
        pending.resume(returning: [])
        await first.value
        XCTAssertEqual(cache.load()?.fuel, .e5)
    }

    @MainActor
    func testRevocationDuringPrefetchClearsPositionAndDiscardsLateResults() async throws {
        let (settings, cache) = try isolatedStorage()

        var response: CheckedContinuation<[Station], Never>?
        let prefetcher = NearbyPrefetcher(settings: settings, cache: { cache }) { _, _, _ in
            await withCheckedContinuation { response = $0 }
        }
        let manager = FakeLocationManager()
        let bridge = GeolocationBridge(manager: manager, prefetcher: prefetcher)
        guard await loadPage("navigator.geolocation.getCurrentPosition(function () {});",
                             handler: bridge) != nil else { return }
        guard try await waitFor("permission request", { manager.calls.contains("ask") }) else { return }
        let fix = CLLocation(latitude: 41, longitude: -4)
        bridge.locationManager(manager, didUpdateLocations: [fix])
        XCTAssertNil(settings.lastLocation())

        manager.status = .authorizedWhenInUse
        bridge.locationManagerDidChangeAuthorization(manager)
        bridge.locationManager(manager, didUpdateLocations: [fix])
        let task = try XCTUnwrap(prefetcher.inFlight)
        guard try await waitFor("station fetch", { response != nil }) else { return }
        let pending = try XCTUnwrap(response)
        XCTAssertNotNil(settings.lastLocation())
        // A snapshot from an earlier fetch, which the revocation must remove.
        try cache.save(.init(savedAt: Date(), fuel: settings.fuel, latitude: 40, longitude: -3, stations: []))
        XCTAssertNotNil(cache.load())

        manager.status = .denied
        bridge.locationManagerDidChangeAuthorization(manager)
        XCTAssertTrue(task.isCancelled)
        XCTAssertNil(settings.lastLocation())
        XCTAssertNil(cache.load())

        // The fetch succeeds despite cancellation. A late fix has no request even after a new grant.
        pending.resume(returning: [])
        await task.value
        manager.status = .authorizedWhenInUse
        bridge.locationManager(manager, didUpdateLocations: [fix])
        XCTAssertNil(prefetcher.inFlight)
        XCTAssertNil(settings.lastLocation())
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.fileURL.path))
    }

    /// "Ask Next Time" or the end of an "Allow Once" grant reads as not determined: that is a
    /// revocation too, so the offline screen and widget stop showing the old position.
    @MainActor
    func testPermissionFallingBackToNotDeterminedClearsSavedData() throws {
        let (settings, cache) = try isolatedStorage()
        let prefetcher = NearbyPrefetcher(settings: settings, cache: { cache }) { _, _, _ in [] }
        let manager = FakeLocationManager()
        let bridge = GeolocationBridge(manager: manager, prefetcher: prefetcher)
        settings.saveLocation(latitude: 40, longitude: -3, at: Date())
        try cache.save(.init(savedAt: Date(), fuel: settings.fuel, latitude: 40, longitude: -3, stations: []))
        XCTAssertNotNil(settings.lastLocation())

        manager.status = .notDetermined
        bridge.locationManagerDidChangeAuthorization(manager)
        XCTAssertNil(settings.lastLocation())
        XCTAssertNil(cache.load())
    }

    @MainActor
    func testPrefetchRechecksPermissionBeforeAuthorizationCallbackArrives() async throws {
        let (settings, cache) = try isolatedStorage()
        let manager = FakeLocationManager()
        manager.status = .authorizedAlways
        let prefetcher = NearbyPrefetcher(settings: settings, cache: { cache }) { _, _, _ in
            manager.status = .restricted
            return []
        }
        prefetcher.positionDelivered(CLLocation(latitude: 40, longitude: -3), manager: manager)
        let task = try XCTUnwrap(prefetcher.inFlight)
        await task.value
        XCTAssertEqual(manager.status, .restricted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.fileURL.path))
    }

    /// A one-shot with a timeout must fail with TIMEOUT (3) when no position ever arrives,
    /// so the locate button stops spinning.
    @MainActor
    func testOneShotTimesOutWhenNoFixArrives() async throws {
        let manager = FakeLocationManager()
        manager.status = .authorizedWhenInUse
        let bridge = GeolocationBridge(manager: manager)
        guard let webView = await loadPage("""
            navigator.geolocation.getCurrentPosition(
              function () { window.result = "position"; },
              function (e) { window.result = e.code; },
              { timeout: 200, maximumAge: 60000 });
            """, handler: bridge) else { return }
        guard let result = try await waitForResult(webView) else { return }
        XCTAssertEqual(result as? Int, 3)
    }

    /// The page sends its options to the native side, which owns the timeout.
    @MainActor
    func testOneShotSendsItsOptions() async throws {
        let handler = SilentHandler()
        guard await loadPage("""
            navigator.geolocation.getCurrentPosition(function () {}, function () {}, { timeout: 200, maximumAge: 60000 });
            """, handler: handler) != nil else { return }
        guard try await waitFor("one-shot options", { !handler.bodies.isEmpty }) else { return }
        XCTAssertEqual((handler.bodies.first?["maximumAge"] as? NSNumber)?.doubleValue, 60000)
        XCTAssertEqual((handler.bodies.first?["timeout"] as? NSNumber)?.doubleValue, 200)
    }

    /// The time spent on the permission prompt must not count against the page's timeout:
    /// the web API starts the timer only once permission is granted.
    @MainActor
    func testTimeoutStartsOnlyAfterPermissionIsGranted() async throws {
        let manager = FakeLocationManager()
        let bridge = GeolocationBridge(manager: manager)
        guard let webView = await loadPage("""
            navigator.geolocation.getCurrentPosition(
              function () { window.result = "position"; },
              function (e) { window.result = e.code; },
              { timeout: 200 });
            """, handler: bridge) else { return }
        guard try await waitFor("the permission request", { manager.calls.contains("ask") }) else { return }
        XCTAssertFalse(manager.calls.contains("request"))
        // The person is still on the prompt, well past the 200 ms timeout.
        try await assertNoResultForOneSecond(webView)

        manager.status = .authorizedWhenInUse
        bridge.locationManagerDidChangeAuthorization(manager)
        XCTAssertEqual(manager.calls.last, "request")
        guard let afterGrant = try await waitForResult(webView) else { return }
        XCTAssertEqual(afterGrant as? Int, 3)
    }

    /// requestLocation and startUpdatingLocation cancel each other, so with a watch running a
    /// one-shot restarts the updates instead of calling requestLocation.
    @MainActor
    func testOneShotDuringWatchRestartsUpdates() async throws {
        let manager = FakeLocationManager()
        manager.status = .authorizedWhenInUse
        let bridge = GeolocationBridge(manager: manager)
        guard await loadPage("""
            navigator.geolocation.watchPosition(function () {}, function () {});
            navigator.geolocation.getCurrentPosition(function () {}, function () {});
            """, handler: bridge) != nil else { return }
        guard try await waitFor("the watch restart", { manager.calls.count >= 3 }) else { return }
        XCTAssertEqual(Array(manager.calls.suffix(2)), ["stop", "start"])
        XCTAssertFalse(manager.calls.contains("request"))
    }

    /// With no watch, a one-shot asks CoreLocation for a single fix.
    @MainActor
    func testOneShotWithoutWatchRequestsOneFix() async throws {
        let manager = FakeLocationManager()
        manager.status = .authorizedWhenInUse
        let bridge = GeolocationBridge(manager: manager)
        guard await loadPage("""
            navigator.geolocation.getCurrentPosition(function () {}, function () {});
            """, handler: bridge) != nil else { return }
        guard try await waitFor("a location request", { !manager.calls.isEmpty }) else { return }
        XCTAssertEqual(manager.calls, ["request"])
    }

    /// When the last watch ends while a one-shot still waits, the one-shot gets its own request.
    @MainActor
    func testClearingTheWatchKeepsAPendingOneShotAlive() async throws {
        let manager = FakeLocationManager()
        manager.status = .authorizedWhenInUse
        let bridge = GeolocationBridge(manager: manager)
        guard await loadPage("""
            var id = navigator.geolocation.watchPosition(function () {}, function () {});
            navigator.geolocation.getCurrentPosition(function () {}, function () {});
            navigator.geolocation.clearWatch(id);
            """, handler: bridge) != nil else { return }
        guard try await waitFor("the pending one-shot request", { manager.calls.last == "request" }) else { return }
        XCTAssertEqual(Array(manager.calls.suffix(2)), ["stop", "request"])
    }

    /// Without a timeout the call keeps waiting, as the web API says.
    @MainActor
    func testOneShotWithoutTimeoutKeepsWaiting() async throws {
        let handler = SilentHandler()
        guard let webView = await loadPage("""
            navigator.geolocation.getCurrentPosition(
              function () { window.result = "position"; },
              function (e) { window.result = e.code; });
            """, handler: handler) else { return }
        guard try await waitFor("the one-shot message", { !handler.bodies.isEmpty }) else { return }
        try await assertNoResultForOneSecond(webView)
        XCTAssertEqual(handler.bodies.first?["op"] as? String, "get")
        XCTAssertEqual((handler.bodies.first?["maximumAge"] as? NSNumber)?.doubleValue, 0)
        XCTAssertTrue(handler.bodies.first?["timeout"] is NSNull)
    }

    func testRecentFixesRespectNearbyAccuracyAuthorizationAndPageAge() {
        let now = Date()
        func fix(_ accuracy: Double, age: TimeInterval = 0) -> CLLocation {
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: 40, longitude: -3), altitude: 0,
                       horizontalAccuracy: accuracy, verticalAccuracy: -1, timestamp: now.addingTimeInterval(-age))
        }
        for location in [fix(-1), fix(10, age: 900), fix(10, age: -60)] {
            XCTAssertNil(OneShotLocator.recent(location, accuracyAuthorization: .fullAccuracy, now: now))
            XCTAssertNil(OneShotLocator.recent(location, accuracyAuthorization: .reducedAccuracy, now: now))
            XCTAssertFalse(GeolocationBridge.cachedFixUsable(location: location, maximumAgeMs: 960_000, now: now))
        }
        for location in [fix(0), fix(100, age: 899), fix(500), fix(5_000)] {
            XCTAssertNotNil(OneShotLocator.recent(location, accuracyAuthorization: .fullAccuracy, now: now))
            XCTAssertNotNil(CarPlayLocator.recent(location, accuracyAuthorization: .fullAccuracy, now: now))
        }
        XCTAssertNil(OneShotLocator.recent(fix(5_001), accuracyAuthorization: .fullAccuracy, now: now))
        for location in [fix(500), fix(5_000), fix(8_000)] {
            XCTAssertNotNil(OneShotLocator.recent(location, accuracyAuthorization: .reducedAccuracy, now: now))
            XCTAssertTrue(GeolocationBridge.cachedFixUsable(location: location, maximumAgeMs: 60_000, now: now))
        }
    }

    @MainActor
    func testCallbacksRespectEachRequestsAgeAndAccuracy() async throws {
        let manager = FakeLocationManager()
        manager.status = .authorizedWhenInUse
        let suite = "test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SharedSettings(defaults: defaults)
        let prefetcher = NearbyPrefetcher(settings: settings, cache: { nil })
        let bridge = GeolocationBridge(manager: manager, prefetcher: prefetcher)
        guard let webView = await loadPage("""
            var values = [];
            function record(p) {
              values.push(p.coords.accuracy);
              if (values.length === 2) window.result = values.join(",");
            }
            navigator.geolocation.getCurrentPosition(record, null, {timeout: 10000, maximumAge: 60000});
            navigator.geolocation.getCurrentPosition(record, null, {maximumAge: 0});
            """, handler: bridge) else { return }
        guard try await waitFor("both location requests", { manager.calls.count >= 2 }) else { return }
        func send(_ latitude: Double, accuracy: Double, age: TimeInterval) {
            let fix = CLLocation(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: -3), altitude: 0,
                                 horizontalAccuracy: accuracy, verticalAccuracy: -1,
                                 timestamp: Date().addingTimeInterval(-age))
            bridge.locationManager(manager, didUpdateLocations: [fix])
        }
        send(1, accuracy: -1, age: 0)
        send(3, accuracy: 10, age: 120)
        XCTAssertNil(settings.lastLocation())
        send(4, accuracy: 500, age: 30)
        XCTAssertEqual(settings.lastLocation()?.latitude, 4)
        XCTAssertLessThan(defaults.double(forKey: SharedSettings.locationDateKey), Date().timeIntervalSince1970 - 25)
        send(5, accuracy: 5_000, age: 0)
        guard let result = try await waitForResult(webView) else { return }
        XCTAssertEqual(result as? String, "500,5000")

        _ = try await webView.evaluateJavaScript("""
            window.result = null;
            values = [];
            navigator.geolocation.watchPosition(record);
            """)
        guard try await waitFor("watch updates", { manager.calls.contains("start") }) else { return }
        send(6, accuracy: -1, age: 0)
        send(7, accuracy: 500, age: 0)
        send(8, accuracy: 5_000, age: 0)
        guard let watched = try await waitForResult(webView) else { return }
        XCTAssertEqual(watched as? String, "500,5000")
    }

    @MainActor
    func testReducedAccuracyAnswersPendingOneShotsWithAFiveMinuteOldFix() async throws {
        let manager = FakeLocationManager()
        manager.status = .authorizedWhenInUse
        manager.accuracy = .reducedAccuracy
        let (settings, _) = try isolatedStorage()
        let prefetcher = NearbyPrefetcher(settings: settings, cache: { nil })
        let bridge = GeolocationBridge(manager: manager, prefetcher: prefetcher)
        guard let webView = await loadPage("""
            var values = [];
            function record(p) {
              values.push(p.coords.latitude);
              if (values.length === 2) window.result = values.join(",");
            }
            navigator.geolocation.getCurrentPosition(record, null, {maximumAge: 60000});
            navigator.geolocation.getCurrentPosition(record, null, {maximumAge: 0});
            """, handler: bridge) else { return }
        guard try await waitFor("both location requests", { manager.calls.count >= 2 }) else { return }
        let fix = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 4, longitude: -3), altitude: 0,
                             horizontalAccuracy: 8_000, verticalAccuracy: -1,
                             timestamp: Date().addingTimeInterval(-300))
        bridge.locationManager(manager, didUpdateLocations: [fix])
        guard let result = try await waitForResult(webView) else { return }
        XCTAssertEqual(result as? String, "4,4")
    }

    @MainActor
    func testCachedOneShotRestoresSavedPositionAfterPermissionRenewal() async throws {
        let (settings, _) = try isolatedStorage()
        let manager = FakeLocationManager()
        let prefetcher = NearbyPrefetcher(settings: settings, cache: { nil })
        let bridge = GeolocationBridge(manager: manager, prefetcher: prefetcher)
        settings.saveLocation(latitude: 41, longitude: -4)
        bridge.locationManagerDidChangeAuthorization(manager)
        XCTAssertNil(settings.savedLocation())

        guard let webView = await loadPage("""
            navigator.geolocation.getCurrentPosition(
              function (p) { window.result = p.coords.latitude; },
              function () { window.result = "error"; },
              { maximumAge: 60000 });
            """, handler: bridge) else { return }
        guard try await waitFor("the permission request", { manager.calls.contains("ask") }) else { return }
        manager.cachedFix = CLLocation(latitude: 40, longitude: -3)
        manager.status = .authorizedWhenInUse
        bridge.locationManagerDidChangeAuthorization(manager)

        let result = try await waitForResult(webView)
        XCTAssertEqual(result as? Double, 40)
        XCTAssertFalse(manager.calls.contains("request"))
        let saved = try XCTUnwrap(settings.lastLocation())
        XCTAssertEqual(saved.latitude, 40)
        XCTAssertEqual(saved.longitude, -3)
    }

    func testCachedFixWithinMaximumAgeIsUsable() {
        let now = Date()
        let fix = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 40.4, longitude: -3.7), altitude: 0,
                             horizontalAccuracy: 10, verticalAccuracy: -1, timestamp: now.addingTimeInterval(-30))
        XCTAssertTrue(GeolocationBridge.cachedFixUsable(location: fix, maximumAgeMs: 60_000, now: now))
        XCTAssertFalse(GeolocationBridge.cachedFixUsable(location: fix, maximumAgeMs: 10_000, now: now))
        XCTAssertFalse(GeolocationBridge.cachedFixUsable(location: fix, maximumAgeMs: 0, now: now))
    }

    func testCachedFixWithoutValidAccuracyIsNotUsable() {
        let now = Date()
        let fix = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 40.4, longitude: -3.7), altitude: 0,
                             horizontalAccuracy: -1, verticalAccuracy: -1, timestamp: now)
        XCTAssertFalse(GeolocationBridge.cachedFixUsable(location: fix, maximumAgeMs: 60_000, now: now))
    }
}

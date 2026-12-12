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

    /// Stands in for CoreLocation: a chosen permission state, no fixes, and a log of the calls.
    private final class FakeLocationManager: CLLocationManager {
        var status: CLAuthorizationStatus = .notDetermined
        var calls: [String] = []
        override var authorizationStatus: CLAuthorizationStatus { status }
        override var location: CLLocation? { nil }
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

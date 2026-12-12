import XCTest

final class StationStringsTests: XCTestCase {
    // Read the source tables directly so a missing translation cannot fall back to English.
    private func strings(_ target: String, _ table: String, _ language: String) throws -> [String: String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("\(target)/Resources/\(language).lproj/\(table).strings")
        return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String], url.path)
    }

    func testStationTablesHaveTheSameKeysInEnglishAndSpanish() throws {
        for (target, table) in [("Pumperly", "AppShortcuts"), ("Pumperly", "CarPlay"),
                                ("Shared", "Localizable"), ("PumperlyWatch/Common", "Watch")] {
            let english = try strings(target, table, "en")
            let spanish = try strings(target, table, "es")
            XCTAssertFalse(english.isEmpty, table)
            XCTAssertEqual(Set(english.keys), Set(spanish.keys), table)
        }
    }

    func testSpanishShortcutAndStationMessagesWorkForAnySavedFuel() throws {
        let shortcuts = try strings("Pumperly", "AppShortcuts", "es")
        let phrase = try XCTUnwrap(shortcuts["Cheapest fuel nearby in ${applicationName}"])
        XCTAssertTrue(phrase.lowercased().contains("combustible"), phrase)

        let widget = try strings("Shared", "Localizable", "es")
        let watch = try strings("PumperlyWatch/Common", "Watch", "es")
        let carPlay = try strings("Pumperly", "CarPlay", "es")
        for (table, keys) in [
            (widget, ["widget.description", "widget.needsLocation", "widget.empty"]),
            (watch, ["watch.loading", "watch.needsLocation", "watch.empty", "watch.widget.description"]),
            (carPlay, ["carplay.loading", "carplay.needsLocation.message", "carplay.empty.title", "carplay.empty.message"])
        ] {
            for key in keys {
                let text = try XCTUnwrap(table[key], key)
                XCTAssertFalse(text.lowercased().contains("gasolinera"), key)
            }
        }
    }

    func testWidgetDescriptionsExplainThatChargersAreRankedByDistance() throws {
        for (target, table, key) in [("Shared", "Localizable", "widget.description"),
                                    ("PumperlyWatch/Common", "Watch", "watch.widget.description")] {
            let english = try XCTUnwrap(strings(target, table, "en")[key])
            let spanish = try XCTUnwrap(strings(target, table, "es")[key])
            XCTAssertTrue(english.contains("nearest EV charger"), english)
            XCTAssertTrue(spanish.contains("carga más cercano"), spanish)
        }
    }
}

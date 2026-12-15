import Foundation
import XCTest
@testable import mtsk

final class DiagnosticExportTests: XCTestCase {
    @MainActor
    func testPreviewKeepsEarlierLaunchAndFreezesExport() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let previous = ["timestamp": "2026-01-01T00:00:00Z", "launch": "previous", "category": "diagnostic",
                        "message": "main thread stalled"]
        var line = try JSONSerialization.data(withJSONObject: previous)
        line.append(0x0A)
        AppLogger.appendLine(line, to: directory)
        let logger = AppLogger(persistentDirectory: directory)
        logger.log("search detail requested", category: .search)
        logger.log("excluded", category: .reader)
        let preview = logger.buildExportPreview()
        XCTAssertEqual(preview.totalCount, 3)
        logger.log("arrived after preview", category: .search)
        let url = try await logger.exportDiagnosticLog(preview: preview, excludingCategories: [.reader])
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let logs = try XCTUnwrap(payload["logs"] as? [[String: String]])
        XCTAssertEqual(logs.compactMap { $0["message"] }, ["main thread stalled", "search detail requested"])
        XCTAssertEqual(logs.first?["launch"], "previous")
        let app = try XCTUnwrap(payload["app"] as? [String: String])
        XCTAssertFalse(try XCTUnwrap(app["launch"]).isEmpty)
        XCTAssertEqual(logs.last?["launch"], app["launch"])
        XCTAssertNil(payload["latestReplay"])
        XCTAssertNil(payload["systemDiagnostics"])
    }

    @MainActor
    func testSensitiveValuesAreRedactedBeforePersistenceAndExcludedByDefault() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let logger = AppLogger(persistentDirectory: directory)
        logger.log("GET https://example.invalid/path?sig=fixture-private", category: .network)
        logger.logRuntime("Cookie: session=fixture-private", category: "network")
        logger.log("ready", category: .diagnostic)
        let preview = logger.buildExportPreview()
        XCTAssertEqual(preview.sensitiveCount, 2)
        let raw = try String(contentsOf: directory.appendingPathComponent(AppLogger.activeShardName), encoding: .utf8)
        XCTAssertFalse(raw.contains("fixture-private"))
        let filtered = try await logger.exportDiagnosticLog(preview: preview)
        let full = try await logger.exportDiagnosticLog(preview: preview, excludingSensitive: false)
        XCTAssertNotEqual(filtered, full)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: filtered)) as? [String: Any])
        let logs = try XCTUnwrap(payload["logs"] as? [[String: String]])
        XCTAssertEqual(logs.compactMap { $0["message"] }, ["ready"])
        XCTAssertFalse(try String(contentsOf: full, encoding: .utf8).contains("fixture-private"))
    }

    func testReplayRedactsNestedPrivateFields() throws {
        let report = ["items": [["Authorization": "fixture-private", "url": "https://example.invalid/?a=fixture-private", "status": "ok"]]]
        let result = try XCTUnwrap(AppLogger.redactedJSON(report) as? [String: [[String: String]]])
        XCTAssertEqual(result["items"]?.first?["Authorization"], "<redacted>")
        XCTAssertEqual(result["items"]?.first?["url"], "<redacted>")
        XCTAssertEqual(result["items"]?.first?["status"], "ok")
    }
}

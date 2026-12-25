import Foundation
import SQLite3
import XCTest
@testable import mtsk

private final class DatabaseStartupTraceRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var captured: [String] = []

    func append(_ line: String) {
        lock.lock()
        captured.append(line)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return captured
    }
}

final class DatabaseStartupTests: XCTestCase {
    private func makeDatabase(filename: String = "database-startup-\(UUID().uuidString).sqlite") throws -> (Database, URL) {
        let directory = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        let url = directory.appendingPathComponent(filename)
        addTeardownBlock {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(filename + suffix))
            }
        }
        return (Database(filename: filename), url)
    }

    func testStartupEnablesForeignKeysWALAndFiveSecondBusyTimeout() async throws {
        let (database, _) = try makeDatabase()

        let foreignKeys = try await database.query("PRAGMA foreign_keys;")
        XCTAssertEqual(foreignKeys.first?.integer("foreign_keys"), 1)
        let journalMode = try await database.query("PRAGMA journal_mode;")
        XCTAssertEqual(journalMode.first?.string("journal_mode").lowercased(), "wal")
        let busyTimeout = try await database.query("PRAGMA busy_timeout;")
        XCTAssertEqual(busyTimeout.first?.integer("timeout"), 5_000)
    }

    func testFailedTransactionRollsBackEarlierStatements() async throws {
        let (database, _) = try makeDatabase()

        do {
            try await database.executeTransaction([
                SQLiteStatement("CREATE TABLE rollback_probe (value INTEGER NOT NULL);"),
                SQLiteStatement("INSERT INTO rollback_probe (value) VALUES (7);"),
                SQLiteStatement("INSERT INTO missing_table (value) VALUES (8);")
            ])
            XCTFail("A transaction containing invalid SQL must fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("no such table"))
        }

        let tables = try await database.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'rollback_probe';")
        XCTAssertTrue(tables.isEmpty, "The successful statements before the failure must be rolled back")
    }

    func testNonSQLiteFileFailsClosedAndIsNotOverwritten() async throws {
        let filename = "database-corrupt-\(UUID().uuidString).sqlite"
        let directory = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        let url = directory.appendingPathComponent(filename)
        addTeardownBlock {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(filename + suffix))
            }
        }
        let original = Data("not a sqlite database; preserve these bytes".utf8)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try original.write(to: url)
        let database = Database(filename: filename)

        do {
            _ = try await database.query("SELECT 1;")
            XCTFail("A non-SQLite file must make database initialization unavailable")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("database setup failed"))
        }
        XCTAssertEqual(try Data(contentsOf: url), original, "Startup must not replace or truncate an unrecognized file")
    }

    func testReopeningDatabaseKeepsMigrationsIdempotent() async throws {
        let filename = "database-migrations-\(UUID().uuidString).sqlite"
        let (first, _) = try makeDatabase(filename: filename)
        let firstRows = try await first.query("SELECT COUNT(*) AS count FROM schema_migrations;")
        let firstCount = firstRows.first?.integer("count")

        let second = Database(filename: filename)
        let secondRows = try await second.query("SELECT COUNT(*) AS count FROM schema_migrations;")
        XCTAssertEqual(secondRows.first?.integer("count"), firstCount)
    }

    /// Characterization fixture for P1 startup tracing: exercise both a fresh
    /// named database and a reopen without asserting a machine-dependent time.
    /// The production `Database.init` emits begin/end PerfTrace rows; this test
    /// only proves that the traced path remains usable and migration-idempotent.
    func testFreshAndReopenedDatabaseRemainUsableForStartupCharacterization() async throws {
        let filename = "temporary-startup-characterization-\(UUID().uuidString).sqlite"
        let (fresh, _) = try makeDatabase(filename: filename)
        let freshSchema = try await fresh.query("SELECT COUNT(*) AS count FROM schema_migrations;")
        XCTAssertGreaterThan(freshSchema.first?.integer("count") ?? 0, 0)
        let freshTables = try await fresh.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'sources';")
        XCTAssertEqual(freshTables.count, 1)

        let reopened = Database(filename: filename)
        let reopenedSchema = try await reopened.query("SELECT COUNT(*) AS count FROM schema_migrations;")
        XCTAssertEqual(reopenedSchema.first?.integer("count"), freshSchema.first?.integer("count"))
        let reopenedTables = try await reopened.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'sources';")
        XCTAssertEqual(reopenedTables.count, 1)
    }

    /// Large-database reopen characterization. The event is emitted by the real
    /// synchronous Database initializer; there is intentionally no wall-clock
    /// threshold because CI machine speed is not a product contract.
    func testLargeSourceDatabaseReopenEmitsStartupDurationTrace() async throws {
        let filename = "large-startup-\(UUID().uuidString).sqlite"
        do {
            let (seeded, _) = try makeDatabase(filename: filename)
            try await seeded.execute("""
                WITH RECURSIVE numbers(value) AS (
                    SELECT 1
                    UNION ALL SELECT value + 1 FROM numbers WHERE value < 10000
                )
                INSERT INTO sources (
                    id, alias, book_source_url, source_group, source_name, source_url,
                    enable, weight, raw_json, normalized_json, created_at, updated_at
                )
                SELECT
                    'large-' || value,
                    'large-' || value,
                    'https://large-' || value || '.example',
                    'P1 fixture',
                    'Large source ' || value,
                    'https://large-' || value || '.example',
                    1, 0,
                    '{"bookSourceName":"Large source","bookSourceUrl":"https://fixture.invalid"}',
                    '{}', 1700000000, 1700000000
                FROM numbers;
                """)
            let seededCount = try await seeded.query("SELECT COUNT(*) AS count FROM sources;")
            XCTAssertEqual(seededCount.first?.integer("count"), 10_000)
        }

        let recorder = DatabaseStartupTraceRecorder()
        PerfTrace.install { recorder.append($0) }
        defer { PerfTrace.install { _ in } }

        let reopened = Database(filename: filename)
        let reopenedCount = try await reopened.query("SELECT COUNT(*) AS count FROM sources;")
        XCTAssertEqual(reopenedCount.first?.integer("count"), 10_000)
        let events = recorder.snapshot()
        let end = try XCTUnwrap(events.first(where: {
            $0.contains("event=database.init.end")
                && $0.contains("status=success")
                && $0.contains("kind=named")
        }))
        XCTAssertTrue(end.contains("ms="), end)
        print("P1_DATABASE_LARGE_REOPEN_TRACE \(end)")
    }
}

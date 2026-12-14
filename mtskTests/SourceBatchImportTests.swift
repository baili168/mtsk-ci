import Foundation
import XCTest
@testable import mtsk

/// All downloads and storage are local test doubles. Parsing and selection use production code.
final class SourceBatchImportTests: XCTestCase {
    private actor Repository: SourceImportPreviewReading {
        private var sources: [String: StoredSource] = [:]
        private var batchSizes: [Int] = []
        private var reads = 0
        private let onFirstLookup: (@Sendable () async -> Void)?
        private let onFirstWrite: (@Sendable () async -> Void)?

        init(onFirstLookup: (@Sendable () async -> Void)? = nil,
             onFirstWrite: (@Sendable () async -> Void)? = nil) {
            self.onFirstLookup = onFirstLookup
            self.onFirstWrite = onFirstWrite
        }

        func stats() -> (batches: [Int], reads: Int, writes: Int) { (batchSizes, reads, sources.count) }

        func lookupForImportPreview(_ keys: Set<SourceImportPreviewLookup.Key>) async throws -> SourceImportPreviewLookup {
            batchSizes.append(keys.count)
            if batchSizes.count == 1 { await onFirstLookup?() }
            try Task.checkCancellation()
            var hits: [SourceImportPreviewLookup.Key: StoredSource] = [:]
            for key in keys {
                switch key {
                case .alias(let alias): hits[key] = sources[alias]
                case .url(let url): hits[key] = sources.values.first { $0.source.sourceUrl == url }
                }
            }
            return .init(keys: keys, hits: hits)
        }

        func upsert(_ source: StoredSource) async throws -> Bool {
            try Task.checkCancellation()
            let inserted = sources.updateValue(source, forKey: source.alias) == nil
            if sources.count == 1 { await onFirstWrite?() }
            return inserted
        }
        func fetchAll() async throws -> [StoredSource] { reads += 1; return Array(sources.values) }
        func fetchEnabled() async throws -> [StoredSource] { try await fetchAll() }
        func fetchEnabledForExecution() async throws -> [StoredSource] { try await fetchAll() }
        func fetchSource(alias: String) async throws -> StoredSource? { reads += 1; return sources[alias] }
        func resolveExecutionSource(alias: String) async throws -> StoredSource? { sources[alias] }
        func disableSource(_ alias: String) async throws { XCTFail("Unexpected disable") }
        func deleteSource(_ alias: String) async throws { XCTFail("Unexpected deletion") }
    }

    @MainActor private func importer(_ repository: SourceRepositoryProtocol) -> ImportSourcesUseCase {
        ImportSourcesUseCase(
            validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
            repository: repository, logger: AppLogger(), xbsDecoder: XBSDecoder(),
            // This suite checks file selection and import identity. The extractor's
            // wall clock also includes queueing and cold JavaScriptCore setup on CI.
            jsSourceExtractor: JSSourceConfigExtractor(
                runtime: JSRuntime(environment: .current, cryptoBridge: CryptoBridge()), timeout: 30
            )
        )
    }

    private static func envelope(count: Int) throws -> Data {
        var input: [String: Any] = [:]
        for i in 1...count {
            input["alias-\(i)"] = ["bookSourceName": "源\(i)", "bookSourceUrl": "https://books.example/\(i)"]
        }
        return try JSONSerialization.data(withJSONObject: ["sourceModelList": input])
    }

    @MainActor private final class Cancellation {
        var cancel: () -> Void = {}
        func trigger() { cancel() }
    }

    @MainActor func testArrayNamesWithGeneratedSuffixesNeverOverwriteInputRows() async throws {
        for names in [["甲", "甲#2", "甲"], ["甲", "甲", "甲#2"], ["甲#2", "甲", "甲"]] {
            let repository = Repository()
            let useCase = importer(repository)
            let input = names.enumerated().map { ["bookSourceName": $0.element, "bookSourceUrl": "https://collision.example/\($0.offset)"] }
            let data = try JSONSerialization.data(withJSONObject: input)
            let preview = try await useCase.previewImport(rawData: data, fileExtension: "json")
            XCTAssertEqual(preview.items.count, 3)
            XCTAssertEqual(Set(preview.items.map(\.selectionAlias)).count, 3)
            XCTAssertEqual(Set(preview.items.map(\.sourceUrl)).count, 3)
            let result = try await useCase.execute(rawData: data, fileExtension: "json",
                                                 selectedInputAliases: Set(preview.items.map(\.selectionAlias)))
            XCTAssertEqual(result.importedCount, 3)
            let saved = try await repository.fetchAll()
            XCTAssertEqual(Set(saved.map { $0.source.sourceUrl }), Set(input.map { $0["bookSourceUrl"]! }))
            XCTAssertEqual(saved.map { $0.source.sourceName }.sorted(), names.sorted())
        }
    }

    @MainActor func testTwoWindowImportsAllocateIdentityInsideTheSharedWriteGate() async throws {
        let filename = "source-atomic-\(UUID().uuidString).sqlite"
        let database = Database(filename: filename)
        let first = SQLiteSourceRepository(database: database)
        let second = SQLiteSourceRepository(database: database)
        let useCaseA = importer(first), useCaseB = importer(second)
        let gate = database.chapterCacheOperationGate
        try await gate.acquire()
        let tasks = [useCaseA, useCaseB].enumerated().map { index, useCase in
            Task { @MainActor in
                let data = Data("{\"bookSourceName\":\"相同名称\",\"bookSourceUrl\":\"https://window.example/\(index)\"}".utf8)
                return try await useCase.execute(rawData: data, fileExtension: "json")
            }
        }
        // Both windows are admitted before either is permitted to resolve an identity.
        // No timeout sleeps: the gate exposes its queue for deterministic scheduling.
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while await gate.queuedOperationCount() < 2, ProcessInfo.processInfo.systemUptime < deadline { await Task.yield() }
        let waiting = await gate.queuedOperationCount()
        await gate.release()
        XCTAssertEqual(waiting, 2, "Both window imports must reach the same gate before identity allocation")
        for task in tasks {
            let result = try await task.value
            XCTAssertEqual(result.importedCount, 1)
            XCTAssertEqual(result.failedCount, 0)
        }
        let saved = try await first.fetchAllForBackup()
        XCTAssertEqual(Set(saved.map(\.alias)), ["相同名称", "相同名称#2"])
        XCTAssertEqual(Set(saved.map { $0.source.sourceUrl }), ["https://window.example/0", "https://window.example/1"])
        // Normal reimport of the same Legado URL preserves the established local identity.
        let update = try await useCaseB.execute(rawData: Data(#"{"bookSourceName":"changed name","bookSourceUrl":"https://window.example/0"}"#.utf8), fileExtension: "json")
        XCTAssertEqual(update.updatedCount, 1)
        let updated = try await first.fetchAllForBackup()
        XCTAssertEqual(updated.count, 2)
        let beforeAlias = saved.first { $0.source.sourceUrl == "https://window.example/0" }?.alias
        XCTAssertEqual(updated.first { $0.source.sourceUrl == "https://window.example/0" }?.alias, beforeAlias)
    }

    @MainActor func testLargeDictionaryPreviewUsesBoundedDatabaseWindows() async throws {
        let repository = Repository()
        let useCase = importer(repository)
        let data = try Self.envelope(count: 512)
        let start = ProcessInfo.processInfo.systemUptime
        let preview = try await useCase.previewImport(rawData: data, fileExtension: "json")
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        print("512-source preview: \(elapsed) s")
        XCTAssertEqual(preview.items.count, 512)
        XCTAssertEqual(preview.newCount, 512)
        XCTAssertEqual(preview.items.first?.sourceName, "源1")
        let stats = await repository.stats()
        XCTAssertEqual(stats.batches, Array(repeating: 128, count: 8))
        XCTAssertEqual(stats.reads, 0, "No per-row lookup or whole-library fetch for a chunk of new sources")
        XCTAssertEqual(stats.writes, 0)
    }

    @MainActor func testPreviewCancellationDuringLookupStopsBeforeNextWindow() async throws {
        let cancellation = Cancellation()
        let repository = Repository(onFirstLookup: { await cancellation.trigger() })
        let useCase = importer(repository)
        let data = try Self.envelope(count: 256)
        let task = Task { @MainActor in try await useCase.previewImport(decodedJSON: data) }
        cancellation.cancel = { task.cancel() }
        defer { cancellation.cancel = {} }
        do {
            _ = try await task.value
            XCTFail("Cancelled preview must not publish partial results")
        } catch is CancellationError {}
        let stats = await repository.stats()
        XCTAssertEqual(stats.batches.count, 1)
        XCTAssertEqual(stats.reads, 0)
        XCTAssertEqual(stats.writes, 0)
    }

    @MainActor func testCancellationAfterFirstUpsertDoesNotSplitAConfirmedDocument() async throws {
        let cancellation = Cancellation()
        let repository = Repository(onFirstWrite: { await cancellation.trigger() })
        let useCase = importer(repository)
        let data = try Self.envelope(count: 6)
        let selected: Set<String> = ["alias-1", "alias-4", "alias-6"]
        let task = Task { @MainActor in
            try await useCase.execute(rawData: data, fileExtension: "json", selectedInputAliases: selected)
        }
        cancellation.cancel = { task.cancel() }
        defer { cancellation.cancel = {} }
        let report = try await task.value
        XCTAssertTrue(task.isCancelled)
        XCTAssertEqual(report.importedCount, 3)
        XCTAssertEqual(report.failedCount, 0)
        let stored = try await repository.fetchAll()
        XCTAssertEqual(Set(stored.map(\.alias)), selected)
    }

    @MainActor func testSQLitePreviewFindsExistingURLAndAliasWithoutChangingStoredSource() async throws {
        let filename = "source-preview-\(UUID().uuidString).sqlite"
        let directory = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        defer {
            for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(at: directory.appendingPathComponent(filename + suffix)) }
        }
        let repository = SQLiteSourceRepository(database: Database(filename: filename))
        let useCase = importer(repository)
        let data = try Self.envelope(count: 3)
        _ = try await useCase.execute(rawData: data, fileExtension: "json", selectedInputAliases: ["alias-2"])
        let lookup = try await repository.lookupForImportPreview([.url("https://books.example/2"), .alias("alias-2"), .alias("alias-3")])
        XCTAssertEqual(lookup.hits[.url("https://books.example/2")]?.alias, "alias-2")
        XCTAssertEqual(lookup.hits[.alias("alias-2")]?.alias, "alias-2")
        XCTAssertNil(lookup.hits[.alias("alias-3")])
        let preview = try await useCase.previewImport(decodedJSON: data)
        XCTAssertEqual(preview.items.filter { $0.status == .unchanged }.map(\.alias), ["alias-2"])
        XCTAssertEqual(preview.newCount, 2)
        let stored = try await repository.fetchAll()
        XCTAssertEqual(stored.map(\.alias), ["alias-2"])
    }

    private static func response(_ url: URL, _ code: Int = 200) throws -> HTTPURLResponse {
        try XCTUnwrap(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
    }

    private static func source(_ index: Int) -> Data {
        Data("{\"bookSourceName\":\"同名\",\"bookSourceUrl\":\"https://books.example/\(index)\"}".utf8)
    }

    func testQRLinksAreOnlyParsedAndKeepURLQueryParameters() {
        let first = "https://www.yckceo.com/yuedu/shuyuan/json/id/7895.json"
        let second = "https://www.yckceo.com/yuedu/shuyuan/json/id/8165.json"
        XCTAssertEqual(SourceQRLinks.parse("\(first)\r\n\(second)"), [first, second])
        XCTAssertEqual(SourceQRLinks.parse("legado://import/bookSource?src=https%3A%2F%2Fexample.org%2Fa%3Fx%3D1%26y%3D2"), ["https://example.org/a?x=1&y=2"])
        XCTAssertTrue(SourceQRLinks.parse("file:///tmp/test\nhello\nmtsk://search?q=abc").isEmpty)
    }

    @MainActor func testFiveURLsSelectThreeWithSameNameAndNoSecondDownload() async throws {
        let repository = Repository()
        let useCase = importer(repository)
        var downloads: [String] = []
        var progress: [String] = []
        let input = (1...5).map { "https://list.example/\($0)" }.joined(separator: "\r\n")
        let batch = try await SourceBatchImport.prepare(input, using: useCase, download: { url in
            downloads.append(url.lastPathComponent)
            let index = try XCTUnwrap(Int(url.lastPathComponent))
            return (Self.source(index), try Self.response(url))
        }, progress: { progress.append($0) })
        let items = batch.preview.items
        let before = try await repository.fetchAll()
        XCTAssertTrue(before.isEmpty)
        XCTAssertTrue(batch.warnings.isEmpty)
        XCTAssertEqual(progress.count, 5)
        XCTAssertEqual(items.count, 5)
        XCTAssertEqual(Set(items.map(\.id)).count, 5)
        XCTAssertEqual(Set(items.map(\.selectionAlias)).count, 5)
        let keep = Set(["https://books.example/1", "https://books.example/3", "https://books.example/5"])
        let selected = Set(items.filter { keep.contains($0.sourceUrl) }.map(\.selectionAlias))
        let result = try await batch.confirm(selected, using: useCase)
        XCTAssertEqual(result.importedCount, 3)
        XCTAssertEqual(result.failedCount, 0)
        let stored = try await repository.fetchAll()
        XCTAssertEqual(Set(stored.map { $0.source.sourceUrl }), keep)
        XCTAssertEqual(Set(stored.map(\.alias)), ["同名", "同名#2", "同名#3"])
        XCTAssertEqual(downloads, ["1", "2", "3", "4", "5"])
    }

    @MainActor func testFiveRowsAcrossTwoListsOnlyCommitsSelectedRows() async throws {
        let repository = Repository()
        let useCase = importer(repository)
        let batch = try await SourceBatchImport.prepare("https://example.test/a.json\nhttps://example.test/b.json", using: useCase, download: { url in
            let range = url.lastPathComponent == "a.json" ? 1...3 : 4...5
            let rows = range.map { String(decoding: Self.source($0), as: UTF8.self) }
            return (Data(("[" + rows.joined(separator: ",") + "]").utf8), try Self.response(url))
        }, progress: { _ in })
        let items = batch.preview.items
        XCTAssertEqual(items.count, 5)
        XCTAssertEqual(Set(items.map(\.selectionAlias)).count, 5)
        let keep = Set(["https://books.example/2", "https://books.example/3", "https://books.example/5"])
        let keys = Set(items.filter { keep.contains($0.sourceUrl) }.map(\.selectionAlias))
        let report = try await batch.confirm(keys, using: useCase)
        let stored = try await repository.fetchAll()
        XCTAssertEqual(report.importedCount, 3)
        XCTAssertEqual(Set(stored.map { $0.source.sourceUrl }), keep)
    }

    @MainActor func testCRLFBlankLinesDuplicateLinksAndPartialFailures() async throws {
        let repository = Repository()
        let useCase = importer(repository)
        var downloads: [String] = []
        let input = ["  ", "  http://example.test/list?a=1  ", "HTTP://EXAMPLE.TEST/list?a=1#again",
                     "ftp://example.test/bad", "", "https://example.test/missing", "https://example.test/empty.json",
                     "https://example.test/offline", "http://example.test/list?a=2", "https:///no-host"].joined(separator: "\r\n")
        let batch = try await SourceBatchImport.prepare(input, using: useCase, download: { url in
            downloads.append(url.lastPathComponent)
            switch url.lastPathComponent {
            case "missing": return (Data(), try Self.response(url, 404))
            case "empty.json": return (Data("[]".utf8), try Self.response(url))
            case "offline": throw URLError(.notConnectedToInternet)
            default: return (Self.source(url.query == "a=1" ? 1 : 2), try Self.response(url))
            }
        }, progress: { _ in })
        XCTAssertEqual(downloads, ["list", "missing", "empty.json", "offline", "list"])
        XCTAssertEqual(batch.warnings.count, 5)
        for (line, warning) in zip([4, 6, 7, 8, 10], batch.warnings) {
            XCTAssertTrue(warning.hasPrefix("第 \(line) 行："), warning)
        }
        XCTAssertTrue(batch.warnings.contains { $0.contains("HTTP 404") })
        XCTAssertEqual(batch.preview.items.count, 2)
        let report = try await batch.confirm(Set(batch.preview.items.map(\.selectionAlias)), using: useCase)
        XCTAssertEqual(report.importedCount, 2)
    }

    @MainActor func testMultipleFilesMergeJSXBSAndJSONAndConfirmSubset() async throws {
        let repository = Repository()
        let useCase = importer(repository)
        let files = ["list.json", "unreadable.json", "site.JS", "site.XBS"].map { URL(fileURLWithPath: "/fixtures/" + $0) }
        let script = """
        var config = { bookSourceName: 'Script', bookSourceUrl: 'https://javascript.example' };
        function search() { return []; }
        function getChapters() { return []; }
        function getContent() { return ''; }
        """
        let xbs = XBSEncoder.encode(Data(#"{"站点":{"sourceName":"站点","sourceUrl":"https://xbs.example","searchBook":{}}}"#.utf8))
        let batch = try await SourceBatchImport.prepare(files: files, using: useCase, readFile: { file in
            switch file.lastPathComponent {
            case "list.json": return Self.source(1)
            case "site.JS": return Data(script.utf8)
            case "site.XBS": return xbs
            default: throw CocoaError(.fileReadNoSuchFile)
            }
        }, progress: { _ in })
        XCTAssertEqual(batch.warnings.count, 1, batch.warnings.joined(separator: "\n"))
        XCTAssertTrue(batch.warnings.first?.contains("第 2 个文件（unreadable.json）") == true)
        XCTAssertEqual(batch.preview.items.map(\.format), [.legado, .js, .xiangse])
        let selected = Set(batch.preview.items.filter { $0.format != .legado }.map(\.selectionAlias))
        let result = try await batch.confirm(selected, using: useCase)
        XCTAssertEqual(result.importedCount, 2)
        let stored = try await repository.fetchAll()
        XCTAssertEqual(Set(stored.map(\.alias)), ["Script", "站点"])
    }

    @MainActor func testInvalidURLsAndReplacementRulesAreNotSilentlyImported() async throws {
        let repository = Repository()
        let useCase = importer(repository)
        let invalid = try await SourceBatchImport.prepare("invalid", using: useCase, download: { _ in
            XCTFail("Invalid links must not be downloaded")
            throw URLError(.badURL)
        }, progress: { _ in })
        XCTAssertTrue(invalid.preview.items.isEmpty)
        XCTAssertTrue(invalid.warnings.first?.contains("http") == true)
        let rules = Data(#"[{"name":"test","pattern":"foo","replacement":"bar"}]"#.utf8)
        let download: SourceBatchImport.Download = { url in
            (url.lastPathComponent == "rules" ? rules : Self.source(1), try Self.response(url))
        }
        let single = try await SourceBatchImport.prepare("https://example.test/rules", using: useCase, download: download, progress: { _ in })
        XCTAssertEqual(single.preview.replacementRules?.rules.count, 1)
        let mixed = try await SourceBatchImport.prepare("https://example.test/rules\nhttps://example.test/source", using: useCase, download: download, progress: { _ in })
        XCTAssertNil(mixed.preview.replacementRules)
        XCTAssertTrue(mixed.warnings.first?.contains("第 1 行") == true)
        let stored = try await repository.fetchAll()
        XCTAssertTrue(stored.isEmpty)
        XCTAssertEqual(mixed.preview.items.count, 1)
    }
}

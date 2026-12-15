//
//  CrashDiagnosticsCollector.swift
//  mtsk
//
//  系统崩溃/卡死诊断（MetricKit）。崩溃发生后的下一次启动，系统把上次的
//  MXCrashDiagnostic / MXHangDiagnostic 交给订阅者；这里落盘成 JSON，
//  在设置中导出诊断日志时一并附带。用户不用再去系统设置里翻崩溃记录。
//

import Foundation
#if canImport(MetricKit)
import MetricKit
#endif

/// 崩溃诊断文件的落盘与读取。目录可注入，便于测试。
struct CrashReportStore {
    static let filePrefix = "crash_"
    static let fileSuffix = ".json"
    static let maxFiles = 10

    let directory: URL

    static func defaultDirectory() -> URL? {
        guard let base = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        return base.appendingPathComponent("crash_reports", isDirectory: true)
    }

    /// 存一份系统给的诊断 JSON；名字按时间排序，超出上限删最旧的。
    @discardableResult
    func save(_ data: Data, receivedAt: Date = Date(), index: Int = 0) -> URL? {
        guard !data.isEmpty else { return nil }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let stamp = DateFormatter.diagnosticFileStamp.string(from: receivedAt)
            let url = directory.appendingPathComponent(
                "\(Self.filePrefix)\(stamp)_\(String(format: "%02d", index))\(Self.fileSuffix)"
            )
            try data.write(to: url, options: .atomic)
            AppLogger.pruneFiles(
                in: directory,
                prefix: Self.filePrefix,
                suffix: Self.fileSuffix,
                keeping: Self.maxFiles
            )
            return url
        } catch {
            return nil
        }
    }

    /// 新的在前；读不出或不是 JSON 的文件跳过。
    func loadAll() -> [Any] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return []
        }
        return names
            .filter { $0.hasPrefix(Self.filePrefix) && $0.hasSuffix(Self.fileSuffix) }
            .sorted(by: >)
            .compactMap { name in
                guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
                return try? JSONSerialization.jsonObject(with: data)
            }
    }

    func count() -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(Self.filePrefix) && $0.hasSuffix(Self.fileSuffix) }.count
    }
}

#if canImport(MetricKit)
final class CrashDiagnosticsCollector: NSObject, MXMetricManagerSubscriber {
    static let shared = CrashDiagnosticsCollector()

    private let store: CrashReportStore?
    private weak var logger: AppLogger?
    private var isStarted = false

    private init(store: CrashReportStore? = CrashReportStore.defaultDirectory().map(CrashReportStore.init)) {
        self.store = store
    }

    @MainActor
    func start(logger: AppLogger) {
        guard !isStarted else { return }
        isStarted = true
        self.logger = logger
        MXMetricManager.shared.add(self)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        guard let store else { return }
        let receivedAt = Date()
        for (index, payload) in payloads.enumerated() {
            store.save(payload.jsonRepresentation(), receivedAt: receivedAt, index: index)
            let crashes = payload.crashDiagnostics ?? []
            let hangs = payload.hangDiagnostics ?? []
            guard !crashes.isEmpty || !hangs.isEmpty else { continue }
            let summary = crashes.prefix(3).map { crash -> String in
                let build = crash.metaData.applicationBuildVersion
                let type = crash.exceptionType.map { "exc=\($0)" } ?? ""
                let signal = crash.signal.map { "sig=\($0)" } ?? ""
                let reason = crash.terminationReason.map { "reason=\($0.prefix(120))" } ?? ""
                return ["build=\(build)", type, signal, reason].filter { !$0.isEmpty }.joined(separator: " ")
            }.joined(separator: "; ")
            logger?.logRuntime(
                "system diagnostics received: crashes=\(crashes.count) hangs=\(hangs.count) \(summary)",
                category: "diagnostic",
                level: crashes.isEmpty ? .warning : .error
            )
        }
    }
}
#endif

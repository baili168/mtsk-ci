//
//  JSSourceExecution.swift
//  mtsk
//
//  在后台线程执行一段同步的脚本求值，并自己负责超时与取消。
//
//  `JSRuntime.evaluateSync` / `LegadoRuleAnalyzer.evaluateLegadoJS` 不设期限，直接在调用方
//  线程上跑。JS 源的提取和每次函数调用都可能执行来路不明的脚本，所以这里统一包一层：
//  成功、超时、取消三者谁先到谁说了算，续体只恢复一次。语义同 `JSRuntime.evaluate`：
//  调用方按期返回，已开始的脚本无法被 JavaScriptCore 中断（既存边界，见契约第 7 节）。
//

import Foundation

enum JSSourceExecution {
    private static let queue = DispatchQueue(label: "mtsk.js.source.execution", attributes: .concurrent)

    static func run<T>(timeout: TimeInterval, work: @escaping () throws -> T) async throws -> T {
        let completion = Completion<T>()
        let seconds = timeout.isFinite ? min(max(timeout, 0.1), 3600) : 3.0
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                completion.install(continuation)
                queue.async(execute: SourceTrustAnchor.capturingCurrent {
                    do {
                        completion.finish(.success(try work()))
                    } catch {
                        completion.finish(.failure(error))
                    }
                })
                DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                    completion.finish(.failure(ReaderError.jsTimeout("\(seconds)s")))
                }
            }
        } onCancel: {
            completion.finish(.failure(CancellationError()))
        }
    }

    /// 取消可能早于续体安装，所以结果要能先存下来。
    private final class Completion<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        private var outcome: Result<T, Error>?
        private var finished = false

        func install(_ continuation: CheckedContinuation<T, Error>) {
            lock.lock()
            if let outcome {
                lock.unlock()
                continuation.resume(with: outcome)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }

        func finish(_ result: Result<T, Error>) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            if let continuation {
                self.continuation = nil
                lock.unlock()
                continuation.resume(with: result)
            } else {
                outcome = result
                lock.unlock()
            }
        }
    }
}

//
//  XBSJavaScriptCoreRunner.swift
//  mtsk
//
//  新内核的脚本执行：独立的 JavaScriptCore，不经过 Legado 的 `JSRuntime`（那是 `java.*` 桥）。
//
//  对应官方的 `LCJSExecute`（白皮书 §9.1）：
//  - `JSVirtualMachine` 复用池；
//  - 一次动作（一页的 parse）用同一个 `XBSJSSession`，即同一个 JSContext，1000 章的列表不必建 1000 个上下文；
//  - `params.nativeTool` 每次调用时注入（官方在 `-[LPNetWork customParserParams:]` 里无条件注入）。
//  一个会话只在一个线程上顺序使用；不同动作各取各的会话，可以并发。
//

import Foundation
import JavaScriptCore

struct XBSJavaScriptError: Error, LocalizedError, CustomStringConvertible {
    let message: String
    let jsName: String?
    let jsStack: String?
    let line: Int?
    let column: Int?
    var stage: String? = nil
    var requestHost: String? = nil
    var httpStatus: Int? = nil
    var fallbackApplied: Bool? = nil

    init(message: String) {
        self.message = message
        self.jsName = nil
        self.jsStack = nil
        self.line = nil
        self.column = nil
        self.stage = nil
        self.requestHost = nil
        self.httpStatus = nil
        self.fallbackApplied = nil
    }

    /// Extract the concrete JS failure instead of relying on JSC's generic
    /// exception description. Missing fields stay empty so a thrown string
    /// still reports its text.
    init(exception: JSValue?) {
        guard let exception, !exception.isUndefined, !exception.isNull else {
            message = "未知脚本错误"
            jsName = nil
            jsStack = nil
            line = nil
            column = nil
            requestHost = nil
            httpStatus = nil
            fallbackApplied = nil
            return
        }
        let name = Self.string(exception.objectForKeyedSubscript("name"))
        let detail = Self.string(exception.objectForKeyedSubscript("message"))
        let stack = Self.string(exception.objectForKeyedSubscript("stack"))
        let line = exception.objectForKeyedSubscript("line")?.toNumber()?.intValue
        let column = exception.objectForKeyedSubscript("column")?.toNumber()?.intValue
        let text = Self.string(exception) ?? "未知脚本错误"
        let message: String
        if let name, let detail, !detail.isEmpty {
            message = "\(name): \(detail)"
        } else if let detail, !detail.isEmpty {
            message = detail
        } else {
            message = text
        }
        self.message = message
        self.jsName = name
        self.jsStack = stack
        self.line = line
        self.column = column
        self.stage = nil
        self.requestHost = nil
        self.httpStatus = nil
        self.fallbackApplied = nil
    }

    var description: String { message }
    var errorDescription: String? { message }

    func tagged(_ stage: String) -> XBSJavaScriptError {
        var copy = self
        copy.stage = stage
        return copy
    }

    func withRequestHost(_ host: String?) -> XBSJavaScriptError {
        guard let host, !host.isEmpty else { return self }
        var copy = self
        copy.requestHost = host
        return copy
    }

    private static func string(_ value: JSValue?) -> String? {
        guard let value, !value.isUndefined, !value.isNull else { return nil }
        let text = value.toString() ?? ""
        return text.isEmpty ? nil : text
    }
}

/// 虚拟机池。官方用 `useJSVMachineCache` 控制，默认开启。
final class XBSJSEngine: @unchecked Sendable {
    static let shared = XBSJSEngine()

    private let lock = NSLock()
    private var freeMachines: [JSVirtualMachine] = []
    private let maximumPooled: Int

    init(maximumPooled: Int = 8) {
        self.maximumPooled = maximumPooled
    }

    /// 开一个会话；用完调用 `close()` 把虚拟机还回池里。
    func makeSession(nativeTool: XBSNativeTool = XBSNativeTool()) throws -> XBSJSSession {
        let machine = checkout()
        guard let context = JSContext(virtualMachine: machine) else {
            checkin(machine)
            throw XBSJavaScriptError(message: "无法创建 JSContext")
        }
        return XBSJSSession(engine: self, machine: machine, context: context, nativeTool: nativeTool)
    }

    var pooledCount: Int {
        lock.lock(); defer { lock.unlock() }
        return freeMachines.count
    }

    private func checkout() -> JSVirtualMachine {
        lock.lock()
        defer { lock.unlock() }
        return freeMachines.popLast() ?? JSVirtualMachine()
    }

    fileprivate func checkin(_ machine: JSVirtualMachine) {
        lock.lock()
        defer { lock.unlock() }
        if freeMachines.count < maximumPooled { freeMachines.append(machine) }
    }
}

/// 一次动作内的脚本上下文。每次调用重新求值脚本（重新定义 `functionName`），再调用它。
final class XBSJSSession: XBSJSRunning {
    let nativeTool: XBSNativeTool
    private weak var engine: XBSJSEngine?
    private var machine: JSVirtualMachine?
    private var context: JSContext?
    private var thrown: XBSJavaScriptError?

    fileprivate init(engine: XBSJSEngine, machine: JSVirtualMachine, context: JSContext, nativeTool: XBSNativeTool) {
        self.engine = engine
        self.machine = machine
        self.context = context
        self.nativeTool = nativeTool
        context.exceptionHandler = { [weak self] _, exception in
            self?.thrown = XBSJavaScriptError(exception: exception)
        }
    }

    deinit { close() }

    func close() {
        context = nil
        if let machine { engine?.checkin(machine) }
        machine = nil
    }

    func call(script: String, arguments: [Any], legacyFunction: String?) throws -> Any? {
        guard let context else { throw XBSJavaScriptError(message: "脚本会话已关闭") }
        if let name = legacyFunction {
            // LCJSExecute execute:script:arguments:error: 复用 VM，但每次求值都新建全局作用域。
            guard !name.isEmpty, !script.isEmpty else { throw XBSJavaScriptError(message: "function/script empty") }
            guard let isolated = JSContext(virtualMachine: context.virtualMachine) else {
                throw XBSJavaScriptError(message: "无法创建 JSContext")
            }
            var isolatedThrown: XBSJavaScriptError?
            isolated.exceptionHandler = { _, exception in
                isolatedThrown = XBSJavaScriptError(exception: exception)
            }
            isolated.evaluateScript(script)
            if let isolatedThrown { throw isolatedThrown }
            guard let function = isolated.objectForKeyedSubscript(name), !function.isUndefined, !function.isNull else {
                throw XBSJavaScriptError(message: "找不到js函数:\(name)")
            }
            let result = function.call(withArguments: withNativeTool(arguments))
            if let isolatedThrown { throw isolatedThrown }
            return result?.toObject()
        }
        thrown = nil
        context.evaluateScript(script)
        if let thrown { throw thrown }
        guard let function = context.objectForKeyedSubscript(XBSJSFunction.name),
              !function.isUndefined, !function.isNull else {
            throw XBSJavaScriptError(message: "找不到js函数:\(XBSJSFunction.name)")
        }
        let callArguments = withNativeTool(arguments)
        var value = function.call(withArguments: callArguments)
        var remainingRetries = 4
        while let currentThrown = thrown,
              remainingRetries > 0,
              let missingIdentifier = Self.extractUndeclaredNonASCIIIdentifier(from: currentThrown.message),
              context.objectForKeyedSubscript(missingIdentifier)?.isUndefined != false {
            remainingRetries -= 1
            thrown = nil
            context.setObject(missingIdentifier, forKeyedSubscript: missingIdentifier as NSString)
            value = function.call(withArguments: callArguments)
        }
        if let thrown { throw thrown }
        guard let value, !value.isUndefined, !value.isNull else { return nil }
        return value.toObject()
    }

    /// 兼容香色书源常见的未加引号中文常量（如 `${encodeURIComponent(小说)}`、`encodeURIComponent(短剧)`）：
    /// 仅当 JSC 报 `ReferenceError: Can't find variable: <非ASCII标识符>` 时将其视作同名字符串字面量。
    private static func extractUndeclaredNonASCIIIdentifier(from message: String) -> String? {
        let prefix = "ReferenceError: Can't find variable:"
        guard let range = message.range(of: prefix) else { return nil }
        let candidate = message[range.upperBound...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty,
              candidate.unicodeScalars.contains(where: { !$0.isASCII }),
              !candidate.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            return nil
        }
        return candidate
    }

    /// 第 2 个参数是 params：没有 `nativeTool` 就补上。
    private func withNativeTool(_ arguments: [Any]) -> [Any] {
        guard arguments.count >= 2, var params = arguments[1] as? [String: Any], params["nativeTool"] == nil else {
            return arguments
        }
        params["nativeTool"] = nativeTool
        var patched = arguments
        patched[1] = params
        return patched
    }
}

/// 一次性执行：每次调用开一个会话（测试与零散调用用）。动作编排里应当整页共用一个 `XBSJSSession`。
struct XBSJavaScriptCoreRunner: XBSJSRunning {
    var engine: XBSJSEngine = .shared
    /// 书源的 Cookie 要经 `XBSSourceCookieReader` 读（见 `XBSTransport`），缺省读系统共享的 Cookie。
    var nativeTool = XBSNativeTool()

    func call(script: String, arguments: [Any], legacyFunction: String?) throws -> Any? {
        let session = try engine.makeSession(nativeTool: nativeTool)
        defer { session.close() }
        return try session.call(script: script, arguments: arguments, legacyFunction: legacyFunction)
    }
}

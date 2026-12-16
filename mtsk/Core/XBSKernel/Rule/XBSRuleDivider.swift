//
//  XBSRuleDivider.swift
//  mtsk
//
//  `-[DomModelParser divisionRule:withSplit:]`（白皮书 §8.2.1、§8.2.2）：把一条字段规则切成指令。
//

import Foundation

enum XBSRuleCommand: Equatable {
    /// 取值。只在当前还没有结果时执行（或回退）。
    case path(String)
    /// 加工已有结果：`替换内容@replace:正则`、`@replace:正则`（删除匹配）、含 `%@result` 的模板。
    case replace(String)
    /// 脚本函数体，执行时包成 `function functionName(config, params, result)`。
    case js(String)
}

enum XBSRuleDivider {
    /// 切分规则的选择：
    /// - 含 `||`：只按 `||` 切，规则里的单竖线全部留给 XPath 联合查询或正则；
    /// - 不含 `||`、含 `|`，且同时含 `@js:` / `@replace:` / `%@result` 之一：按 `|` 切；
    /// - 整条规则就是 `|`：也按 `|` 切，得到两段空路径，即「当前节点本身」（白皮书漏了这条，见计划 §9；
    ///   嗅探类正文靠它把嗅探到的网址原样当正文）；
    /// - 否则整条规则就是一段。
    static func divide(_ rule: String) -> [XBSRuleCommand] {
        guard !rule.isEmpty else { return [] }
        if rule.contains("||") { return divide(rule, by: "||") }
        if rule.contains("|"),
           rule == "|" || rule.contains("@js:") || rule.contains("@replace:") || rule.contains("%@result") {
            return divide(rule, by: "|")
        }
        return divide(rule, by: nil)
    }

    private static func divide(_ rule: String, by separator: String?) -> [XBSRuleCommand] {
        let parts = separator.map { rule.components(separatedBy: $0) } ?? [rule]
        var commands: [XBSRuleCommand] = []
        for index in parts.indices {
            var segment = parts[index]
            // 含 @replace: 的段不裁空白：替换内容里的空格是有意义的。
            if !segment.contains("@replace:") {
                segment = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if segment.hasPrefix("@js:") {
                // @js: 吞掉后面所有段：脚本里的 `||` / `|` 是 JS 运算符，不能被切开。它必然是最后一条指令。
                if let separator, index < parts.count - 1 {
                    segment = parts[index...].joined(separator: separator)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                commands.append(.js(String(segment.dropFirst(4))))
                break
            }
            if segment.hasPrefix("@path:") {
                commands.append(.path(String(segment.dropFirst(6))))
            } else if segment.contains("@replace:") || segment.contains("%@result") {
                commands.append(.replace(segment))
            } else {
                commands.append(.path(segment))
            }
        }
        return commands
    }
}

/// 香色的脚本统一以 `functionName(config, params, result)` 调用。
enum XBSJSFunction {
    static let name = "functionName"

    // Skip only leading JS trivia. Searching the whole script for a declaration
    // would also match examples in comments, strings and nested functions.
    private static let trivia = try! NSRegularExpression(pattern: #"[\s\uFEFF]+|//[^\r\n\u2028\u2029]*|/\*[\s\S]*?\*/"#)
    private static let definitionPrefix = try! NSRegularExpression(pattern: #"function\s+functionName\s*\("#)
    private static let leadingFunction = try! NSRegularExpression(pattern: #"function\s+[\w$]+\s*\("#)
    private static let followingDefinition = try! NSRegularExpression(pattern: #"\}[\s;]*function\s+functionName\s*\("#)

    /// 规则里的 `@js:` 是函数体，需要包一层；`JSParser` 在真实书源里绝大多数已经写成完整函数
    /// （1084 源实测 367/381），原样求值即可，再包一层就成了永远不会被调用的内层函数。
    static func source(for body: String) -> String {
        var range = NSRange(body.startIndex..., in: body)
        while range.length > 0, let skip = trivia.firstMatch(in: body, options: .anchored, range: range) {
            range.location += skip.range.length
            range.length -= skip.range.length
        }
        if definitionPrefix.firstMatch(in: body, options: .anchored, range: range) != nil { return body }
        // 完整的 JSParser 也可先声明工具函数，随后在同一全局定义 functionName。
        if leadingFunction.firstMatch(in: body, options: .anchored, range: range) != nil,
           followingDefinition.firstMatch(in: body, range: range) != nil { return body }
        return "function \(name)(config, params, result){\n\(body)\n}"
    }
}

/// 普通规则调用 functionName。旧式 JS 在独立上下文中按动作指定的名字查找函数。
protocol XBSJSRunning {
    func call(script: String, arguments: [Any], legacyFunction: String?) throws -> Any?
}

extension XBSJSRunning {
    func call(script: String, arguments: [Any]) throws -> Any? {
        try call(script: script, arguments: arguments, legacyFunction: nil)
    }
}

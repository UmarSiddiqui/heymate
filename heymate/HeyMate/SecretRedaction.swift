//
//  SecretRedaction.swift
//  HeyMate
//
//  One list of credential shapes, used everywhere text leaves the app's
//  memory: agent receipts, the detached runner's journal, the app log
//  (heymate.log and the unified log) and the support diagnostics export.
//  Moved here from AgentReceiptPrivacy so every path redacts the same way.
//

import Foundation

nonisolated enum SecretRedaction {
    static let replacement = "[REDACTED]"

    /// Each shape and what replaces it. A `$1` keeps the label in front
    /// ("api_key=") so a log line still says what was there.
    static let patterns: [(pattern: String, template: String)] = [
        (#"-----BEGIN [^-\n]*PRIVATE KEY-----[\s\S]*?-----END [^-\n]*PRIVATE KEY-----"#, replacement),
        (#"(?i)(authorization\s*:\s*bearer\s+)[^\s\"']+"#, "$1\(replacement)"),
        (#"(?i)((?:api[_-]?key|access[_-]?token|auth[_-]?token|token|client[_-]?secret|password|passwd|secret)\s*[:=]\s*[\"']?)[^\s,\"'}]+"#, "$1\(replacement)"),
        (#"(?i)(--(?:api-key|token|password|secret)(?:=|\s+))[^\s]+"#, "$1\(replacement)"),
        (#"(?i)\b(?:sk-(?:ant-|proj-)?|github_pat_|gh[pousr]_|xox[baprs]-)[A-Za-z0-9_\-]+"#, replacement),
        (#"\bAKIA[0-9A-Z]{16}\b"#, replacement),
        (#"\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b"#, replacement),
    ]

    /// Compiled once: the app log calls this for every line.
    private static let expressions: [(expression: NSRegularExpression, template: String)] = patterns.compactMap { item in
        guard let expression = try? NSRegularExpression(
            pattern: item.pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return nil }
        return (expression, item.template)
    }

    /// The text with every credential shape replaced. Nothing else changes.
    static func redact(_ value: String) -> String {
        var result = value
        for item in expressions {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = item.expression.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: item.template)
        }
        return result
    }
}

//
//  StreamingJSON.swift
//  HeyMate
//
//  Reading a JSON array while a reply is still writing it. Each element
//  object counts once its closing brace has arrived, so a drawing can start
//  on its first finished element instead of waiting for the whole block.
//

import Foundation

nonisolated enum StreamingJSON {
    /// The element objects of the array that opens at `arrayStart` (the
    /// index just past its `[`), in order, as far as they have closed. Braces
    /// inside strings do not count. Stops at the array's `]` or after `limit`.
    static func closedObjects(in text: Substring, arrayStart: Substring.Index, limit: Int = .max) -> [Substring] {
        var objects: [Substring] = []
        var depth = 0
        var inString = false
        var escaped = false
        var objectStart: Substring.Index?
        var index = arrayStart
        while index < text.endIndex, objects.count < limit {
            let character = text[index]
            if inString {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { inString = false }
            } else {
                switch character {
                case "\"":
                    inString = true
                case "{":
                    if depth == 0 { objectStart = index }
                    depth += 1
                case "}":
                    depth -= 1
                    if depth < 0 { return objects }
                    if depth == 0, let open = objectStart {
                        objects.append(text[open...index])
                        objectStart = nil
                    }
                case "]" where depth == 0:
                    return objects
                default:
                    break
                }
            }
            index = text.index(after: index)
        }
        return objects
    }

    /// Where the array value of `key` begins (just past its `[`), searching
    /// from `from`. Nil while the key or its bracket has not arrived.
    static func arrayStart(of key: String, in text: Substring) -> Substring.Index? {
        text.range(of: "\"\(key)\"\\s*:\\s*\\[", options: .regularExpression)?.upperBound
    }
}

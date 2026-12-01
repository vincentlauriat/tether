import Foundation

/// A line-based unified diff, shown to the owner before a settings file is written (story 3.2, AC2).
enum UnifiedDiff {
    private enum Op: Equatable {
        case same(String)
        case removed(String)
        case added(String)
    }

    static func lines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var parts = text.components(separatedBy: "\n")
        if parts.last == "" { parts.removeLast() }
        return parts
    }

    /// The diff of `old` against `new`, or an empty string when they are equal.
    static func make(old: String, new: String, oldName: String, newName: String, context: Int = 3) -> String {
        guard old != new else { return "" }
        let a = lines(old)
        let b = lines(new)
        let ops = editScript(a, b)

        // Group the changed ops into hunks with `context` unchanged lines around them.
        var hunks: [(start: Int, end: Int)] = []
        for (i, op) in ops.enumerated() {
            if case .same = op { continue }
            let start = max(0, i - context)
            let end = min(ops.count, i + context + 1)
            if let last = hunks.last, start <= last.end {
                hunks[hunks.count - 1].end = max(last.end, end)
            } else {
                hunks.append((start, end))
            }
        }

        var out = "--- \(oldName)\n+++ \(newName)\n"
        // Line numbers before each op.
        var oldLine = [Int](repeating: 0, count: ops.count + 1)
        var newLine = [Int](repeating: 0, count: ops.count + 1)
        for (i, op) in ops.enumerated() {
            switch op {
            case .same:
                oldLine[i + 1] = oldLine[i] + 1
                newLine[i + 1] = newLine[i] + 1
            case .removed:
                oldLine[i + 1] = oldLine[i] + 1
                newLine[i + 1] = newLine[i]
            case .added:
                oldLine[i + 1] = oldLine[i]
                newLine[i + 1] = newLine[i] + 1
            }
        }
        for hunk in hunks {
            let slice = ops[hunk.start..<hunk.end]
            let oldCount = slice.filter { if case .added = $0 { false } else { true } }.count
            let newCount = slice.filter { if case .removed = $0 { false } else { true } }.count
            let oldStart = oldCount == 0 ? oldLine[hunk.start] : oldLine[hunk.start] + 1
            let newStart = newCount == 0 ? newLine[hunk.start] : newLine[hunk.start] + 1
            out += "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@\n"
            for op in slice {
                switch op {
                case .same(let l): out += " \(l)\n"
                case .removed(let l): out += "-\(l)\n"
                case .added(let l): out += "+\(l)\n"
                }
            }
        }
        if old.hasSuffix("\n") != new.hasSuffix("\n"), !old.isEmpty, !new.isEmpty {
            out += "\\ The final newline differs\n"
        }
        return out
    }

    /// Longest-common-subsequence edit script; settings files are small enough for the quadratic table.
    private static func editScript(_ a: [String], _ b: [String]) -> [Op] {
        let n = a.count
        let m = b.count
        var table = [Int32](repeating: 0, count: (n + 1) * (m + 1))
        let width = m + 1
        if n > 0, m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    table[i * width + j] = a[i] == b[j]
                        ? table[(i + 1) * width + j + 1] + 1
                        : max(table[(i + 1) * width + j], table[i * width + j + 1])
                }
            }
        }
        var ops: [Op] = []
        var i = 0
        var j = 0
        while i < n, j < m {
            if a[i] == b[j] {
                ops.append(.same(a[i]))
                i += 1
                j += 1
            } else if table[(i + 1) * width + j] >= table[i * width + j + 1] {
                ops.append(.removed(a[i]))
                i += 1
            } else {
                ops.append(.added(b[j]))
                j += 1
            }
        }
        while i < n {
            ops.append(.removed(a[i]))
            i += 1
        }
        while j < m {
            ops.append(.added(b[j]))
            j += 1
        }
        return ops
    }
}

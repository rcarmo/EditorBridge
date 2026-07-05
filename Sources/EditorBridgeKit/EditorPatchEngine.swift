import Foundation

// Minimal patch engine for agent edits. It deliberately supports a narrow,
// context-checked replacement model rather than trying to be a full diff/merge
// implementation inside a live GUI editor.
public enum EditorPatchEngine {
    public static func apply(_ patch: EditorPatch, to text: String) throws -> String {
        // Hunks are applied sequentially to the evolving result, which lets an
        // agent express multiple non-overlapping replacements in one mutation.
        guard !patch.hunks.isEmpty else {
            throw EditorBridgeError.invalidPatch("at least one hunk is required")
        }

        var result = text
        for (index, hunk) in patch.hunks.enumerated() {
            // Unified diffs often include a final newline convention that does
            // not match editor buffers. Normalize only the safe trailing-newline
            // case before counting occurrences.
            let resolved = resolveFinalNewlineMismatch(hunk: hunk, in: result)
            guard !resolved.find.isEmpty else {
                throw EditorBridgeError.invalidPatch("hunk \(index + 1) has an empty find string")
            }

            let occurrences = result.ranges(of: resolved.find).count
            if let expected = hunk.expectedOccurrences, occurrences != expected {
                // expectedOccurrences is the main guard against over-broad
                // search/replace. By default every hunk must match exactly once.
                throw EditorBridgeError.patchContextMismatch(
                    "hunk \(index + 1) expected \(expected) occurrence(s), found \(occurrences)"
                )
            }

            guard occurrences > 0 else {
                throw EditorBridgeError.patchContextMismatch("hunk \(index + 1) did not match")
            }

            result = result.replacingOccurrences(of: resolved.find, with: resolved.replace)
        }

        return result
    }

    public static func parseUnifiedDiff(_ diff: String) throws -> EditorPatch {
        // Parse only regular modification hunks with enough context to become
        // literal replacements. Add-only hunks without surrounding context are
        // refused because they are ambiguous in a single-buffer editor.
        let lines = diff.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var hunks: [EditorPatchHunk] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]
            if line.hasPrefix("diff --git ")
                || line.hasPrefix("index ")
                || line.hasPrefix("new file mode ")
                || line.hasPrefix("deleted file mode ")
                || line.hasPrefix("--- ")
                || line.hasPrefix("+++ ")
                || line.isEmpty {
                index += 1
                continue
            }

            guard line.hasPrefix("@@") else {
                throw EditorBridgeError.invalidPatch("unexpected unified diff line: \(line)")
            }

            index += 1
            var findLines: [String] = []
            var replaceLines: [String] = []

            while index < lines.count, !lines[index].hasPrefix("@@") {
                let hunkLine = lines[index]
                index += 1

                if hunkLine == #" \ No newline at end of file"# || hunkLine == #"\ No newline at end of file"# {
                    continue
                }

                guard let marker = hunkLine.first else {
                    findLines.append("")
                    replaceLines.append("")
                    continue
                }

                let content = String(hunkLine.dropFirst())
                switch marker {
                case " ":
                    findLines.append(content)
                    replaceLines.append(content)
                case "-":
                    findLines.append(content)
                case "+":
                    replaceLines.append(content)
                default:
                    throw EditorBridgeError.invalidPatch("unsupported unified diff hunk line: \(hunkLine)")
                }
            }

            let find = findLines.joined(separator: "\n")
            let replace = replaceLines.joined(separator: "\n")
            guard find != replace else {
                continue
            }
            guard !find.isEmpty else {
                throw EditorBridgeError.invalidPatch("add-only unified diff hunks require surrounding context")
            }
            hunks.append(EditorPatchHunk(find: find, replace: replace, expectedOccurrences: 1))
        }

        guard !hunks.isEmpty else {
            throw EditorBridgeError.invalidPatch("unified diff contained no applicable hunks")
        }

        return EditorPatch(hunks: hunks)
    }

    private static func resolveFinalNewlineMismatch(hunk: EditorPatchHunk, in text: String) -> (find: String, replace: String) {
        // If the only mismatch is an expected terminal newline, retry with the
        // terminal newline removed while still honoring expectedOccurrences.
        let occurrences = text.ranges(of: hunk.find).count
        guard occurrences == 0,
              hunk.find.hasSuffix("\n"),
              hunk.replace.hasSuffix("\n") else {
            return (hunk.find, hunk.replace)
        }

        let trimmedFind = String(hunk.find.dropLast())
        let trimmedReplace = String(hunk.replace.dropLast())
        let trimmedOccurrences = text.ranges(of: trimmedFind).count
        if let expected = hunk.expectedOccurrences {
            guard trimmedOccurrences == expected else {
                return (hunk.find, hunk.replace)
            }
        } else {
            guard trimmedOccurrences > 0 else {
                return (hunk.find, hunk.replace)
            }
        }
        return (trimmedFind, trimmedReplace)
    }
}

private extension String {
    func ranges(of needle: String) -> [Range<String.Index>] {
        // Non-overlapping occurrence count, matching String.replacingOccurrences
        // behavior used by apply().
        var ranges: [Range<String.Index>] = []
        var searchStart = startIndex

        while searchStart < endIndex,
              let range = range(of: needle, range: searchStart..<endIndex) {
            ranges.append(range)
            searchStart = range.upperBound
        }

        return ranges
    }
}

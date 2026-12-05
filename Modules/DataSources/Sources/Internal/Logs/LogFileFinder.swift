import Foundation

/// The files a `files` glob names, changed since a date: `**` matches any
/// depth, `*` and `?` stay within one name. Hidden names are skipped, except
/// a hidden directory the glob spells out, and — for the Antigravity CLI log —
/// `.system_generated`, which sits under `**` and holds the session file.
/// The split copy under `chunks` is the same lines again, so it is not read.
/// The result is in path order so the same logs always read the same way.
enum LogFileFinder {
    static func files(matching pattern: String, changedSince since: Date) -> [URL] {
        let (root, rest) = split(pattern)
        guard !rest.isEmpty else {
            let url = URL(fileURLWithPath: root)
            return isRecent(url, since: since) ? [url] : []
        }
        guard let matcher = try? NSRegularExpression(pattern: "^" + regex(rest) + "$") else { return [] }
        let rootURL = URL(fileURLWithPath: root, isDirectory: true).resolvingSymlinksInPath()
        let allowedHidden = hiddenNames(toEnter: pattern, rest: rest)
        // `skipsHiddenFiles` drops a hidden directory before the pattern runs,
        // so a log that has to enter one enumerates and skips the others.
        let options: FileManager.DirectoryEnumerationOptions = allowedHidden.isEmpty ? [.skipsHiddenFiles] : []
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: options
        ) else { return [] }

        let prefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        let skipChunks = pattern.contains("antigravity-cli")
        var files: [URL] = []
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name.hasPrefix("."), !allowedHidden.contains(name) {
                enumerator.skipDescendants()
                continue
            }
            // `logs/chunks/**/transcript.jsonl` repeats the session file.
            if skipChunks, name == "chunks" {
                enumerator.skipDescendants()
                continue
            }
            let path = url.resolvingSymlinksInPath().path
            guard path.hasPrefix(prefix) else { continue }
            let relative = String(path.dropFirst(prefix.count))
            guard matcher.firstMatch(in: relative, range: NSRange(relative.startIndex..., in: relative)) != nil,
                  isRecent(url, since: since) else { continue }
            files.append(url)
        }
        return files.sorted { $0.path < $1.path }
    }

    /// Hidden directories this glob may enter. A name it spells out, and
    /// `.system_generated` when the Antigravity CLI glob uses `**` to reach
    /// `transcript.jsonl`. Nothing else hidden is entered.
    static func hiddenNames(toEnter pattern: String, rest: String) -> Set<String> {
        var names = hiddenNames(in: rest)
        if pattern.contains("antigravity-cli"), rest.contains("**") {
            names.insert(".system_generated")
        }
        return names
    }

    /// Hidden components written in `glob`, such as `.system_generated`.
    /// A wildcard does not name one.
    static func hiddenNames(in glob: String) -> Set<String> {
        Set(glob.split(separator: "/").map(String.init).filter { name in
            name.hasPrefix(".") && !name.contains { "*?[".contains($0) }
        })
    }

    /// The folder before the first wildcard, and the pattern after it.
    static func split(_ pattern: String) -> (root: String, rest: String) {
        let components = pattern.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let firstWild = components.firstIndex(where: { $0.contains { "*?[".contains($0) } }) else {
            return (pattern, "")
        }
        let root = components[..<firstWild].joined(separator: "/")
        return (root.isEmpty ? "/" : root, components[firstWild...].joined(separator: "/"))
    }

    static func regex(_ glob: String) -> String {
        var result = ""
        var index = glob.startIndex
        while index < glob.endIndex {
            let character = glob[index]
            let next = glob.index(after: index)
            if character == "*", next < glob.endIndex, glob[next] == "*" {
                let afterStars = glob.index(after: next)
                if afterStars < glob.endIndex, glob[afterStars] == "/" {
                    result += "(?:[^/]+/)*"
                    index = glob.index(after: afterStars)
                } else {
                    result += ".*"
                    index = afterStars
                }
                continue
            }
            switch character {
            case "*": result += "[^/]*"
            case "?": result += "[^/]"
            default: result += NSRegularExpression.escapedPattern(for: String(character))
            }
            index = next
        }
        return result
    }

    private static func isRecent(_ url: URL, since: Date) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
              values.isRegularFile == true, let modified = values.contentModificationDate else { return false }
        return modified >= since
    }
}

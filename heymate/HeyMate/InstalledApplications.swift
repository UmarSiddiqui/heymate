import AppKit

/// Finds installed apps by a loosely spoken name ("Claude Duet", "claude
/// duet", "ClaudeDuet", a misheard "Cloud Duet") so mates and drives can
/// open apps that aren't in the short built-in list.
enum InstalledApplications {
    static let searchFolders: [URL] = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        URL(fileURLWithPath: "/Applications/Utilities", isDirectory: true),
        URL(fileURLWithPath: "/System/Applications", isDirectory: true),
        URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
    ]

    /// Every .app one level inside the usual folders, by display name.
    static func all() -> [(name: String, url: URL)] {
        var found: [(String, URL)] = []
        var seen = Set<String>()
        for folder in searchFolders {
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for url in items where url.pathExtension == "app" {
                let name = url.deletingPathExtension().lastPathComponent
                if seen.insert(name.lowercased()).inserted { found.append((name, url)) }
            }
        }
        return found
    }

    /// Lowercased letters and digits only, so spacing and punctuation don't matter.
    static func key(_ name: String) -> String {
        String(name.lowercased().replacingOccurrences(of: ".app", with: "").filter { $0.isLetter || $0.isNumber })
    }

    /// The best match among `candidates`: exact, then one name containing
    /// the other, then a close spelling (speech often swaps a letter or two).
    static func bestMatch(for spoken: String, in candidates: [String]) -> String? {
        let wanted = key(spoken)
        guard !wanted.isEmpty else { return nil }
        if let exact = candidates.first(where: { key($0) == wanted }) { return exact }
        let containing = candidates.filter { name in
            let have = key(name)
            return have.count >= 3 && (have.contains(wanted) || wanted.contains(have))
        }
        if let shortest = containing.min(by: { abs(key($0).count - wanted.count) < abs(key($1).count - wanted.count) }) {
            return shortest
        }
        let allowed = max(1, wanted.count / 3)
        let scored = candidates.map { ($0, editDistance(key($0), wanted)) }.filter { $0.1 <= allowed }
        return scored.min { $0.1 < $1.1 }?.0
    }

    static func url(named spoken: String) -> URL? {
        let apps = all()
        guard let name = bestMatch(for: spoken, in: apps.map(\.name)) else { return nil }
        return apps.first { $0.name == name }?.url
    }

    /// Up to `limit` installed app names closest to `spoken`, for an error
    /// that helps the model try again.
    static func suggestions(for spoken: String, limit: Int = 3) -> [String] {
        let wanted = key(spoken)
        return all().map(\.name)
            .sorted { editDistance(key($0), wanted) < editDistance(key($1), wanted) }
            .prefix(limit).map { $0 }
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }
}

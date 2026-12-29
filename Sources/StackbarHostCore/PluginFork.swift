import Foundation

/// Copying a plugin to change it. `PluginEditor` opens an agent on the copy.
public enum PluginFork {
    /// The source with its manifest's `id:` and `name:` replaced, so the copy
    /// runs next to the original with its own storage and approvals.
    public static func fork(_ source: String, name: String, id: String) -> String {
        var result = source
        result = replaceFirst(#"id:\s*"[^"]*""#, in: result, with: "id: \"\(id)\"")
        result = replaceFirst(#"name:\s*"[^"]*""#, in: result, with: "name: \"\(name.replacingOccurrences(of: "\"", with: "'"))\"")
        return result
    }

    /// Writes a fork of `file` (single `.swift` file or plugin folder) next to
    /// it and returns the new path.
    public static func forkFile(_ file: URL, in directory: URL, name: String) throws -> URL {
        let base = PluginTemplate.typeName(for: name)
        if PluginSource.isDirectory(file) {
            let snapshot = try PluginSource.load(file)
            var target = directory.appendingPathComponent(base, isDirectory: true)
            var counter = 2
            while FileManager.default.fileExists(atPath: target.path) {
                target = directory.appendingPathComponent("\(base)\(counter)", isDirectory: true)
                counter += 1
            }
            let id = "dev.local." + target.lastPathComponent.lowercased()
            let fm = FileManager.default
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            for (relativePath, data) in snapshot.swiftFiles {
                let dest = target.appendingPathComponent(relativePath)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                if relativePath == snapshot.entryFile, let text = String(data: data, encoding: .utf8) {
                    try fork(text, name: name, id: id).write(to: dest, atomically: true, encoding: .utf8)
                } else {
                    try data.write(to: dest)
                }
            }
            if !snapshot.resources.isEmpty {
                let resRoot = target.appendingPathComponent(PluginSource.resourcesDirectoryName, isDirectory: true)
                for (relativePath, data) in snapshot.resources {
                    let dest = resRoot.appendingPathComponent(relativePath)
                    try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: dest)
                }
            }
            return target
        }
        let source = try String(contentsOf: file, encoding: .utf8)
        var target = directory.appendingPathComponent("\(base).swift")
        var counter = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = directory.appendingPathComponent("\(base)\(counter).swift")
            counter += 1
        }
        let id = "dev.local." + target.deletingPathExtension().lastPathComponent.lowercased()
        try fork(source, name: name, id: id).write(to: target, atomically: true, encoding: .utf8)
        return target
    }

    private static func replaceFirst(_ pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return text }
        return text.replacingCharacters(in: range, with: replacement)
    }
}

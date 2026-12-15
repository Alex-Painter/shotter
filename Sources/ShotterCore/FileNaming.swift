import Foundation

public enum ImageFormat: String, CaseIterable, Codable {
    case png, jpg
    public var fileExtension: String { rawValue }
}

public enum FileNaming {
    /// "Shotter 2026-12-15 at 16.30.12.png", like the macOS default but ours.
    public static func fileName(prefix: String = "Shotter", date: Date, format: ImageFormat,
                                timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "\(prefix) \(f.string(from: date)).\(format.fileExtension)"
    }

    /// A URL in `folder` that does not exist yet, adding " (2)", " (3)" as needed.
    public static func uniqueURL(in folder: URL, name: String,
                                 exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        var url = folder.appendingPathComponent(name)
        guard exists(url) else { return url }
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        var n = 2
        repeat {
            url = folder.appendingPathComponent("\(base) (\(n))").appendingPathExtension(ext)
            n += 1
        } while exists(url)
        return url
    }
}

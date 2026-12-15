import Foundation

public enum ImageFormat: String, CaseIterable, Codable {
    case png, jpg, heic, tiff
    public var fileExtension: String { rawValue }
    public var title: String {
        switch self {
        case .png: return "PNG"
        case .jpg: return "JPEG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        }
    }
    /// Lossy formats get the quality slider.
    public var isLossy: Bool { self == .jpg || self == .heic }
}

public enum FileNaming {
    /// The default pattern: "Shotter 2026-12-15 at 16.30.12", like the macOS default but ours.
    public static let defaultPattern = "Shotter %Y-%m-%d at %H.%M.%S"

    /// Expand a file name pattern. Tokens:
    ///   %Y year, %m month, %d day, %H hour, %M minute, %S second,
    ///   %y two-digit year, %B month name, %b short month name, %A weekday,
    ///   %k capture kind ("Area", "Window", ...), %n a counter (`counter`),
    ///   %% a literal percent sign.
    public static func expand(pattern: String, date: Date, kind: String = "", counter: Int = 1,
                              timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        func fmt(_ s: String) -> String { f.dateFormat = s; return f.string(from: date) }
        var out = ""
        var it = pattern.makeIterator()
        while let c = it.next() {
            guard c == "%" else { out.append(c); continue }
            guard let t = it.next() else { out.append("%"); break }
            switch t {
            case "Y": out += fmt("yyyy")
            case "y": out += fmt("yy")
            case "m": out += fmt("MM")
            case "d": out += fmt("dd")
            case "H": out += fmt("HH")
            case "M": out += fmt("mm")
            case "S": out += fmt("ss")
            case "B": out += fmt("MMMM")
            case "b": out += fmt("MMM")
            case "A": out += fmt("EEEE")
            case "k": out += kind
            case "n": out += String(counter)
            case "%": out += "%"
            default: out.append("%"); out.append(t)
            }
        }
        // Slashes and colons can't be in a file name on macOS.
        out = out.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        let trimmed = out.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "Screenshot" : trimmed
    }

    /// "Shotter 2026-12-15 at 16.30.12@2x.png". The @2x suffix (on by
    /// default, as CleanShot does) tells apps such as Preview, Keynote and
    /// browsers to show a Retina screenshot at its real size.
    public static func fileName(pattern: String = defaultPattern, date: Date, format: ImageFormat,
                                kind: String = "", scale: Int = 1, retinaSuffix: Bool = false,
                                timeZone: TimeZone = .current) -> String {
        let base = expand(pattern: pattern, date: date, kind: kind, timeZone: timeZone)
        let suffix = retinaSuffix && scale > 1 ? "@\(scale)x" : ""
        return "\(base)\(suffix).\(format.fileExtension)"
    }

    /// A URL in `folder` that does not exist yet, adding " (2)", " (3)" as needed.
    /// A trailing "@2x" stays at the end: "a (2)@2x.png".
    public static func uniqueURL(in folder: URL, name: String,
                                 exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        var url = folder.appendingPathComponent(name)
        guard exists(url) else { return url }
        let ext = url.pathExtension
        var base = url.deletingPathExtension().lastPathComponent
        var retina = ""
        if let r = base.range(of: #"@\d+x$"#, options: .regularExpression) {
            retina = String(base[r])
            base.removeSubrange(r)
        }
        var n = 2
        repeat {
            url = folder.appendingPathComponent("\(base) (\(n))\(retina)").appendingPathExtension(ext)
            n += 1
        } while exists(url)
        return url
    }
}

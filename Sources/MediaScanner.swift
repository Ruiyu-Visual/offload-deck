import Darwin
import Foundation
import ImageIO

enum IngestError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): text
        }
    }
}

enum MediaKind: String, CaseIterable {
    case jpeg = "JPG / HEIF"
    case raw = "RAW"
    case video = "影片"
    case companion = "附屬檔"

    var folder: [String] {
        switch self {
        case .jpeg: ["photo", "jpg"]
        case .raw: ["photo", "raw"]
        case .video, .companion: ["video"]
        }
    }
}

struct FileStamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: Int64
    let seconds: Int
    let nanos: Int
    let mode: mode_t

    init?(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            let code = errno
            if code == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path])
        }
        self.init(info)
    }

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanos = info.st_mtimespec.tv_nsec
        mode = info.st_mode & mode_t(S_IFMT)
    }

    var isFile: Bool { mode == mode_t(S_IFREG) }
    var isDirectory: Bool { mode == mode_t(S_IFDIR) }

    func sameObject(as other: FileStamp?) -> Bool {
        guard let other else { return false }
        return device == other.device && inode == other.inode && mode == other.mode
    }
}

struct MediaFile {
    let url: URL
    let relative: [String]
    let kind: MediaKind
    let stamp: FileStamp
    var camera: String?
}

struct CameraCard: Identifiable {
    let root: URL
    let stamp: FileStamp
    let files: [MediaFile]
    let detectedCameras: [String]
    let manual: Bool

    var id: String { root.path }
    var name: String { root.lastPathComponent }
    var totalBytes: Int64 { files.reduce(0) { $0 + $1.stamp.size } }
    var hasUnknown: Bool { files.contains { $0.camera == nil } }
    var suggestedCamera: String {
        if detectedCameras.count == 1 { return detectedCameras[0] }
        return detectedCameras.isEmpty ? "" : "未辨識相機"
    }

    func count(_ kind: MediaKind) -> Int {
        files.filter { $0.kind == kind }.count
    }
}

enum CameraNames {
    static let presets = ["A7M5", "FX3", "FX3A", "FX30", "FX6", "Osmo Pocket", "Pocket 2", "Pocket 3", "Pocket 4"]
    static let unknownSony = "Sony 未辨識"
    static let unknownDJI = "DJI 未辨識"

    static func identify(make: String?, model: String?) -> String? {
        let name = (model ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let maker = (make ?? "").uppercased()
        if name.hasPrefix("ILME-") { return String(name.dropFirst(5)) }
        if name.hasPrefix("ILCE-") { return "A" + name.dropFirst(5) }
        if name.hasPrefix("ZV-") || name.hasPrefix("DSC-") || name.hasPrefix("PXW-") ||
            (maker.contains("SONY") && !name.isEmpty && name != "SONY") { return name }

        let djiName = name.replacingOccurrences(of: "DJI ", with: "")
        for generation in 2...4 where djiName == "POCKET \(generation)" ||
            djiName == "OSMO POCKET \(generation)" || djiName == "POCKET\(generation)" ||
            djiName == "OSMOPOCKET\(generation)" {
            return "Pocket \(generation)"
        }
        switch djiName {
        case "OSMO POCKET", "OSMOPOCKET", "OT-110": return "Osmo Pocket"
        case "OT-210": return "Pocket 2"
        case "PP-101": return "Pocket 3"
        default: return nil
        }
    }
}

private final class SonyMetadata: NSObject, XMLParserDelegate {
    var camera: String?
    private var sonyRoot = false

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        let localName = name.split(separator: ":").last
        if localName == "NonRealTimeMeta" { sonyRoot = true }
        guard sonyRoot, localName == "Device",
              let model = attributes["modelName"] ?? attributes["model"] else { return }
        let make = attributes["manufacturer"]
        if make?.uppercased().contains("SONY") == true || model.uppercased().hasPrefix("IL") {
            camera = CameraNames.identify(make: make, model: model)
        }
    }

    static func read(_ file: MediaFile) -> String? {
        guard file.stamp.size <= 4_000_000, let parser = XMLParser(contentsOf: file.url) else { return nil }
        let reader = SonyMetadata()
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        return parser.parse() ? reader.camera : nil
    }
}

enum MediaScanner {
    private static let photoExtensions: Set<String> = ["jpg", "jpeg", "hif", "heif", "heic"]
    private static let videoExtensions: Set<String> = ["mp4", "mov", "mxf", "mts", "m2ts", "avi"]
    private static let companions: Set<String> = ["xml", "lrf", "srt", "thm", "wav", "cpi", "mpl", "bdm", "bim"]
    private static let cameraFolders: Set<String> = ["DCIM", "PRIVATE", "M4ROOT", "XDROOT", "AVF_INFO", "AVCHD"]
    private static let sonyVideoFolders: Set<String> = ["M4ROOT", "XDROOT", "AVCHD"]

    static func scan(_ source: URL, manual: Bool) throws -> CameraCard? {
        let root = source.standardizedFileURL.resolvingSymlinksInPath()
        guard let rootStamp = try FileStamp(root), rootStamp.isDirectory else { return nil }
        let top = try contents(root)
        let selected = top.filter { cameraFolders.contains($0.lastPathComponent.uppercased()) }
        if selected.isEmpty && !manual { return nil }

        var files: [MediaFile] = []
        for child in selected.isEmpty ? top : selected {
            try collect(child, at: [child.lastPathComponent], files: &files)
        }
        guard files.contains(where: { $0.kind != .companion }) else { return nil }
        files.sort { $0.relative.joined(separator: "/") < $1.relative.joined(separator: "/") }

        var sonyCard = false
        var djiCard = false
        var relatedNames: [String: Set<String>] = [:]
        var neighbors: [String: Set<String>] = [:]
        var sonyTrees: [String: Set<String>] = [:]
        var clipNames: Set<String> = []
        for index in files.indices {
            let file = files[index]
            let suffix = file.url.pathExtension.lowercased()
            let stem = clipStem(file.url)
            let tree = sonyTree(file)
            sonyCard = sonyCard || (tree != nil && tree != "AVCHD") || suffix == "arw"
            djiCard = djiCard || (djiFilename(stem) && file.kind != .companion)

            var camera: String?
            switch file.kind {
            case .jpeg, .raw:
                let metadata = photoMetadata(file.url)
                camera = CameraNames.identify(make: metadata.make, model: metadata.model)
                sonyCard = sonyCard || metadata.make?.uppercased().contains("SONY") == true
                djiCard = djiCard || metadata.make?.uppercased().contains("DJI") == true
            case .video:
                clipNames.insert(stem)
                if ["mp4", "mov"].contains(suffix) && tree == nil {
                    camera = pocketVideoModel(file)
                    djiCard = djiCard || camera != nil
                }
            case .companion:
                if suffix == "xml" {
                    camera = SonyMetadata.read(file)
                    sonyCard = sonyCard || camera != nil
                }
            }
            files[index].camera = camera
            if let camera {
                relatedNames[stem, default: []].insert(camera)
                neighbors[neighborKey(file), default: []].insert(camera)
                if let tree { sonyTrees[tree, default: []].insert(camera) }
            }
        }

        files.removeAll { file in
            guard file.kind == .companion else { return false }
            return sonyTree(file) == nil && !clipNames.contains(clipStem(file.url))
        }
        let models = Set(files.compactMap(\.camera))
        let djiModels = models.filter { $0.hasPrefix("Pocket ") || $0 == "Osmo Pocket" }
        let sonyModels = models.subtracting(djiModels)
        for index in files.indices where files[index].camera == nil {
            let file = files[index]
            let stem = clipStem(file.url)
            if let related = neighbors[neighborKey(file)], related.count == 1 {
                files[index].camera = related.first
            } else if let related = relatedNames[stem], related.count == 1 {
                files[index].camera = related.first
            } else if let tree = sonyTree(file), let treeModels = sonyTrees[tree], treeModels.count == 1 {
                files[index].camera = treeModels.first
            } else if sonyTree(file) != nil || file.url.pathExtension.lowercased() == "arw" {
                if sonyModels.count == 1 { files[index].camera = sonyModels.first }
            } else if djiFilename(stem) {
                if djiModels.count == 1 { files[index].camera = djiModels.first }
            } else if models.count == 1 && !(sonyCard && djiCard) {
                files[index].camera = models.first
            }
        }

        guard manual || sonyCard || djiCard || !models.isEmpty else { return nil }
        var cameras = models
        if cameras.isEmpty {
            if sonyCard { cameras.insert(CameraNames.unknownSony) }
            if djiCard { cameras.insert(CameraNames.unknownDJI) }
        }
        guard rootStamp.sameObject(as: try FileStamp(root)) else { return nil }
        return CameraCard(root: root, stamp: rootStamp, files: files,
                          detectedCameras: cameras.sorted(), manual: manual)
    }

    private static func contents(_ url: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
    }

    private static func collect(_ url: URL, at relative: [String], files: inout [MediaFile]) throws {
        guard let stamp = try FileStamp(url) else {
            throw IngestError.message("掃描時找不到「\(url.lastPathComponent)」。請重新掃描來源。")
        }
        if stamp.isDirectory {
            for child in try contents(url) {
                try collect(child, at: relative + [child.lastPathComponent], files: &files)
            }
        } else if stamp.isFile {
            let suffix = url.pathExtension.lowercased()
            let kind: MediaKind
            if photoExtensions.contains(suffix) { kind = .jpeg }
            else if ["arw", "dng", "srf", "sr2"].contains(suffix) { kind = .raw }
            else if videoExtensions.contains(suffix) { kind = .video }
            else if companions.contains(suffix) { kind = .companion }
            else { return }
            files.append(MediaFile(url: url, relative: relative, kind: kind, stamp: stamp, camera: nil))
        }
    }

    private static func clipStem(_ url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent.uppercased()
        if url.pathExtension.lowercased() == "xml" {
            return stem.replacingOccurrences(of: #"M\d{2}$"#, with: "", options: .regularExpression)
        }
        if url.pathExtension.lowercased() == "mp4" {
            return stem.replacingOccurrences(of: #"S\d{2}$"#, with: "", options: .regularExpression)
        }
        return stem
    }

    private static func neighborKey(_ file: MediaFile) -> String {
        (file.relative.dropLast().map { $0.uppercased() } + [clipStem(file.url)]).joined(separator: "/")
    }

    private static func sonyTree(_ file: MediaFile) -> String? {
        file.relative.dropLast().lazy.map { $0.uppercased() }.first(where: sonyVideoFolders.contains)
    }

    private static func djiFilename(_ stem: String) -> Bool {
        stem.hasPrefix("OSMO_") || stem.range(of: #"^DJI[_-]?\d"#, options: .regularExpression) != nil
    }

    private static func photoMetadata(_ url: URL) -> (make: String?, model: String?) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] else {
            return (nil, nil)
        }
        return (tiff[kCGImagePropertyTIFFMake as String] as? String,
                tiff[kCGImagePropertyTIFFModel as String] as? String)
    }

    // Some Pocket clips write a device name in the container or a DJI timed metadata identifier.
    // Bound all reads so inspecting the model never has to read a whole clip.
    private static func pocketVideoModel(_ file: MediaFile) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file.url) else { return nil }
        defer { try? handle.close() }
        let size = UInt64(max(0, file.stamp.size))
        let limit = 128 * 1024
        func model(at offset: UInt64, count: Int) -> String? {
            guard count > 0, (try? handle.seek(toOffset: offset)) != nil,
                  let data = try? handle.read(upToCount: count) else { return nil }
            let string = String(decoding: data, as: UTF8.self)
            for (markers, model) in [
                (["Osmo Pocket 4", "DJI Pocket 4"], "Pocket 4"),
                (["Osmo Pocket 3", "DJI Pocket 3", "dvtm_PP-101.proto"], "Pocket 3"),
                (["Osmo Pocket 2", "DJI Pocket 2"], "Pocket 2"),
                (["Osmo Pocket", "OsmoPocket"], "Osmo Pocket"),
            ] where markers.contains(where: { string.range(of: $0, options: .caseInsensitive) != nil }) {
                return model
            }
            return nil
        }
        if let name = model(at: 0, count: Int(min(size, UInt64(limit)))) { return name }
        if size > UInt64(limit), let name = model(at: size - UInt64(limit), count: limit) { return name }
        var offset: UInt64 = 0
        for _ in 0..<1_024 {
            guard size - offset >= 8 else { break }
            guard (try? handle.seek(toOffset: offset)) != nil,
                  let header = try? handle.read(upToCount: 16), header.count >= 8 else { break }
            let shortSize = header.prefix(4).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            let type = String(decoding: header.dropFirst(4).prefix(4), as: UTF8.self)
            let boxSize: UInt64
            if shortSize == 1 && header.count == 16 {
                boxSize = header.suffix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            } else if shortSize == 0 {
                boxSize = size - offset
            } else {
                boxSize = shortSize
            }
            guard boxSize >= 8, boxSize <= size - offset else { break }
            if type == "moov", let name = model(at: offset, count: Int(min(boxSize, 512 * 1024))) { return name }
            offset += boxSize
        }
        return nil
    }
}

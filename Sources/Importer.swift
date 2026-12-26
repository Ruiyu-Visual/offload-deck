import CryptoKit
import Darwin
import Foundation

enum ProjectNaming {
    static func checked(_ input: String, label: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        guard !value.isEmpty else { throw IngestError.message("請填寫\(label)。") }
        guard !value.hasPrefix("."), !value.hasSuffix("."),
              value.rangeOfCharacter(from: forbidden) == nil, value.utf8.count <= 120 else {
            throw IngestError.message("\(label)含有磁碟不支援的字元，或名稱太長。")
        }
        return value
    }

    static func folder(date: Date, project: String) -> String {
        let format = DateFormatter()
        format.calendar = Calendar(identifier: .gregorian)
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .current
        format.dateFormat = "yyyyMMdd"
        return "\(format.string(from: date))_\(project)"
    }
}

struct BackupTarget: Codable {
    let bookmark: Data
    let displayPath: String
    let volumeUUID: String?

    init(_ url: URL) throws {
        let directory = url.standardizedFileURL.resolvingSymlinksInPath()
        guard let stamp = try FileStamp(directory), stamp.isDirectory else {
            throw IngestError.message("請選擇備份硬碟或資料夾。")
        }
        bookmark = try directory.bookmarkData(includingResourceValuesForKeys: [.volumeUUIDStringKey])
        displayPath = directory.path
        volumeUUID = try directory.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    func resolve() throws -> URL {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else {
            throw IngestError.message("找不到備份目的地。請接回硬碟或重新選擇資料夾。")
        }
        let directory = url.standardizedFileURL.resolvingSymlinksInPath()
        guard let stamp = try FileStamp(directory), stamp.isDirectory,
              volumeUUID == nil || (try? directory.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) == volumeUUID,
              !displayPath.hasPrefix("/Volumes/") || directory.path.hasPrefix("/Volumes/") else {
            throw IngestError.message("備份硬碟未連接，或目的地已變更。請重新選擇。")
        }
        return directory
    }
}

final class ImportControl {
    private let lock = NSLock()
    private var stopped = false

    func cancel() { lock.withLock { stopped = true } }
    func check() throws {
        if lock.withLock({ stopped }) { throw CancellationError() }
    }
}

struct ImportProgress {
    let action: String
    var filename = ""
    var complete = 0
    var count = 0
    var fraction: Double?
    var transfer: ImportTransfer?
}

struct ImportTransfer {
    let verifying: Bool
    let bytesPerSecond: Double?
    let remainingBytes: Int64
    let remainingSeconds: Double?
    let sampledAt: DispatchTime
}

struct TransferMeter {
    private struct Phase {
        var bytes: Int64 = 0
        var intervalBytes: Int64 = 0
        var intervalSeconds: Double = 0
        var rate: Double?

        mutating func record(_ count: Int64) {
            bytes += count
            intervalBytes += count
        }

        mutating func updateRate() {
            guard intervalSeconds >= 0.15, intervalBytes > 0 else { return }
            let observed = Double(intervalBytes) / intervalSeconds
            rate = rate.map { $0 * 0.7 + observed * 0.3 } ?? observed
            intervalBytes = 0
            intervalSeconds = 0
        }
    }

    let total: Int64
    private var writing = Phase()
    private var checking = Phase()
    private var verifying = false
    private var lastEvent: DispatchTime?
    private var lastUpdate: DispatchTime?

    init(total: Int64) { self.total = total }

    var fraction: Double? {
        guard total > 0 else { return nil }
        return min(1, (Double(writing.bytes) + Double(checking.bytes)) / (Double(total) * 2))
    }

    mutating func record(verifying nextPhase: Bool, bytes: Int64, at now: DispatchTime = .now()) -> ImportTransfer? {
        if let lastEvent {
            let seconds = Double(now.uptimeNanoseconds - lastEvent.uptimeNanoseconds) / 1_000_000_000
            if verifying { checking.intervalSeconds += seconds }
            else { writing.intervalSeconds += seconds }
        }
        lastEvent = now
        verifying = nextPhase
        if verifying { checking.record(bytes) }
        else { writing.record(bytes) }

        if let lastUpdate, now.uptimeNanoseconds - lastUpdate.uptimeNanoseconds < 250_000_000 {
            return nil
        }
        lastUpdate = now
        writing.updateRate()
        checking.updateRate()
        let remainingBytes = max(0, total - writing.bytes)
        let remainingVerification = max(0, total - checking.bytes)
        var remainingSeconds: Double?
        if let writeRate = writing.rate ?? checking.rate, let verifyRate = checking.rate ?? writing.rate {
            remainingSeconds = Double(remainingBytes) / writeRate + Double(remainingVerification) / verifyRate
        }
        return ImportTransfer(verifying: verifying, bytesPerSecond: verifying ? checking.rate : writing.rate,
                              remainingBytes: remainingBytes, remainingSeconds: remainingSeconds, sampledAt: now)
    }
}

struct ImportResult {
    let project: URL
    let copied: Int
    let duplicates: Int
    let batch: Int
}

enum Importer {
    private struct MappedMedia {
        let file: MediaFile
        let camera: String?
        var batchOffset = 0

        var parent: [String] { file.kind.folder + (camera.map { [$0] } ?? []) }
        var name: String { file.url.lastPathComponent }
        var collisionKey: [String] {
            (parent + [name]).map {
                $0.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                    .precomposedStringWithCanonicalMapping
            }
        }

        func output(batch: Int) -> [String] {
            let index = batch + batchOffset
            return parent + Self.batchFolder(index) + [name]
        }

        func legacyOutput(batch: Int) -> [String] {
            let photo = file.kind == .jpeg || file.kind == .raw
            let relative = photo && file.relative.first?.uppercased() == "DCIM"
                ? Array(file.relative.dropFirst()) : file.relative
            return parent + Self.batchFolder(batch) + relative
        }

        private static func batchFolder(_ index: Int) -> [String] {
            index == 1 ? [] : [String(format: "匯入_%03d", index)]
        }
    }

    private struct PlanItem {
        let file: MediaFile
        let destination: URL
        let duplicate: FileStamp?
    }

    private struct VolumeGuard {
        let source: CameraCard
        let target: URL
        let targetStamp: FileStamp

        func check() throws {
            guard source.stamp.sameObject(as: try FileStamp(source.root)) else {
                throw IngestError.message("來源已中斷。重新插卡並掃描後即可繼續。")
            }
            guard targetStamp.sameObject(as: try FileStamp(target)) else {
                throw IngestError.message("備份目的地已中斷。接回硬碟後即可重新匯入。")
            }
        }
    }

    static func run(card: CameraCard, target: BackupTarget, project projectName: String, date: Date,
                    fallback: String, override: Bool, createCameraFolders: Bool = true, control: ImportControl,
                    progress: (ImportProgress) -> Void) throws -> ImportResult {
        let name = try ProjectNaming.checked(projectName, label: "專案名稱")
        let fallbackName = createCameraFolders && (override || card.hasUnknown)
            ? try ProjectNaming.checked(fallback, label: "相機資料夾名稱") : ""
        let destination = try target.resolve()
        let projectName = ProjectNaming.folder(date: date, project: name)
        let project = destination.appendingPathComponent(projectName, isDirectory: true)
        let sourcePath = card.root.path + "/"
        let projectPath = project.path + "/"
        let sourceVolume = try card.root.resourceValues(forKeys: [.volumeURLKey]).volume
        let sourceIsVolume = !card.manual || sourceVolume?.standardizedFileURL.path == card.root.path
        guard let targetStamp = try FileStamp(destination) else {
            throw IngestError.message("找不到備份目的地。")
        }
        guard !projectPath.hasPrefix(sourcePath), !sourcePath.hasPrefix(projectPath),
              !(sourceIsVolume && card.stamp.device == targetStamp.device) else {
            throw IngestError.message("備份目的地必須位於來源記憶卡以外。")
        }

        let volumes = VolumeGuard(source: card, target: destination, targetStamp: targetStamp)
        try volumes.check()
        var media = try card.files.map { file in
            try control.check()
            let camera = createCameraFolders
                ? try ProjectNaming.checked(override ? fallbackName : (file.camera ?? fallbackName), label: "相機資料夾名稱")
                : nil
            return MappedMedia(file: file, camera: camera)
        }
        // Keep each source folder's clips and sidecars together if flattening
        // would give two files the same name.
        let groups = Dictionary(grouping: media.indices) { index in
            let entry = media[index]
            return (entry.camera.map { [$0] } ?? []) + entry.file.relative.dropLast()
        }.values.sorted { $0[0] < $1[0] }
        var occupied: [Set<[String]>] = []
        for group in groups {
            let keys = Set(group.map { media[$0].collisionKey })
            guard keys.count == group.count else {
                throw IngestError.message("來源同一資料夾內有大小寫不同的同名素材，請分開匯入。")
            }
            let offset = occupied.firstIndex { $0.isDisjoint(with: keys) } ?? occupied.count
            if offset == occupied.count { occupied.append([]) }
            occupied[offset].formUnion(keys)
            for index in group { media[index].batchOffset = offset }
        }

        var planned: [PlanItem]?
        var batch = 1
        if try FileStamp(project) != nil {
            progress(ImportProgress(action: "正在檢查目的地與重複檔案"))
            var hashes: [URL: SHA256.Digest] = [:]
            while planned == nil && batch <= 999 {
                try control.check()
                try volumes.check()
                var items: [PlanItem] = []
                for entry in media {
                    try control.check()
                    let file = entry.file
                    guard file.stamp == (try FileStamp(file.url)) else {
                        throw IngestError.message("來源「\(file.url.lastPathComponent)」在掃描後已變更。請重新掃描。")
                    }
                    let path = [projectName] + entry.output(batch: batch)
                    let parent = try directory(under: destination, path: Array(path.dropLast()), create: false)
                    let output = parent.appendingPathComponent(entry.name)
                    var compared = output
                    var existing = try FileStamp(output)
                    if existing == nil, entry.camera != nil {
                        let legacy = [projectName] + entry.legacyOutput(batch: batch)
                        if legacy != path,
                           let oldParent = try? directory(under: destination, path: Array(legacy.dropLast()), create: false) {
                            let oldFile = oldParent.appendingPathComponent(entry.name)
                            if let old = try FileStamp(oldFile), old.isFile, old.size == file.stamp.size {
                                compared = oldFile
                                existing = old
                            }
                        }
                    }
                    var duplicate: FileStamp?
                    if let existing {
                        guard existing.isFile, existing.size == file.stamp.size else { break }
                        progress(ImportProgress(action: "正在比對既有檔案", filename: file.url.lastPathComponent))
                        let sourceHash: SHA256.Digest
                        if let hash = hashes[file.url] {
                            sourceHash = hash
                        } else {
                            sourceHash = try readDigest(file.url, control: control).digest
                            hashes[file.url] = sourceHash
                        }
                        let existingHash = try readDigest(compared, control: control).digest
                        if sourceHash == existingHash, existing == (try FileStamp(compared)) {
                            duplicate = existing
                        } else if compared == output {
                            break
                        }
                    }
                    items.append(PlanItem(file: file, destination: compared, duplicate: duplicate))
                }
                if items.count == card.files.count { planned = items } else { batch += 1 }
            }
            guard planned != nil else {
                throw IngestError.message("此專案已有太多同名素材，請改用另一個專案名稱。")
            }
        }

        let required = planned?.reduce(Int64(0)) { total, item in
            total + (item.duplicate == nil ? item.file.stamp.size : 0)
        } ?? card.totalBytes
        if required > 0, let free = try? destination.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           required > Int64(free) {
            throw IngestError.message("備份目的地空間不足。需要 \(ByteCountFormatter.string(fromByteCount: required, countStyle: .file))。")
        }
        for path in [["photo", "jpg"], ["photo", "raw"], ["video"]] {
            try control.check()
            try volumes.check()
            _ = try directory(under: destination, path: [projectName] + path, create: true)
        }

        var copied = 0
        var duplicateCount = 0
        var complete = 0
        var meter = TransferMeter(total: required)
        for (index, entry) in media.enumerated() {
            try control.check()
            try volumes.check()
            let file = entry.file
            let item = planned?[index]
            if let item, let duplicate = item.duplicate {
                guard duplicate == (try FileStamp(item.destination)), file.stamp == (try FileStamp(file.url)) else {
                    throw IngestError.message("「\(file.url.lastPathComponent)」在比對後已變更。請重新掃描並匯入。")
                }
                duplicateCount += 1
            } else {
                let path = [projectName] + entry.output(batch: batch)
                let parent = try directory(under: destination, path: Array(path.dropLast()), create: true)
                let output = parent.appendingPathComponent(entry.name)
                func update(_ verifying: Bool, _ bytes: Int64) {
                    guard let transfer = meter.record(verifying: verifying, bytes: bytes) else { return }
                    progress(ImportProgress(action: verifying ? "正在驗證" : "正在複製",
                                            filename: file.url.lastPathComponent,
                                            complete: complete, count: card.files.count,
                                            fraction: meter.fraction, transfer: transfer))
                }
                do {
                    update(false, 0)
                    try copyAndVerify(file, to: output, volumes: volumes, control: control, update: update)
                    copied += 1
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw IngestError.message("處理「\(file.url.lastPathComponent)」時中斷。\(error.localizedDescription)")
                }
            }
            complete += 1
        }
        try volumes.check()
        return ImportResult(project: project, copied: copied, duplicates: duplicateCount, batch: batch)
    }

    // Evaluate each directory from the selected destination and refuse existing symbolic links.
    private static func directory(under root: URL, path: [String], create: Bool) throws -> URL {
        var current = root
        for (index, part) in path.enumerated() {
            current.appendPathComponent(part, isDirectory: true)
            if let stamp = try FileStamp(current) {
                guard stamp.isDirectory else {
                    throw IngestError.message("備份路徑「\(current.lastPathComponent)」被檔案或替身佔用。")
                }
            } else if create {
                do {
                    try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
                } catch {
                    guard try FileStamp(current)?.isDirectory == true else { throw error }
                }
            } else {
                for remainder in path.dropFirst(index + 1) { current.appendPathComponent(remainder, isDirectory: true) }
                break
            }
        }
        return current
    }

    private static func copyAndVerify(_ item: MediaFile, to output: URL, volumes: VolumeGuard,
                                      control: ImportControl, update: (Bool, Int64) -> Void) throws {
        let parent = output.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".offload-deck-\(UUID().uuidString).partial")
        let descriptor = open(stage.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o666)
        guard descriptor >= 0 else { throw currentError(at: stage) }
        defer {
            if volumes.targetStamp.sameObject(as: try? FileStamp(volumes.target)) {
                try? FileManager.default.removeItem(at: stage)
            }
        }

        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let original: (digest: SHA256.Digest, size: Int64)
        do {
            guard item.stamp == (try FileStamp(item.url)) else {
                throw IngestError.message("來源已變更，請重新掃描。")
            }
            original = try readDigest(item.url, control: control) { data in
                try handle.write(contentsOf: data)
                update(false, Int64(data.count))
            }
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        update(true, 0)
        let copy = try readDigest(stage, control: control) { data in update(true, Int64(data.count)) }
        guard original.size == item.stamp.size, original.size == copy.size, original.digest == copy.digest,
              item.stamp == (try FileStamp(item.url)) else {
            throw IngestError.message("完整性驗證失敗，或來源在複製期間已變更。")
        }
        let date = Date(timeIntervalSince1970: Double(item.stamp.seconds) + Double(item.stamp.nanos) / 1e9)
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: stage.path)

        try control.check()
        try volumes.check()
        // Publish the verified file in one operation without replacing another file.
        guard renamex_np(stage.path, output.path, UInt32(RENAME_EXCL)) != 0 else { return }
        let failure = currentError(at: output)
        guard failure.code == Int(ENOTSUP) || failure.code == Int(EOPNOTSUPP) else {
            throw failure
        }

        // FSKit exFAT rejects exclusive rename. Exclusively create a reservation
        // first, then replace only that reservation with the verified file.
        let reservation = open(output.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o666)
        guard reservation >= 0 else { throw currentError(at: output) }
        defer { close(reservation) }

        var info = stat()
        guard fstat(reservation, &info) == 0 else { throw currentError(at: output) }
        let reserved = FileStamp(info)
        var published = false
        defer {
            if !published, volumes.targetStamp.sameObject(as: try? FileStamp(volumes.target)),
               reserved == (try? FileStamp(output)) {
                try? FileManager.default.removeItem(at: output)
            }
        }
        try volumes.check()
        guard reserved == (try FileStamp(output)) else {
            throw IngestError.message("目的地檔名已被其他程序使用。請重新匯入。")
        }
        guard rename(stage.path, output.path) == 0 else { throw currentError(at: output) }
        published = true
    }

    private static func readDigest(_ url: URL, control: ImportControl,
                                   consume: (Data) throws -> Void = { _ in }) throws -> (digest: SHA256.Digest, size: Int64) {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw currentError(at: url) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var hash = SHA256()
        var size: Int64 = 0
        while true {
            try control.check()
            guard let data = try handle.read(upToCount: 4 * 1024 * 1024), !data.isEmpty else { break }
            hash.update(data: data)
            size += Int64(data.count)
            try consume(data)
        }
        return (hash.finalize(), size)
    }

    private static func currentError(at url: URL) -> NSError {
        let code = errno
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path])
    }
}

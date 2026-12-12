import Foundation
import Darwin

let domains = ["com.apple.locationd", "com.apple.locationd.notbackedup"]
let keys = ["SimulatedLocationLatitude", "SimulatedLocationLongitude", "SimulatedLocationAccuracy"]
let kindFlags = ["float": "-float", "integer": "-int", "boolean": "-bool", "string": "-string"]
struct AppError: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
struct Pref: Codable, Equatable { let kind: String; let value: String }
// A nil preference is encoded as JSON null, matching the original Python backup.
typealias Snapshot = [String: [String: Pref?]]
func validate(_ data: Snapshot) throws {
    guard Set(data.keys) == Set(domains) else { throw AppError("备份的配置域不正确。") }
    for values in data.values {
        guard Set(values.keys) == Set(keys) else { throw AppError("备份的配置项不完整。") }
        for item in values.values.compactMap({ $0 }) {
            guard kindFlags[item.kind] != nil else { throw AppError("备份包含不支持的数据类型。") }
        }
    }
}
func equivalent(_ a: Snapshot, _ b: Snapshot) -> Bool {
    guard (try? validate(a)) != nil, (try? validate(b)) != nil else { return false }
    for d in domains { for k in keys {
        let x = a[d]![k]!, y = b[d]![k]!
        if x == y { continue }
        if let x, let y, x.kind == "float", y.kind == "float", let xv = Double(x.value), let yv = Double(y.value), xv == yv { continue }
        return false
    } }
    return true
}
func simulated(_ lat: Double, _ lon: Double) -> Snapshot {
    var result: Snapshot = [:]
    for d in domains {
        var values: [String: Pref?] = [:]
        for (k,v) in zip(keys, [lat,lon,10.0]) { values[k] = .some(Pref(kind: "float", value: String(v))) }
        result[d] = values
    }
    return result
}
protocol Preferences {
    func snapshot() throws -> Snapshot
    func replace(_ data: Snapshot) throws
}
protocol Backups {
    func load(_ name: String) throws -> Snapshot?
    func save(_ data: Snapshot, as name: String) throws
    func remove(_ name: String) throws
}
final class LocationEngine {
    let prefs: Preferences
    let files: Backups
    init(_ prefs: Preferences, _ files: Backups) { self.prefs = prefs; self.files = files }
    func verifiedReplace(_ data: Snapshot) throws {
        try prefs.replace(data)
        guard equivalent(data, try prefs.snapshot()) else { throw AppError("配置核验未通过，备份已保留。") }
    }
    // An older restore can remove the original without knowing about our journal.
    // A journal is never proof of which settings predated the first simulation.
    private func clearOrphanedJournal() throws {
        guard try files.load("pending.json") != nil else { return }
        let current = try prefs.snapshot()
        try validate(current)
        guard current.values.allSatisfy({ $0.values.allSatisfy({ $0 == nil }) }) else {
            throw AppError("只剩中断记录，找不到原始备份，当前仍有模拟定位配置。本次未修改定位。请保留备份文件，联系分发者协助恢复。")
        }
        try files.remove("pending.json")
    }
    func apply(lat: Double, lon: Double) throws -> String {
        guard lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon) else {
            throw AppError("坐标无效：纬度为 −90 到 90，经度为 −180 到 180。")
        }
        let original = try files.load("original.json")
        if original == nil {
            try clearOrphanedJournal()
        } else if let pending = try files.load("pending.json") {
            try verifiedReplace(pending)
            try files.remove("pending.json")
        }
        let before = try prefs.snapshot()
        if original == nil {
            guard before.values.allSatisfy({ $0.values.allSatisfy({ $0 == nil }) }) else {
                throw AppError("发现其他工具写入的模拟定位，但没有原始备份。请先用原工具恢复。")
            }
            try files.save(before, as: "original.json")
        }
        try files.save(before, as: "pending.json")
        do {
            try prefs.replace(simulated(lat, lon))
            let actual = try prefs.snapshot()
            for d in domains { for (k,v) in zip(keys,[lat,lon,10.0]) {
                guard let p = actual[d]?[k] ?? nil, p.kind == "float", let n = Double(p.value),
                      n.isFinite, abs(n-v) <= max(1e-6, abs(v)*1e-6) else {
                    throw AppError("写入后的坐标核验失败。")
                }
            } }
        } catch {
            let failure = error.localizedDescription
            do { try verifiedReplace(before); try files.remove("pending.json") }
            catch { throw AppError("应用失败，自动回滚未完成。备份已保留，请点击恢复重试。\n\(failure)\n\(error.localizedDescription)") }
            throw AppError("应用失败，已回滚到此次操作前的配置。\n\(failure)")
        }
        try files.remove("pending.json")
        return "applied"
    }
    func restore() throws -> String {
        guard let original = try files.load("original.json") else {
            try clearOrphanedJournal()
            return "nothing"
        }
        try verifiedReplace(original)
        // Keep the original available until both restoration and journal cleanup succeed.
        try files.remove("pending.json")
        try files.remove("original.json")
        return "restored"
    }
}

func command(_ executable: String, _ args: [String]) throws -> (Int32, String) {
    let task = Process(), pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: executable)
    task.arguments = args
    var environment = ProcessInfo.processInfo.environment
    environment["LC_ALL"] = "C"; environment["LANG"] = "C"
    task.environment = environment
    task.standardOutput = pipe; task.standardError = pipe
    try task.run()
    // Reading while the child runs prevents a full pipe from blocking it.
    let watchdog = DispatchWorkItem { if task.isRunning { task.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: watchdog)
    let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit(); watchdog.cancel()
    return (task.terminationStatus, String(data: bytes, encoding: .utf8) ?? "")
}
final class SystemPreferences: Preferences {
    let uid: String
    init() throws {
        let (status, output) = try command("/usr/bin/id", ["-u", "_locationd"])
        uid = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard status == 0, UInt32(uid) != nil else { throw AppError("无法找到系统定位服务账户。") }
    }
    func pref(_ domain: String, _ operation: String, _ key: String, _ extra: [String] = []) throws -> (Int32, String) {
        try command("/bin/launchctl", ["asuser", uid, "/usr/bin/sudo", "-n", "-H", "-u", "_locationd", "/usr/bin/defaults", "-currentHost", operation, domain, key] + extra)
    }
    func read(_ d: String, _ k: String) throws -> Pref? {
        let (status, output) = try pref(d,"read",k)
        if status != 0 {
            let message = output.lowercased()
            if message.contains("does not exist") || message.contains("could not find key") { return nil }
            throw AppError("无法读取系统定位配置，未把读取失败当成空配置。\n\(output)")
        }
        let (typeStatus, typeOutput) = try pref(d,"read-type",k)
        let kind = typeOutput.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "Type is ", with: "").lowercased()
        guard typeStatus == 0, kindFlags[kind] != nil else { throw AppError("系统配置数据类型不受支持。") }
        return Pref(kind: kind, value: output.replacingOccurrences(of: "\n+$", with: "", options: .regularExpression))
    }
    func snapshot() throws -> Snapshot {
        var data: Snapshot = [:]
        for d in domains {
            var values: [String: Pref?] = [:]
            for k in keys { values[k] = .some(try read(d,k)) }
            data[d] = values
        }
        return data
    }
    func replace(_ data: Snapshot) throws {
        try validate(data)
        var failures: [String] = []
        for d in domains { for k in keys {
            let result: (Int32,String)
            if let value = data[d]![k]! { result = try pref(d,"write",k,[kindFlags[value.kind]!,value.value]) }
            else {
                if try read(d,k) == nil { continue }
                result = try pref(d,"delete",k)
            }
            if result.0 != 0 { failures.append(d + "/" + k + ": " + result.1) }
        } }
        if !failures.isEmpty { throw AppError("部分配置写入失败。\n" + failures.joined(separator: "\n")) }
    }
}

final class DiskBackups: Backups {
    static let directory = "/var/db/mac-location-preferences-probe"
    let dirFD: Int32
    let lockFD: Int32
    init() throws {
        let path = Self.directory
        if mkdir(path, 0o700) != 0 && errno != EEXIST { throw AppError("无法创建备份目录。") }
        let dir = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dir >= 0 else { throw AppError("无法安全打开备份目录。") }
        var info = stat()
        guard fstat(dir,&info) == 0, info.st_uid == 0, info.st_mode & 0o7777 == 0o700 else {
            close(dir); throw AppError("备份目录必须归 root 所有，权限为 0700。")
        }
        let lock = openat(dir,"lock",O_RDWR | O_CREAT | O_NOFOLLOW,0o600)
        guard lock >= 0 else { close(dir); throw AppError("无法打开备份锁。") }
        guard fstat(lock,&info) == 0, info.st_uid == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o7777 == 0o600, flock(lock,LOCK_EX | LOCK_NB) == 0 else {
            close(lock); close(dir); throw AppError("另一项定位操作正在进行，或备份锁权限不正确。")
        }
        dirFD = dir; lockFD = lock
    }
    deinit { close(lockFD); close(dirFD) }
    func load(_ name: String) throws -> Snapshot? {
        let fd = openat(dirFD,name,O_RDONLY | O_NOFOLLOW)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw AppError("无法安全读取备份。") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_uid == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o7777 == 0o600, info.st_size <= 16384 else { throw AppError("备份的权限或大小不正确。") }
        var bytes = [UInt8](repeating:0,count:16385)
        let count = Darwin.read(fd,&bytes,bytes.count)
        guard count >= 0, count <= 16384 else { throw AppError("读取备份失败。") }
        let data = try JSONDecoder().decode(Snapshot.self,from: Data(bytes.prefix(count)))
        try validate(data); return data
    }
    func save(_ data: Snapshot, as name: String) throws {
        try validate(data)
        let bytes = try JSONEncoder().encode(data)
        let temp = ".write-" + UUID().uuidString
        let fd = openat(dirFD,temp,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw AppError("无法创建备份。") }
        defer { close(fd); unlinkat(dirFD,temp,0) }
        let count = bytes.withUnsafeBytes { Darwin.write(fd,$0.baseAddress,bytes.count) }
        guard count == bytes.count, fsync(fd) == 0 else { throw AppError("保存备份失败。") }
        // linkat creates the destination exclusively, never replacing a previous original.
        guard linkat(dirFD,temp,dirFD,name,0) == 0 else { throw AppError("备份已存在或无法保存；已停止操作。") }
        guard fsync(dirFD) == 0 else { throw AppError("无法确认备份已保存。") }
    }
    func remove(_ name: String) throws {
        guard unlinkat(dirFD,name,0) == 0 || errno == ENOENT else { throw AppError("无法清理已完成的备份。") }
        guard fsync(dirFD) == 0 else { throw AppError("无法确认备份状态已保存。") }
    }
}

// MARK: - Country Code Cache (Beta: countryd / AutoNavi & Apple News helper)

struct CountryCacheInspection: Equatable {
    let combined: [String]
    let wifi: [String]
    let geoIP: [String]
    let location: [String]
    let allCountryCodes: [String]
}

enum CountryCodePatcher {
    static func isValidCountryCode(_ code: String) -> Bool {
        code.count == 2 && code.unicodeScalars.allSatisfy { $0.value >= 65 && $0.value <= 90 }
    }

    static func extractUID(_ value: Any?) -> Int? {
        guard let value else { return nil }
        if let dict = value as? [String: Any], let n = dict["CF$UID"] as? Int { return n }
        if let dict = value as? NSDictionary, let n = dict["CF$UID"] as? Int { return n }
        let s = String(describing: value)
        guard let range = s.range(of: #"value\s*=\s*(\d+)"#, options: .regularExpression) else { return nil }
        let digits = s[range].filter { $0.isASCII && $0.isNumber }
        return Int(digits)
    }

    static func inspect(data: Data) -> CountryCacheInspection? {
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let root = obj as? [String: Any] else { return nil }
        if let objects = root["$objects"] as? [Any] {
            var targetIndices = Set<Int>()
            for item in objects {
                if let dict = item as? [String: Any], let idx = extractUID(dict["CountryCode"]),
                   idx > 0, idx < objects.count, let s = objects[idx] as? String, isValidCountryCode(s) {
                    targetIndices.insert(idx)
                }
            }
            let topRootIdx = (root["$top"] as? [String: Any]).flatMap { extractUID($0["root"]) }
            let topDict = (topRootIdx.flatMap { ($0 >= 0 && $0 < objects.count) ? objects[$0] as? [String: Any] : nil }) ?? [:]
            func readList(_ key: String) -> [String] {
                guard let arrIdx = extractUID(topDict[key]), arrIdx > 0, arrIdx < objects.count,
                      let arrDict = objects[arrIdx] as? [String: Any],
                      let nsObjs = arrDict["NS.objects"] as? [Any] else { return [] }
                return nsObjs.compactMap { elem -> String? in
                    guard let estIdx = extractUID(elem), estIdx > 0, estIdx < objects.count,
                          let est = objects[estIdx] as? [String: Any],
                          let ccIdx = extractUID(est["CountryCode"]), ccIdx > 0, ccIdx < objects.count,
                          let cc = objects[ccIdx] as? String, isValidCountryCode(cc) else { return nil }
                    return cc
                }
            }
            let allCodes = targetIndices.sorted().compactMap { objects[$0] as? String }
            return CountryCacheInspection(
                combined: readList("CombinedEstimate"),
                wifi: readList("LocalCountryEstimatesWiFiAPs"),
                geoIP: readList("LocalCountryEstimatesGeoIP"),
                location: readList("LocalCountryEstimatesLocation"),
                allCountryCodes: allCodes
            )
        }
        return nil
    }

    static func patch(data: Data, to rawTarget: String) throws -> (data: Data, replacedCount: Int) {
        let target = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard isValidCountryCode(target) else {
            throw AppError("国家码无效，必须为两位大写字母（例如 US、JP）。")
        }
        var format = PropertyListSerialization.PropertyListFormat.binary
        let obj: Any
        do {
            obj = try PropertyListSerialization.propertyList(
                from: data,
                options: [.mutableContainersAndLeaves],
                format: &format
            )
        } catch {
            throw AppError("无法解析系统国家码缓存文件：\(error.localizedDescription)")
        }

        guard let root = obj as? NSMutableDictionary else {
            throw AppError("系统国家码缓存格式不受支持。")
        }

        var replaced = 0
        if let objects = root["$objects"] as? NSMutableArray {
            var codeIndices = Set<Int>()
            var timestampIndices = Set<Int>()
            for i in 0..<objects.count {
                guard let dict = objects[i] as? NSDictionary else { continue }
                if let ccIdx = extractUID(dict["CountryCode"]),
                   ccIdx > 0, ccIdx < objects.count,
                   let s = objects[ccIdx] as? String, isValidCountryCode(s) {
                    codeIndices.insert(ccIdx)
                    if let tsIdx = extractUID(dict["Timestamp"]),
                       tsIdx > 0, tsIdx < objects.count {
                        timestampIndices.insert(tsIdx)
                    }
                }
            }
            for idx in codeIndices.sorted() {
                objects[idx] = target
                replaced += 1
            }
            // Refresh only NSDate timestamps referenced by RDEstimate entries so countryd treats estimates as fresh.
            let nowRef = Date().timeIntervalSinceReferenceDate
            for idx in timestampIndices.sorted() {
                if let tsDict = objects[idx] as? NSMutableDictionary, tsDict["NS.time"] != nil {
                    tsDict["NS.time"] = nowRef
                }
            }
        } else {
            func walk(_ node: Any) {
                if let dict = node as? NSMutableDictionary {
                    for case let key as String in dict.allKeys {
                        if key == "CountryCode", let s = dict[key] as? String, isValidCountryCode(s) {
                            dict[key] = target
                            replaced += 1
                        } else if let child = dict[key] {
                            walk(child)
                        }
                    }
                } else if let arr = node as? NSMutableArray {
                    for i in 0..<arr.count { walk(arr[i]) }
                }
            }
            walk(root)
        }

        guard replaced > 0 else {
            throw AppError("未在国家码缓存中找到可替换的国家代码字段。")
        }

        let output: Data
        do {
            output = try PropertyListSerialization.data(fromPropertyList: root, format: format, options: 0)
        } catch {
            throw AppError("无法序列化修改后的国家码缓存：\(error.localizedDescription)")
        }

        if let verify = inspect(data: output) {
            guard !verify.allCountryCodes.isEmpty, verify.allCountryCodes.allSatisfy({ $0 == target }) else {
                throw AppError("国家码缓存核验未通过，未写入系统。")
            }
        }
        return (output, replaced)
    }
}

protocol RawBackups {
    func loadRaw(_ name: String) throws -> Data?
    func saveRaw(_ data: Data, as name: String) throws
    func removeRaw(_ name: String) throws
}

extension DiskBackups: RawBackups {
    private static let maxRawBackupSize = 1_048_576 // 1 MiB

    func loadRaw(_ name: String) throws -> Data? {
        let fd = openat(dirFD, name, O_RDONLY | O_NOFOLLOW)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw AppError("无法安全读取国家码备份。") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o7777 == 0o600, info.st_size >= 0, info.st_size <= Self.maxRawBackupSize else {
            throw AppError("国家码备份的权限或大小不正确。")
        }
        let size = Int(info.st_size)
        var bytes = [UInt8](repeating: 0, count: size)
        var offset = 0
        while offset < size {
            let n = bytes.withUnsafeMutableBytes { buf -> Int in
                Darwin.read(fd, buf.baseAddress!.advanced(by: offset), size - offset)
            }
            guard n > 0 else { throw AppError("读取国家码备份失败。") }
            offset += n
        }
        return Data(bytes)
    }

    func saveRaw(_ data: Data, as name: String) throws {
        guard data.count <= Self.maxRawBackupSize else { throw AppError("国家码备份文件过大。") }
        let temp = ".write-raw-" + UUID().uuidString
        let fd = openat(dirFD, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw AppError("无法创建国家码备份。") }
        defer { close(fd); unlinkat(dirFD, temp, 0) }
        var offset = 0
        while offset < data.count {
            let n = data.withUnsafeBytes { buf -> Int in
                Darwin.write(fd, buf.baseAddress!.advanced(by: offset), data.count - offset)
            }
            guard n > 0 else { throw AppError("写入国家码备份失败。") }
            offset += n
        }
        guard fsync(fd) == 0 else { throw AppError("无法落盘国家码备份。") }
        guard linkat(dirFD, temp, dirFD, name, 0) == 0 else {
            throw AppError("国家码原始备份已存在或无法保存。")
        }
        guard fsync(dirFD) == 0 else { throw AppError("无法确认国家码备份已保存。") }
    }

    func removeRaw(_ name: String) throws {
        guard unlinkat(dirFD, name, 0) == 0 || errno == ENOENT else {
            throw AppError("无法清理已完成的国家码备份。")
        }
        guard fsync(dirFD) == 0 else { throw AppError("无法确认国家码备份清理状态。") }
    }
}

protocol CountryCacheStore {
    func exists() -> Bool
    func isLocked() -> Bool
    func readBytes() throws -> Data
    func writeBytes(_ data: Data, lock: Bool) throws
}

final class SystemCountryCacheStore: CountryCacheStore {
    static let defaultDirectoryPath = "/private/var/db/com.apple.countryd"
    static let defaultFileName = "countryCodeCache.plist"

    let directoryPath: String
    let fileName: String
    var filePath: String { (directoryPath as NSString).appendingPathComponent(fileName) }

    init(directoryPath: String = SystemCountryCacheStore.defaultDirectoryPath, fileName: String = SystemCountryCacheStore.defaultFileName) {
        self.directoryPath = directoryPath
        self.fileName = fileName
    }

    func exists() -> Bool {
        var st = stat()
        return lstat(filePath, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    func isLocked() -> Bool {
        var st = stat()
        guard lstat(filePath, &st) == 0 else { return false }
        return (st.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE)) != 0
    }

    func readBytes() throws -> Data {
        let dirFD = open(directoryPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else {
            throw AppError("系统国家码目录不存在或无法安全打开。")
        }
        defer { close(dirFD) }
        let fd = openat(dirFD, fileName, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw AppError("系统国家码缓存文件不存在或不是常规文件。")
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw AppError("系统国家码缓存文件不存在或不是常规文件。")
        }
        guard st.st_size > 0, st.st_size <= 1_048_576 else {
            throw AppError("系统国家码缓存文件大小异常。")
        }
        let size = Int(st.st_size)
        var bytes = [UInt8](repeating: 0, count: size)
        var offset = 0
        while offset < size {
            let n = bytes.withUnsafeMutableBytes { buf -> Int in
                Darwin.read(fd, buf.baseAddress!.advanced(by: offset), size - offset)
            }
            guard n > 0 else { throw AppError("读取系统国家码缓存失败。") }
            offset += n
        }
        return Data(bytes)
    }

    func writeBytes(_ data: Data, lock: Bool) throws {
        var dirStat = stat()
        guard lstat(directoryPath, &dirStat) == 0, (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            throw AppError("系统国家码目录不存在或类型异常。")
        }
        let dirFD = open(directoryPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else {
            throw AppError("无法打开系统国家码目录（errno=\(errno)）。")
        }
        defer { close(dirFD) }

        var srcFD: Int32 = -1
        var fileStat = stat()
        var fileExists = false
        var unlockedOriginal = false
        var committed = false

        let opened = openat(dirFD, fileName, O_RDONLY | O_NOFOLLOW)
        if opened >= 0 {
            srcFD = opened
            guard fstat(srcFD, &fileStat) == 0, (fileStat.st_mode & S_IFMT) == S_IFREG else {
                close(srcFD)
                throw AppError("国家码缓存路径不是常规文件，已拒绝修改。")
            }
            fileExists = true
        } else if errno != ENOENT {
            throw AppError("无法安全打开国家码缓存文件（可能为符号链接或权限受限，errno=\(errno)）。")
        }
        defer {
            if srcFD >= 0 {
                if unlockedOriginal && !committed {
                    _ = fchflags(srcFD, fileStat.st_flags)
                }
                close(srcFD)
            }
        }

        if fileExists && (fileStat.st_flags & UInt32(UF_IMMUTABLE)) != 0 {
            guard fchflags(srcFD, fileStat.st_flags & ~UInt32(UF_IMMUTABLE)) == 0 else {
                throw AppError("无法解锁国家码缓存文件（可能受系统保护限制，errno=\(errno)）。")
            }
            unlockedOriginal = true
        }

        var unlockedDir = false
        if (dirStat.st_flags & UInt32(UF_IMMUTABLE)) != 0 {
            if fchflags(dirFD, dirStat.st_flags & ~UInt32(UF_IMMUTABLE)) == 0 {
                unlockedDir = true
            }
        }
        defer {
            if unlockedDir { _ = fchflags(dirFD, dirStat.st_flags) }
        }

        let originalFileMode: mode_t = fileExists ? (fileStat.st_mode & 0o7777) : 0o444
        let tempName = ".macgps-cc-" + UUID().uuidString
        let tempFD = openat(dirFD, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard tempFD >= 0 else {
            throw AppError("无法创建国家码临时文件（errno=\(errno)）。")
        }
        defer {
            close(tempFD)
            if !committed { _ = unlinkat(dirFD, tempName, 0) }
        }
        var offset = 0
        while offset < data.count {
            let n = data.withUnsafeBytes { buf -> Int in
                Darwin.write(tempFD, buf.baseAddress!.advanced(by: offset), data.count - offset)
            }
            guard n > 0 else { throw AppError("写入国家码临时文件失败（errno=\(errno)）。") }
            offset += n
        }
        if fileExists && srcFD >= 0 {
            _ = fcopyfile(srcFD, tempFD, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR))
            if geteuid() == 0 {
                _ = fchown(tempFD, fileStat.st_uid, fileStat.st_gid)
            }
        }
        guard fsync(tempFD) == 0 else { throw AppError("国家码缓存落盘失败。") }
        guard fchmod(tempFD, originalFileMode) == 0 else { throw AppError("无法恢复国家码文件权限。") }
        guard renameat(dirFD, tempName, dirFD, fileName) == 0 else {
            throw AppError("无法原子替换国家码缓存文件（errno=\(errno)）。")
        }
        committed = true
        _ = fsync(dirFD)

        let postFD = openat(dirFD, fileName, O_RDONLY | O_NOFOLLOW)
        guard postFD >= 0 else {
            throw AppError("无法核验写入后的国家码缓存文件（errno=\(errno)）。")
        }
        defer { close(postFD) }

        if lock {
            guard fchflags(postFD, UInt32(UF_IMMUTABLE)) == 0 else {
                throw AppError("已写入国家码，但锁定文件失败（errno=\(errno)）。")
            }
            guard isLocked() else {
                throw AppError("无法确认国家码文件已锁定。")
            }
        } else {
            var afterStat = stat()
            if fstat(postFD, &afterStat) == 0, (afterStat.st_flags & UInt32(UF_IMMUTABLE)) != 0 {
                _ = fchflags(postFD, afterStat.st_flags & ~UInt32(UF_IMMUTABLE))
            }
        }
    }
}

final class CountryCacheEngine {
    static let backupName = "countryCodeCache.original.plist"
    let store: CountryCacheStore
    let backups: RawBackups

    init(_ store: CountryCacheStore, _ backups: RawBackups) {
        self.store = store
        self.backups = backups
    }

    func apply(countryCode rawCode: String) throws -> String {
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard CountryCodePatcher.isValidCountryCode(code) else {
            throw AppError("目标国家码无效。")
        }
        guard store.exists() else {
            return "country_skipped_missing"
        }
        let existingBackup = try backups.loadRaw(Self.backupName)
        let patched: Data
        if let existingBackup {
            // Prefer patching the current on-disk schema (e.g. after macOS updates), falling back to backup if unreadable.
            if let current = try? store.readBytes(),
               let (p, _) = try? CountryCodePatcher.patch(data: current, to: code) {
                patched = p
            } else {
                let (p, _) = try CountryCodePatcher.patch(data: existingBackup, to: code)
                patched = p
            }
        } else {
            if store.isLocked() {
                throw AppError("检测到系统国家码缓存已被其他工具锁定（uchg），且没有本工具原始备份，已跳过修改。")
            }
            let current = try store.readBytes()
            try backups.saveRaw(current, as: Self.backupName)
            let (p, _) = try CountryCodePatcher.patch(data: current, to: code)
            patched = p
        }

        try store.writeBytes(patched, lock: true)
        return "country_applied:\(code)"
    }

    func restore() throws -> String {
        guard let original = try backups.loadRaw(Self.backupName) else {
            return "country_nothing"
        }
        // If macOS removed or replaced the file away, let countryd recreate it natively instead of writing an orphan 0444 file.
        if store.exists() {
            try store.writeBytes(original, lock: false)
        }
        try backups.removeRaw(Self.backupName)
        return "country_restored"
    }
}

enum HelperCountryDirective: Equatable {
    case apply(String)
    case keep
    case restore
}

enum HelperCoordinator {
    static func sanitizeInline(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "|", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func runApply(
        lat: Double,
        lon: Double,
        countryDirective: HelperCountryDirective,
        locationEngine: LocationEngine,
        countryEngine: CountryCacheEngine
    ) throws -> String {
        let locResult = try locationEngine.apply(lat: lat, lon: lon)
        switch countryDirective {
        case .apply(let code):
            do {
                let ccResult = try countryEngine.apply(countryCode: code)
                return "\(locResult)|\(ccResult)"
            } catch {
                return "\(locResult)|country_error:\(sanitizeInline(error.localizedDescription))"
            }
        case .keep:
            return locResult
        case .restore:
            do {
                let ccResult = try countryEngine.restore()
                return ccResult == "country_restored" ? "\(locResult)|\(ccResult)" : locResult
            } catch {
                return "\(locResult)|country_error:\(sanitizeInline(error.localizedDescription))"
            }
        }
    }

    /// Runs location restore and countryd restore independently so a failure in one never traps the other locked.
    static func runRestore(
        locationEngine: LocationEngine,
        countryEngine: CountryCacheEngine
    ) throws -> String {
        var locResult: String?
        var locError: String?
        do {
            locResult = try locationEngine.restore()
        } catch {
            locError = sanitizeInline(error.localizedDescription)
        }

        var ccResult: String?
        var ccError: String?
        do {
            ccResult = try countryEngine.restore()
        } catch {
            ccError = sanitizeInline(error.localizedDescription)
        }

        if let locResult {
            if let ccError {
                return "\(locResult)|country_error:\(ccError)"
            }
            if ccResult == "country_restored" {
                return "\(locResult == "nothing" ? "restored" : locResult)|country_restored"
            }
            return locResult
        }

        // Location restore failed
        let locErrMsg = locError ?? "系统定位恢复失败。"
        if ccResult == "country_restored" {
            return "location_error:\(locErrMsg)|country_restored"
        }
        if let ccError {
            throw AppError("定位恢复失败：\(locErrMsg)；国家码恢复失败：\(ccError)")
        }
        throw AppError(locErrMsg)
    }
}

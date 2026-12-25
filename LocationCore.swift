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
func parseBooleanPref(_ raw: String) -> Bool? {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "1", "true", "yes": return true
    case "0", "false", "no": return false
    default: return nil
    }
}
func isValidBackupFilename(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
}
func validate(_ data: Snapshot) throws {
    guard Set(data.keys) == Set(domains) else { throw AppError("备份的配置域不正确。") }
    for values in data.values {
        guard Set(values.keys) == Set(keys) else { throw AppError("备份的配置项不完整。") }
        for item in values.values.compactMap({ $0 }) {
            guard kindFlags[item.kind] != nil else { throw AppError("备份包含不支持的数据类型。") }
            switch item.kind {
            case "float":
                guard let v = Double(item.value), v.isFinite else { throw AppError("备份包含无效的浮点数值。") }
            case "integer":
                guard Int64(item.value) != nil else { throw AppError("备份包含无效的整数值。") }
            case "boolean":
                guard parseBooleanPref(item.value) != nil else { throw AppError("备份包含无效的布尔值。") }
            case "string":
                guard !item.value.contains("\0") else { throw AppError("备份包含无效的字符串值。") }
            default:
                throw AppError("备份包含不支持的数据类型。")
            }
        }
    }
}
func equivalent(_ a: Snapshot, _ b: Snapshot) -> Bool {
    guard (try? validate(a)) != nil, (try? validate(b)) != nil else { return false }
    for d in domains { for k in keys {
        let x = a[d]![k]!, y = b[d]![k]!
        if x == y { continue }
        if let x, let y, x.kind == y.kind {
            if x.kind == "float", let xv = Double(x.value), let yv = Double(y.value),
               xv.isFinite, yv.isFinite,
               abs(xv - yv) <= max(1e-6, max(abs(xv), abs(yv)) * 1e-6) { continue }
            if x.kind == "integer", let xv = Int64(x.value), let yv = Int64(y.value), xv == yv { continue }
            if x.kind == "boolean", let xv = parseBooleanPref(x.value), let yv = parseBooleanPref(y.value), xv == yv { continue }
        }
        return false
    } }
    return true
}
func simulated(_ lat: Double, _ lon: Double) -> Snapshot {
    let normLat = lat == 0 ? 0.0 : lat
    let normLon = lon == 0 ? 0.0 : lon
    var result: Snapshot = [:]
    for d in domains {
        var values: [String: Pref?] = [:]
        for (k,v) in zip(keys, [normLat, normLon, 10.0]) { values[k] = .some(Pref(kind: "float", value: String(v))) }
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
        guard isValidBackupFilename(name) else { throw AppError("备份文件名无效。") }
        let fd = openat(dirFD,name,O_RDONLY | O_NOFOLLOW)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw AppError("无法安全读取备份。") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_uid == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o7777 == 0o600, info.st_size <= 16384 else { throw AppError("备份的权限或大小不正确。") }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw AppError("读取备份失败。")
            }
            if n == 0 { break }
            if buffer.count + n > 16384 { throw AppError("备份的权限或大小不正确。") }
            buffer.append(contentsOf: chunk.prefix(n))
        }
        let data = try JSONDecoder().decode(Snapshot.self, from: buffer)
        try validate(data); return data
    }
    func save(_ data: Snapshot, as name: String) throws {
        guard isValidBackupFilename(name) else { throw AppError("备份文件名无效。") }
        try validate(data)
        let bytes = try JSONEncoder().encode(data)
        let temp = ".write-" + UUID().uuidString
        let fd = openat(dirFD,temp,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw AppError("无法创建备份。") }
        defer { close(fd); unlinkat(dirFD,temp,0) }
        let wroteAll: Bool = bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return bytes.isEmpty }
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                offset += n
            }
            return true
        }
        guard wroteAll, fsync(fd) == 0 else { throw AppError("保存备份失败。") }
        // linkat creates the destination exclusively, never replacing a previous original.
        guard linkat(dirFD,temp,dirFD,name,0) == 0 else { throw AppError("备份已存在或无法保存；已停止操作。") }
        guard fsync(dirFD) == 0 else { throw AppError("无法确认备份已保存。") }
    }
    func remove(_ name: String) throws {
        guard isValidBackupFilename(name) else { throw AppError("备份文件名无效。") }
        guard unlinkat(dirFD,name,0) == 0 || errno == ENOENT else { throw AppError("无法清理已完成的备份。") }
        guard fsync(dirFD) == 0 else { throw AppError("无法确认备份状态已保存。") }
    }
}

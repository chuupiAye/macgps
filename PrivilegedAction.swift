import CryptoKit
import Darwin
import Foundation

struct GUIError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum PrivilegedAction {
    // Only system tools run until the staged bytes match the digest embedded in this GUI.
    // The production parent directory is root-owned and the new directory has mode 0700.
    static let stageAndRun = #"""
    set -eu
    umask 077
    source=$1; hash=$2; length=$3; parent=$4; shift 4
    case "$hash" in
      ''|*[!0-9a-f]*) echo '定位组件摘要参数无效；没有执行任何定位操作。' >&2; exit 1;;
    esac
    if [ "${#hash}" -ne 64 ]; then
      echo '定位组件摘要参数无效；没有执行任何定位操作。' >&2
      exit 1
    fi
    case "$length" in
      ''|0|*[!0-9]*) echo '定位组件大小参数无效；没有执行任何定位操作。' >&2; exit 1;;
    esac
    case "$source" in
      /*) ;;
      *) echo '定位组件来源路径无效；没有执行任何定位操作。' >&2; exit 1;;
    esac
    case "$parent" in
      /*) ;;
      *) echo '定位组件暂存目录无效；没有执行任何定位操作。' >&2; exit 1;;
    esac
    case "$parent" in
      */../*|*/..) echo '定位组件暂存目录无效；没有执行任何定位操作。' >&2; exit 1;;
    esac
    if [ ! -f "$source" ] || [ -L "$source" ]; then
      echo '定位组件来源无效；没有执行任何定位操作。' >&2
      exit 1
    fi
    dir=$(/usr/bin/mktemp -d "$parent/MacLocation.XXXXXXXX")
    target="$dir/helper"
    trap 'rc=$?; /bin/rm -f -- "$target" 2>/dev/null || true; /bin/rmdir -- "$dir" 2>/dev/null || true; exit "$rc"' EXIT
    /usr/bin/head -c "$((length + 1))" -- "$source" > "$target"
    actual=$(/usr/bin/shasum -a 256 < "$target")
    if [ "${actual%% *}" != "$hash" ]; then
      echo '定位组件完整性校验失败；没有执行任何定位操作。请重新获取完整应用。' >&2
      exit 1
    fi
    /bin/chmod -- 500 "$target"
    if ! /usr/bin/codesign --verify --strict --all-architectures -- "$target"; then
      echo '定位组件签名无效；没有执行任何定位操作。' >&2
      exit 1
    fi
    "$target" "$@"
    """#

    // AppleScript's quoted form handles each argument independently, including paths with
    // apostrophes or line breaks. No user-supplied text is part of the shell program.
    static let authorizationScript = #"""
    on run argv
        set cmd to "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/root LC_ALL=C /bin/sh -c"
        repeat with arg in argv
            set cmd to cmd & " " & quoted form of (contents of arg)
        end repeat
        return do shell script cmd with administrator privileges
    end run
    """#

    static func isValidSHA256Hex(_ hash: String) -> Bool {
        guard hash.count == 64 else { return false }
        return hash.utf8.allSatisfy { b in
            (b >= 48 && b <= 57) || (b >= 97 && b <= 102)
        }
    }

    static func shellSingleQuote(_ value: String) throws -> String {
        guard !value.utf8.contains(0) else {
            throw GUIError("参数包含无效的空字节。")
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func validatedActionArguments(action: String, lat: Double, lon: Double) throws -> [String] {
        if action == "restore" {
            return ["restore"]
        }
        if action == "apply",
           lat.isFinite, lon.isFinite,
           (-90...90).contains(lat), (-180...180).contains(lon) {
            let normLat = lat == 0 ? 0.0 : lat
            let normLon = lon == 0 ? 0.0 : lon
            return ["apply", String(normLat), String(normLon)]
        }
        throw GUIError("操作或坐标无效。")
    }

    static func validatedOsascriptArguments(
        script: String = authorizationScript,
        stageScript: String = stageAndRun,
        sourcePath: String,
        expectedHash: String,
        expectedSize: Int,
        parentDir: String,
        actionArgs: [String]
    ) throws -> [String] {
        guard isValidSHA256Hex(expectedHash) else {
            throw GUIError("定位组件摘要参数无效。")
        }
        guard expectedSize > 0 else {
            throw GUIError("定位组件大小参数无效。")
        }
        guard sourcePath.hasPrefix("/"),
              !sourcePath.utf8.contains(0) else {
            throw GUIError("定位组件来源路径无效。")
        }
        let parentSegments = parentDir.split(separator: "/")
        guard parentDir.hasPrefix("/"),
              !parentDir.utf8.contains(0),
              !parentDir.contains("\n"), !parentDir.contains("\r"),
              !parentSegments.contains("..") else {
            throw GUIError("定位组件暂存目录无效。")
        }
        guard !actionArgs.isEmpty,
              actionArgs.allSatisfy({ !$0.utf8.contains(0) && !$0.contains("\n") && !$0.contains("\r") }) else {
            throw GUIError("定位操作参数无效。")
        }
        return ["-e", script, "--", stageScript, "MacLocation",
                sourcePath, expectedHash, String(expectedSize), parentDir] + actionArgs
    }

    static func writePrivateTempFile(
        _ bytes: Data,
        in directory: URL = FileManager.default.temporaryDirectory
    ) throws -> URL {
        let input = directory.appendingPathComponent("MacLocation-" + UUID().uuidString)
        let fd = input.path.withCString { cPath in
            Darwin.open(cPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        }
        guard fd >= 0 else {
            throw GUIError("无法安全创建临时组件文件。")
        }
        var succeeded = false
        defer {
            Darwin.close(fd)
            if !succeeded {
                _ = input.path.withCString { Darwin.unlink($0) }
            }
        }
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
        guard wroteAll, Darwin.fsync(fd) == 0 else {
            throw GUIError("写入临时组件文件失败。")
        }
        succeeded = true
        return input
    }

    static func run(_ action: String, lat: Double, lon: Double) throws -> (Int32, String) {
        let args = try validatedActionArguments(action: action, lat: lat, lon: lon)

        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/MacLocationHelper")
        guard let handle = try? FileHandle(forReadingFrom: helper) else { throw GUIError("应用缺少定位组件，请重新获取完整应用。") }
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: expectedHelperSize + 1) ?? Data()
        guard bytes.count == expectedHelperSize,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == expectedHelperSHA256 else {
            throw GUIError("定位组件与此版本不匹配，请重新获取完整应用。")
        }
        // TCC and Downloads permissions may differ between the GUI and the authorization tool.
        // Recheck the protected copy after authorization, even though we validated it here.
        let input = try writePrivateTempFile(bytes)
        defer { try? FileManager.default.removeItem(at: input) }
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = try validatedOsascriptArguments(
            sourcePath: input.path,
            expectedHash: expectedHelperSHA256,
            expectedSize: expectedHelperSize,
            parentDir: "/private/var/db",
            actionArgs: args
        )
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

import CryptoKit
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
    dir=$(/usr/bin/mktemp -d "$parent/MacLocation.XXXXXXXX")
    target="$dir/helper"
    trap '/bin/rm -f "$target"; /bin/rmdir "$dir"' EXIT
    /usr/bin/head -c "$((length + 1))" "$source" > "$target"
    actual=$(/usr/bin/shasum -a 256 < "$target")
    if [ "${actual%% *}" != "$hash" ]; then
      echo '定位组件完整性校验失败；没有执行任何定位操作。请重新获取完整应用。' >&2
      exit 1
    fi
    /bin/chmod 500 "$target"
    if ! /usr/bin/codesign --verify --strict --all-architectures "$target"; then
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

    enum CountryAction: Equatable {
        case apply(String)
        case keep
        case restore
    }

    static func run(_ action: String, lat: Double, lon: Double, countryAction: CountryAction = .keep) throws -> (Int32, String) {
        let args: [String]
        if action == "restore" {
            args = ["restore"]
        } else if action == "apply", lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon) {
            switch countryAction {
            case .apply(let raw):
                let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                guard code.count == 2, code.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) else {
                    throw GUIError("目标国家码无效。")
                }
                args = ["apply", String(lat), String(lon), "--country", code]
            case .keep:
                args = ["apply", String(lat), String(lon), "--country-keep"]
            case .restore:
                args = ["apply", String(lat), String(lon), "--country-restore"]
            }
        } else {
            throw GUIError("操作或坐标无效。")
        }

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
        let input = FileManager.default.temporaryDirectory.appendingPathComponent("MacLocation-" + UUID().uuidString)
        try bytes.write(to: input, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: input) }
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", authorizationScript, "--", stageAndRun, "MacLocation",
                             input.path, expectedHelperSHA256, String(expectedHelperSize), "/private/var/db"] + args
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

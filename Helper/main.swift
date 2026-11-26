import Darwin
import Foundation

do {
    let args = Array(CommandLine.arguments.dropFirst())
    let coordinates: (Double, Double)?
    if args == ["restore"] {
        coordinates = nil
    } else if args.count == 3, args[0] == "apply",
              let lat = Double(args[1]), let lon = Double(args[2]),
              lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon) {
        coordinates = (lat, lon)
    } else {
        throw AppError("操作参数无效。")
    }
    guard geteuid() == 0 else { throw AppError("需要系统管理员授权。") }
    if coordinates != nil {
        let (status, _) = try command("/usr/bin/pgrep", ["-x", "MacDebugProbe"])
        guard status == 1 else {
            throw AppError(status == 0 ? "请先停止正在运行的定位调试 MacDebugProbe。" : "无法核对定位调试工具状态，已停止操作。")
        }
    }
    let engine = LocationEngine(try SystemPreferences(), try DiskBackups())
    if let (lat, lon) = coordinates { print(try engine.apply(lat: lat, lon: lon)) }
    else { print(try engine.restore()) }
} catch {
    fputs(error.localizedDescription + "\n", stderr)
    exit(1)
}

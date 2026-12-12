import Darwin
import Foundation

do {
    let args = Array(CommandLine.arguments.dropFirst())
    let coordinates: (Double, Double)?
    let directive: HelperCountryDirective
    if args == ["restore"] {
        coordinates = nil
        directive = .restore
    } else if args.count >= 3, args[0] == "apply",
              let lat = Double(args[1]), let lon = Double(args[2]),
              lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon) {
        coordinates = (lat, lon)
        if args.count == 3 || (args.count == 4 && args[3] == "--country-keep") {
            directive = .keep
        } else if args.count == 4 && args[3] == "--country-restore" {
            directive = .restore
        } else if args.count == 5 && args[3] == "--country" && CountryCodePatcher.isValidCountryCode(args[4]) {
            directive = .apply(args[4])
        } else {
            throw AppError("操作参数无效。")
        }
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
    let backups = try DiskBackups()
    let engine = LocationEngine(try SystemPreferences(), backups)
    let countryEngine = CountryCacheEngine(SystemCountryCacheStore(), backups)

    if let (lat, lon) = coordinates {
        print(try HelperCoordinator.runApply(
            lat: lat,
            lon: lon,
            countryDirective: directive,
            locationEngine: engine,
            countryEngine: countryEngine
        ))
    } else {
        print(try HelperCoordinator.runRestore(
            locationEngine: engine,
            countryEngine: countryEngine
        ))
    }
} catch {
    fputs(error.localizedDescription + "\n", stderr)
    exit(1)
}

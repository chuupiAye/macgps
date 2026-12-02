import Darwin
import Foundation

do {
    let args = Array(CommandLine.arguments.dropFirst())
    let coordinates: (Double, Double)?
    let targetCountryCode: String?
    if args == ["restore"] {
        coordinates = nil
        targetCountryCode = nil
    } else if args.count == 3, args[0] == "apply",
              let lat = Double(args[1]), let lon = Double(args[2]),
              lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon) {
        coordinates = (lat, lon)
        targetCountryCode = nil
    } else if args.count == 5, args[0] == "apply", args[3] == "--country",
              let lat = Double(args[1]), let lon = Double(args[2]),
              lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon),
              CountryCodePatcher.isValidCountryCode(args[4]) {
        coordinates = (lat, lon)
        targetCountryCode = args[4]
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
        let locResult = try engine.apply(lat: lat, lon: lon)
        if let code = targetCountryCode {
            do {
                let ccResult = try countryEngine.apply(countryCode: code)
                print("\(locResult)|\(ccResult)")
            } catch {
                let msg = error.localizedDescription.replacingOccurrences(of: "\n", with: " ")
                print("\(locResult)|country_error:\(msg)")
            }
        } else {
            // If user turned off country-code sync after previously using it, restore original cache cleanly.
            let ccResult = (try? countryEngine.restore()) ?? "country_nothing"
            if ccResult == "country_restored" {
                print("\(locResult)|\(ccResult)")
            } else {
                print(locResult)
            }
        }
    } else {
        let locResult = try engine.restore()
        let ccResult = try countryEngine.restore()
        if ccResult == "country_restored" {
            print("\(locResult == "nothing" ? "restored" : locResult)|\(ccResult)")
        } else {
            print(locResult)
        }
    }
} catch {
    fputs(error.localizedDescription + "\n", stderr)
    exit(1)
}

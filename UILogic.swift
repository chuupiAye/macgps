import Foundation

private func nonBoolDouble(_ value: Any?) -> Double? {
    guard let num = value as? NSNumber else { return nil }
    if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
    let d = num.doubleValue
    return d.isFinite ? d : nil
}

private func nonBoolInt(_ value: Any?) -> Int? {
    guard let num = value as? NSNumber else { return nil }
    if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
    return num.intValue
}

struct LocationPoint: Equatable {
    var lat: Double
    var lon: Double
    var name: String

    static let defaultApplePark = LocationPoint(lat: 37.335556, lon: -122.009167, name: "Apple Park")

    var isValid: Bool {
        LocationUILogic.isValidCoordinate(lat: lat, lon: lon)
    }

    var formattedLat: String {
        String(format: "%.6f", lat == 0 ? 0 : lat)
    }

    var formattedLon: String {
        String(format: "%.6f", lon == 0 ? 0 : lon)
    }

    var formattedPair: String {
        "\(formattedLat), \(formattedLon)"
    }

    var shortPair: String {
        String(format: "%.4f / %.4f", lat == 0 ? 0 : lat, lon == 0 ? 0 : lon)
    }

    func toDictionary() -> [String: Any] {
        ["lat": lat, "lon": lon, "name": String(name.prefix(160))]
    }

    static func fromDictionary(_ dict: [String: Any]) -> LocationPoint? {
        guard let lat = nonBoolDouble(dict["lat"]),
              let lon = nonBoolDouble(dict["lon"]),
              LocationUILogic.isValidCoordinate(lat: lat, lon: lon) else { return nil }
        let rawName = dict["name"] as? String ?? "地图选点"
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "地图选点" : String(trimmed.prefix(160))
        return LocationPoint(lat: lat, lon: lon, name: name)
    }
}

struct SavedPlace: Equatable {
    let id: String
    var lat: Double
    var lon: Double
    var name: String
    var isFavorite: Bool
    var showPin: Bool

    var point: LocationPoint {
        LocationPoint(lat: lat, lon: lon, name: name)
    }

    var shortPair: String {
        point.shortPair
    }

    func matchesCoordinate(_ other: LocationPoint) -> Bool {
        abs(lat - other.lat) < 1e-6 && abs(lon - other.lon) < 1e-6
    }

    func toDictionary() -> [String: Any] {
        [
            "id": id,
            "lat": lat,
            "lon": lon,
            "name": String(name.prefix(160)),
            "isFavorite": isFavorite,
            "showPin": showPin,
        ]
    }

    static func fromDictionary(_ dict: [String: Any]) -> SavedPlace? {
        guard let point = LocationPoint.fromDictionary(dict) else { return nil }
        let rawId = (dict["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = (rawId?.isEmpty == false) ? rawId! : UUID().uuidString
        let isFavorite = dict["isFavorite"] as? Bool ?? false
        let showPin = dict["showPin"] as? Bool ?? false
        return SavedPlace(
            id: id,
            lat: point.lat,
            lon: point.lon,
            name: point.name,
            isFavorite: isFavorite,
            showPin: showPin
        )
    }
}

struct SearchResultItem: Equatable {
    let name: String
    let detail: String
    let lat: Double
    let lon: Double
}

enum ShareLinkParseResult: Equatable {
    case parsed(point: LocationPoint, convertedFromGCJ02: Bool, source: String)
    case needsRedirectResolution(url: URL, fallbackName: String?)
    case unsupportedLink
}

enum SearchQueryIntent: Equatable {
    case empty
    case mapLink(ShareLinkParseResult)
    case localCoordinate(lat: Double, lon: Double)
    case outOfRangeCoordinate
    case malformedCoordinate
    case placeName(String)
}

enum StatusTone: Equatable {
    case neutral
    case busy
    case success
    case error
}

struct StatusMessage: Equatable {
    let title: String
    let detail: String
    let tone: StatusTone
}

enum RestartOutcome: Equatable {
    case initiated
    case cancelled
    case failure(String)
}

// MARK: - Replaceable Map & Search Providers

enum MapCoordinateSystem: String, Equatable {
    case wgs84
    case gcj02

    var displayName: String {
        switch self {
        case .wgs84: return "WGS-84（标准 GPS）"
        case .gcj02: return "GCJ-02（中国大陆自动纠偏）"
        }
    }
}

enum MapSearchEngine: String, Equatable, CaseIterable {
    case appleMaps = "apple_maps"
    case nominatim = "nominatim"

    var displayName: String {
        switch self {
        case .appleMaps: return "Apple 地图"
        case .nominatim: return "OpenStreetMap (Nominatim)"
        }
    }

    var shortName: String {
        switch self {
        case .appleMaps: return "Apple 地图"
        case .nominatim: return "OSM Nominatim"
        }
    }

    var subtitle: String {
        switch self {
        case .appleMaps: return "系统内置 · 国内与海外直连"
        case .nominatim: return "开源全球地址搜索 · WGS-84"
        }
    }
}

struct TileOverlaySpec: Equatable {
    let urlTemplate: String
    let darkURLTemplate: String?
    let subdomains: [String]
    let minZoom: Int
    let maxZoom: Int
    let coordinateSystem: MapCoordinateSystem

    func resolvedURL(x: Int, y: Int, z: Int, isDark: Bool) -> URL? {
        guard x >= 0, y >= 0, (0...28).contains(z) else { return nil }
        let template = (isDark ? darkURLTemplate : nil) ?? urlTemplate
        var out = template
        if out.contains("{s}") {
            guard !subdomains.isEmpty else { return nil }
            let idx = Int((UInt(bitPattern: x) &+ UInt(bitPattern: y)) % UInt(subdomains.count))
            out = out.replacingOccurrences(of: "{s}", with: subdomains[idx])
        }
        let maxIndex = (1 << z) - 1
        let flippedY = max(0, maxIndex - y)
        out = out
            .replacingOccurrences(of: "{z}", with: String(z))
            .replacingOccurrences(of: "{x}", with: String(x))
            .replacingOccurrences(of: "{-y}", with: String(flippedY))
            .replacingOccurrences(of: "{y}", with: String(y))
        guard let url = URL(string: out),
              let scheme = url.scheme?.lowercased(), scheme == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else {
            return nil
        }
        return url
    }
}

enum MapProviderKind: Equatable {
    case appleStandard
    case appleHybrid
    case tileOverlay(TileOverlaySpec)
}

enum MapProviderID: String, Equatable, CaseIterable {
    case appleStandard = "apple_standard"
    case appleHybrid = "apple_hybrid"
    case amapStandard = "amap_standard"
    case amapSatellite = "amap_satellite"
    case osmStandard = "osm_standard"
    case cartoVoyager = "carto_voyager"
    case googleStandard = "google_standard"
    case esriImagery = "esri_imagery"
    case custom = "custom"
}

struct CustomMapProviderConfig: Equatable {
    var name: String
    var urlTemplate: String
    var subdomains: [String]
    var maxZoom: Int
    var coordinateSystem: MapCoordinateSystem

    static func parseSubdomains(_ raw: String) -> [String] {
        raw.split { $0 == "," || $0 == "，" || $0.isWhitespace }
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func isValidSubdomainToken(_ token: String) -> Bool {
        guard !token.isEmpty, token.count <= 32,
              !token.hasPrefix("-"), !token.hasSuffix("-") else { return false }
        return token.utf8.allSatisfy { b in
            (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 45
        }
    }

    static func isDisallowedTileHost(_ host: String) -> Bool {
        let lower = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if lower.isEmpty || lower.hasPrefix(".") || lower.hasSuffix(".") || lower.contains("..") {
            return true
        }
        if lower == "localhost" || lower.hasSuffix(".localhost") || lower == "0.0.0.0" || lower == "::1" || lower == "::" {
            return true
        }
        if lower.hasPrefix("127.") || lower.hasPrefix("169.254.") || lower.hasPrefix("fe80:") || lower.hasPrefix("fc") && lower.contains(":") || lower.hasPrefix("fd") && lower.contains(":") {
            return true
        }
        if !lower.contains(".") && !lower.contains(":") {
            return true
        }
        return false
    }

    static func validated(
        name: String,
        urlTemplate: String,
        subdomainsText: String,
        maxZoom: Int,
        coordinateSystem: MapCoordinateSystem
    ) -> Result<CustomMapProviderConfig, CustomMapConfigError> {
        let trimmedURL = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else { return .failure(.emptyURL) }
        let unsafeTemplateChars = CharacterSet.whitespacesAndNewlines
            .union(.controlCharacters)
            .union(CharacterSet(charactersIn: "'\"`<>\\"))
        if trimmedURL.rangeOfCharacter(from: unsafeTemplateChars) != nil {
            return .failure(.invalidURL)
        }
        let lower = trimmedURL.lowercased()
        guard lower.hasPrefix("https://") else {
            return .failure(.invalidScheme)
        }
        guard trimmedURL.contains("{z}"),
              trimmedURL.contains("{x}"),
              (trimmedURL.contains("{y}") || trimmedURL.contains("{-y}")) else {
            return .failure(.missingPlaceholders)
        }
        let parsedSubs = parseSubdomains(subdomainsText)
        if trimmedURL.contains("{s}") {
            guard !parsedSubs.isEmpty else { return .failure(.missingSubdomains) }
            guard parsedSubs.allSatisfy(isValidSubdomainToken) else { return .failure(.invalidSubdomain) }
        } else if !parsedSubs.isEmpty && !parsedSubs.allSatisfy(isValidSubdomainToken) {
            return .failure(.invalidSubdomain)
        }
        let clampedZoom = min(max(maxZoom, 1), 22)
        let testSpec = TileOverlaySpec(
            urlTemplate: trimmedURL,
            darkURLTemplate: nil,
            subdomains: parsedSubs,
            minZoom: 0,
            maxZoom: clampedZoom,
            coordinateSystem: coordinateSystem
        )
        let sampleCount = max(1, parsedSubs.count)
        for i in 0..<sampleCount {
            guard let sampleURL = testSpec.resolvedURL(x: i, y: 0, z: 2, isDark: false),
                  let comps = URLComponents(url: sampleURL, resolvingAgainstBaseURL: false),
                  comps.scheme?.lowercased() == "https",
                  comps.user == nil, comps.password == nil,
                  let host = comps.host, !host.isEmpty else {
                return .failure(.invalidURL)
            }
            if isDisallowedTileHost(host) {
                return .failure(.unsafeHost)
            }
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? "自定义地图" : String(trimmedName.prefix(40))
        return .success(CustomMapProviderConfig(
            name: finalName,
            urlTemplate: trimmedURL,
            subdomains: parsedSubs,
            maxZoom: clampedZoom,
            coordinateSystem: coordinateSystem
        ))
    }

    func toDictionary() -> [String: Any] {
        [
            "name": name,
            "urlTemplate": urlTemplate,
            "subdomains": subdomains.joined(separator: ","),
            "maxZoom": maxZoom,
            "coordinateSystem": coordinateSystem.rawValue,
        ]
    }

    static func fromDictionary(_ dict: [String: Any]) -> CustomMapProviderConfig? {
        guard let urlTemplate = dict["urlTemplate"] as? String else { return nil }
        let name = dict["name"] as? String ?? "自定义地图"
        let subdomainsText = dict["subdomains"] as? String ?? ""
        let maxZoom = nonBoolInt(dict["maxZoom"]) ?? 18
        let coordRaw = dict["coordinateSystem"] as? String ?? MapCoordinateSystem.wgs84.rawValue
        let coordSys = MapCoordinateSystem(rawValue: coordRaw) ?? .wgs84
        if case .success(let config) = validated(
            name: name,
            urlTemplate: urlTemplate,
            subdomainsText: subdomainsText,
            maxZoom: maxZoom,
            coordinateSystem: coordSys
        ) {
            return config
        }
        return nil
    }
}

enum CustomMapConfigError: Error, Equatable {
    case emptyURL
    case invalidScheme
    case missingPlaceholders
    case missingSubdomains
    case invalidSubdomain
    case unsafeHost
    case invalidURL

    var message: String {
        switch self {
        case .emptyURL:
            return "请输入瓦片 URL 模板。"
        case .invalidScheme:
            return "出于安全考虑，瓦片 URL 必须以 https:// 开头。"
        case .missingPlaceholders:
            return "瓦片 URL 模板必须包含 {z}、{x} 和 {y}（或 {-y}）占位符。"
        case .missingSubdomains:
            return "模板包含 {s} 占位符，请填写至少一个子域（例如 a,b,c 或 1,2,3,4）。"
        case .invalidSubdomain:
            return "子域仅允许字母、数字和连字符（例如 a,b,c 或 1,2,3,4）。"
        case .unsafeHost:
            return "不允许使用本机回环或链路本地地址作为瓦片地图源。"
        case .invalidURL:
            return "瓦片 URL 格式无效，请检查域名、路径，并勿包含空格或账密。"
        }
    }
}

struct MapProvider: Equatable {
    let id: MapProviderID
    let name: String
    let shortName: String
    let subtitle: String
    let attribution: String
    let symbolName: String
    let kind: MapProviderKind

    var coordinateSystem: MapCoordinateSystem {
        switch kind {
        case .appleStandard, .appleHybrid:
            return .wgs84
        case .tileOverlay(let spec):
            return spec.coordinateSystem
        }
    }

    var usesTileOverlay: Bool {
        if case .tileOverlay = kind { return true }
        return false
    }

    var supportsDarkTileVariant: Bool {
        if case .tileOverlay(let spec) = kind {
            return spec.darkURLTemplate != nil
        }
        return false
    }

    /// Converts canonical WGS-84 GPS coordinates to the coordinate space expected by the map view/tiles.
    func toDisplayCoordinate(lat: Double, lon: Double) -> (lat: Double, lon: Double) {
        switch coordinateSystem {
        case .wgs84:
            return (lat, lon)
        case .gcj02:
            return ChinaCoordinateTransform.wgs84ToGcj02(lat: lat, lon: lon)
        }
    }

    /// Converts a coordinate tapped/dragged on the map view back to canonical WGS-84 GPS coordinates.
    func toWGS84Coordinate(lat: Double, lon: Double) -> (lat: Double, lon: Double) {
        switch coordinateSystem {
        case .wgs84:
            return (lat, lon)
        case .gcj02:
            return ChinaCoordinateTransform.gcj02ToWgs84(lat: lat, lon: lon)
        }
    }
}

enum MapProviderCatalog {
    static let systemProviders: [MapProvider] = [
        MapProvider(
            id: .appleStandard,
            name: "Apple 地图（标准）",
            shortName: "Apple 地图",
            subtitle: "系统原生矢量 · 深色自适应",
            attribution: "",
            symbolName: "map",
            kind: .appleStandard
        ),
        MapProvider(
            id: .appleHybrid,
            name: "Apple 地图（卫星混合）",
            shortName: "Apple 卫星",
            subtitle: "系统原生卫星影像与路网标注",
            attribution: "",
            symbolName: "globe.asia.australia.fill",
            kind: .appleHybrid
        ),
    ]

    static let thirdPartyProviders: [MapProvider] = [
        MapProvider(
            id: .amapStandard,
            name: "高德地图（街道）",
            shortName: "高德地图",
            subtitle: "国内高速高清 · 自动 GCJ-02 纠偏",
            attribution: "© 高德地图",
            symbolName: "map.fill",
            kind: .tileOverlay(TileOverlaySpec(
                urlTemplate: "https://webrd0{s}.is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=2&style=8&x={x}&y={y}&z={z}",
                darkURLTemplate: nil,
                subdomains: ["1", "2", "3", "4"],
                minZoom: 1,
                maxZoom: 18,
                coordinateSystem: .gcj02
            ))
        ),
        MapProvider(
            id: .amapSatellite,
            name: "高德地图（卫星）",
            shortName: "高德卫星",
            subtitle: "国内高清卫星 · 自动 GCJ-02 纠偏",
            attribution: "© 高德地图",
            symbolName: "globe.asia.australia",
            kind: .tileOverlay(TileOverlaySpec(
                urlTemplate: "https://webst0{s}.is.autonavi.com/appmaptile?style=6&x={x}&y={y}&z={z}",
                darkURLTemplate: nil,
                subdomains: ["1", "2", "3", "4"],
                minZoom: 1,
                maxZoom: 18,
                coordinateSystem: .gcj02
            ))
        ),
        MapProvider(
            id: .osmStandard,
            name: "OpenStreetMap",
            shortName: "OpenStreetMap",
            subtitle: "开源全球街道 · WGS-84 无偏移",
            attribution: "© OpenStreetMap contributors",
            symbolName: "globe",
            kind: .tileOverlay(TileOverlaySpec(
                urlTemplate: "https://tile.openstreetmap.org/{z}/{x}/{y}.png",
                darkURLTemplate: nil,
                subdomains: [],
                minZoom: 0,
                maxZoom: 19,
                coordinateSystem: .wgs84
            ))
        ),
        MapProvider(
            id: .cartoVoyager,
            name: "CARTO 现代地图",
            shortName: "CARTO",
            subtitle: "精致底图 · 跟随系统浅色/深色",
            attribution: "© CARTO · © OpenStreetMap",
            symbolName: "sparkles",
            kind: .tileOverlay(TileOverlaySpec(
                urlTemplate: "https://{s}.basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}@2x.png",
                darkURLTemplate: "https://{s}.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}@2x.png",
                subdomains: ["a", "b", "c", "d"],
                minZoom: 0,
                maxZoom: 19,
                coordinateSystem: .wgs84
            ))
        ),
        MapProvider(
            id: .googleStandard,
            name: "Google 地图",
            shortName: "Google 地图",
            subtitle: "全球街道地标 · 需可访问 Google",
            attribution: "© Google",
            symbolName: "map.circle",
            kind: .tileOverlay(TileOverlaySpec(
                urlTemplate: "https://mt{s}.google.com/vt/lyrs=m&hl=zh-CN&x={x}&y={y}&z={z}&scale=2",
                darkURLTemplate: nil,
                subdomains: ["0", "1", "2", "3"],
                minZoom: 0,
                maxZoom: 20,
                coordinateSystem: .gcj02
            ))
        ),
        MapProvider(
            id: .esriImagery,
            name: "Esri 卫星影像",
            shortName: "Esri 卫星",
            subtitle: "全球高清卫星 · WGS-84 免 Key",
            attribution: "© Esri · Maxar",
            symbolName: "camera.aperture",
            kind: .tileOverlay(TileOverlaySpec(
                urlTemplate: "https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}",
                darkURLTemplate: nil,
                subdomains: [],
                minZoom: 0,
                maxZoom: 18,
                coordinateSystem: .wgs84
            ))
        ),
    ]

    static let builtInProviders: [MapProvider] = systemProviders + thirdPartyProviders
    static let defaultProvider: MapProvider = thirdPartyProviders[0] // 高德地图（街道）

    static func customProvider(from config: CustomMapProviderConfig) -> MapProvider {
        MapProvider(
            id: .custom,
            name: config.name,
            shortName: config.name,
            subtitle: config.coordinateSystem == .gcj02 ? "自定义瓦片 · GCJ-02 纠偏" : "自定义瓦片 · WGS-84",
            attribution: "自定义地图源 · \(config.name)",
            symbolName: "slider.horizontal.3",
            kind: .tileOverlay(TileOverlaySpec(
                urlTemplate: config.urlTemplate,
                darkURLTemplate: nil,
                subdomains: config.subdomains,
                minZoom: 0,
                maxZoom: config.maxZoom,
                coordinateSystem: config.coordinateSystem
            ))
        )
    }

    static func provider(for id: MapProviderID, customConfig: CustomMapProviderConfig?) -> MapProvider {
        if id == .custom, let customConfig {
            return customProvider(from: customConfig)
        }
        return builtInProviders.first { $0.id == id } ?? defaultProvider
    }

    static func resolveStored(providerIDRaw: String?, customDict: [String: Any]?) -> (provider: MapProvider, customConfig: CustomMapProviderConfig?) {
        let custom = customDict.flatMap(CustomMapProviderConfig.fromDictionary)
        let id = providerIDRaw.flatMap(MapProviderID.init(rawValue:)) ?? .amapStandard
        return (provider(for: id, customConfig: custom), custom)
    }
}

enum NominatimSearchParser {
    private static func parseDouble(_ value: Any?) -> Double? {
        if let str = value as? String {
            return Double(str.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nonBoolDouble(value)
    }

    static func parse(data: Data, fallbackQuery: String) -> [SearchResultItem] {
        guard !data.isEmpty,
              let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        let cleanedFallback = fallbackQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.prefix(6).compactMap { entry in
            guard let lat = parseDouble(entry["lat"]),
                  let lon = parseDouble(entry["lon"]),
                  LocationUILogic.isValidCoordinate(lat: lat, lon: lon) else {
                return nil
            }
            let displayName = (entry["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawName = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let parts = displayName
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let name: String
            if !rawName.isEmpty {
                name = rawName
            } else if let first = parts.first {
                name = first
            } else if !cleanedFallback.isEmpty {
                name = cleanedFallback
            } else {
                name = "未知地点"
            }
            let detail: String
            if parts.count > 1 {
                let tail = (parts.first == name) ? Array(parts.dropFirst()) : parts
                detail = tail.prefix(4).joined(separator: " · ")
            } else {
                detail = ""
            }
            return SearchResultItem(
                name: String(name.prefix(160)),
                detail: String(detail.prefix(200)),
                lat: lat,
                lon: lon
            )
        }
    }
}

/// Converts between GCJ-02 (used by Amap/Gaode in mainland China) and WGS-84 (standard GPS / locationd).
enum ChinaCoordinateTransform {
    private static let a = 6378245.0
    private static let ee = 0.00669342162296594323

    /// Returns true for mainland China, excluding Hong Kong, Macau, and Taiwan where GCJ-02 shift does not apply.
    static func isInMainlandChina(lat: Double, lon: Double) -> Bool {
        guard lat.isFinite, lon.isFinite,
              (18.0...53.6).contains(lat), (73.5...135.1).contains(lon) else { return false }
        // Exclude Hong Kong
        if (22.13...22.56).contains(lat), (113.82...114.45).contains(lon) { return false }
        // Exclude Macau
        if (22.10...22.22).contains(lat), (113.52...113.60).contains(lon) { return false }
        // Exclude Taiwan
        if (21.80...25.40).contains(lat), (119.30...122.10).contains(lon) { return false }
        return true
    }

    static func wgs84ToGcj02(lat: Double, lon: Double) -> (lat: Double, lon: Double) {
        guard isInMainlandChina(lat: lat, lon: lon) else { return (lat, lon) }
        let d = delta(lat: lat, lon: lon)
        return (
            min(90.0, max(-90.0, lat + d.lat)),
            min(180.0, max(-180.0, lon + d.lon))
        )
    }

    /// Iterative inverse of wgs84ToGcj02 (sub-centimeter round-trip accuracy, oscillation-free near borders).
    static func gcj02ToWgs84(lat: Double, lon: Double) -> (lat: Double, lon: Double) {
        guard isInMainlandChina(lat: lat, lon: lon) else { return (lat, lon) }
        var wLat = lat
        var wLon = lon
        for _ in 0..<10 {
            let d = delta(lat: wLat, lon: wLon)
            let dLat = (wLat + d.lat) - lat
            let dLon = (wLon + d.lon) - lon
            wLat -= dLat
            wLon -= dLon
            if abs(dLat) < 1e-10 && abs(dLon) < 1e-10 { break }
        }
        guard wLat.isFinite, wLon.isFinite else { return (lat, lon) }
        return (
            min(90.0, max(-90.0, wLat)),
            min(180.0, max(-180.0, wLon))
        )
    }

    private static func delta(lat: Double, lon: Double) -> (lat: Double, lon: Double) {
        let dLatRaw = transformLat(x: lon - 105.0, y: lat - 35.0)
        let dLonRaw = transformLon(x: lon - 105.0, y: lat - 35.0)
        let radLat = lat / 180.0 * Double.pi
        var magic = sin(radLat)
        magic = 1.0 - ee * magic * magic
        let sqrtMagic = sqrt(magic)
        let dLat = (dLatRaw * 180.0) / ((a * (1.0 - ee)) / (magic * sqrtMagic) * Double.pi)
        let dLon = (dLonRaw * 180.0) / (a / sqrtMagic * cos(radLat) * Double.pi)
        return (dLat, dLon)
    }

    private static func transformLat(x: Double, y: Double) -> Double {
        var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * Double.pi) + 20.0 * sin(2.0 * x * Double.pi)) * 2.0 / 3.0
        ret += (20.0 * sin(y * Double.pi) + 40.0 * sin(y / 3.0 * Double.pi)) * 2.0 / 3.0
        ret += (160.0 * sin(y / 12.0 * Double.pi) + 320.0 * sin(y * Double.pi / 30.0)) * 2.0 / 3.0
        return ret
    }

    private static func transformLon(x: Double, y: Double) -> Double {
        var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
        ret += (20.0 * sin(6.0 * x * Double.pi) + 20.0 * sin(2.0 * x * Double.pi)) * 2.0 / 3.0
        ret += (20.0 * sin(x * Double.pi) + 40.0 * sin(x / 3.0 * Double.pi)) * 2.0 / 3.0
        ret += (150.0 * sin(x / 12.0 * Double.pi) + 300.0 * sin(x / 30.0 * Double.pi)) * 2.0 / 3.0
        return ret
    }
}

/// Parses Amap (高德), Apple Maps, Google Maps, and OpenStreetMap share links or pasted share snippets.
enum MapShareLinkParser {
    private static let urlRegex = try! NSRegularExpression(pattern: #"https?://[^\s\u3000<>"'）】」』》]+"#)
    private static let atCoordRegex = try! NSRegularExpression(pattern: #"@([+-]?\d+(?:\.\d+)?),([+-]?\d+(?:\.\d+)?)"#)
    private static let googleBangRegex = try! NSRegularExpression(pattern: #"!3d([+-]?\d+(?:\.\d+)?)!4d([+-]?\d+(?:\.\d+)?)"#)
    private static let googlePlaceRegex = try! NSRegularExpression(pattern: #"/maps/place/([^/@?#]+)"#)
    private static let osmMapFragmentRegex = try! NSRegularExpression(pattern: #"map=\d+(?:\.\d+)?/([+-]?\d+(?:\.\d+)?)/([+-]?\d+(?:\.\d+)?)"#)
    private static let htmlLatLonRegex = try! NSRegularExpression(pattern: #""lat"\s*:\s*"?([+-]?\d+(?:\.\d+)?)"?[^\}]{0,120}"(?:lon|lng|longitude)"\s*:\s*"?([+-]?\d+(?:\.\d+)?)"?"#)
    private static let htmlLonLatRegex = try! NSRegularExpression(pattern: #""(?:lon|lng|longitude)"\s*:\s*"?([+-]?\d+(?:\.\d+)?)"?[^\}]{0,120}"lat"\s*:\s*"?([+-]?\d+(?:\.\d+)?)"?"#)
    private static let htmlLocationRegex = try! NSRegularExpression(pattern: #""location"\s*:\s*"([+-]?\d+(?:\.\d+)?),([+-]?\d+(?:\.\d+)?)""#)
    private static let htmlNameRegex = try! NSRegularExpression(pattern: #""(?:name|poiname|title)"\s*:\s*"([^"\\]{1,120})""#)
    private static let coordWithOptionalLabelRegex = try! NSRegularExpression(pattern: #"^(?:loc:)?([+-]?\d+(?:\.\d+)?)\s*,\s*([+-]?\d+(?:\.\d+)?)(?:\s*\(([^)]{1,120})\))?$"#, options: [.caseInsensitive])

    static let allowedAmapHosts: Set<String> = [
        "surl.amap.com", "uri.amap.com", "ditu.amap.com",
        "m.amap.com", "www.amap.com", "amap.com", "wb.amap.com",
    ]

    private static let allowedGoogleRoots: Set<String> = [
        "google.com", "google.cn", "google.co.jp", "google.co.uk",
        "google.com.hk", "google.com.tw", "google.de", "google.fr",
        "google.ca", "google.com.au", "google.com.sg", "google.co.kr",
    ]

    private static func isSafeDNSName(_ lower: String) -> Bool {
        guard !lower.isEmpty, lower.count <= 253,
              !lower.hasPrefix("."), !lower.hasSuffix("."),
              !lower.contains("..") else { return false }
        return lower.utf8.allSatisfy { b in
            (b >= 48 && b <= 57) || (b >= 97 && b <= 122) || b == 45 || b == 46
        }
    }

    static func isAllowedAmapHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        guard isSafeDNSName(lower) else { return false }
        return allowedAmapHosts.contains(lower) || lower.hasSuffix(".amap.com")
    }

    static func isAllowedGoogleMapsHost(_ host: String, path: String) -> Bool {
        let lower = host.lowercased()
        guard isSafeDNSName(lower) else { return false }
        for root in allowedGoogleRoots {
            if lower == "maps.\(root)" || lower == "ditu.\(root)" {
                return true
            }
            if (lower == root || lower == "www.\(root)") && path.hasPrefix("/maps") {
                return true
            }
        }
        return false
    }

    static func isAllowedOpenStreetMapHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "openstreetmap.org" || lower == "www.openstreetmap.org"
    }

    static func extractFirstURL(from text: String) -> (url: URL, surroundingName: String?)? {
        let ns = text as NSString
        guard let match = urlRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        var raw = ns.substring(with: match.range)
        while let last = raw.last {
            if ".,;!?。，；！？".contains(last) {
                raw.removeLast()
            } else if last == ")" && raw.filter({ $0 == ")" }).count > raw.filter({ $0 == "(" }).count {
                raw.removeLast()
            } else if last == "]" && raw.filter({ $0 == "]" }).count > raw.filter({ $0 == "[" }).count {
                raw.removeLast()
            } else if last == "}" && raw.filter({ $0 == "}" }).count > raw.filter({ $0 == "{" }).count {
                raw.removeLast()
            } else {
                break
            }
        }
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else {
            return nil
        }
        let prefix = ns.substring(to: match.range.location)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let extractedName = extractNameFromSharePrefix(prefix)
        return (url, extractedName)
    }

    private static func extractNameFromSharePrefix(_ prefix: String) -> String? {
        guard !prefix.isEmpty else { return nil }
        var cleaned = prefix
        for marker in ["发现了这个地点：", "发现了这个地点:", "分享的位置：", "分享的位置:", "【", "「"] {
            if let range = cleaned.range(of: marker) {
                cleaned = String(cleaned[range.upperBound...])
            }
        }
        cleaned = cleaned
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "】」』：:,-—([")))
        if cleaned.isEmpty || cleaned.count > 80 { return nil }
        return cleaned
    }

    static func parseShareText(_ text: String) -> ShareLinkParseResult? {
        guard let (url, fallbackName) = extractFirstURL(from: text) else { return nil }
        return parseURL(url, fallbackName: fallbackName)
    }

    static func parseURL(_ url: URL, fallbackName: String? = nil) -> ShareLinkParseResult {
        guard let host = url.host?.lowercased() else { return .unsupportedLink }

        if isAllowedAmapHost(host) {
            if let parsed = parseAmapURL(url, fallbackName: fallbackName) {
                return parsed
            }
            var httpsURL = url
            if var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                if comps.scheme?.lowercased() == "http" {
                    comps.scheme = "https"
                }
                comps.user = nil
                comps.password = nil
                if let sanitized = comps.url { httpsURL = sanitized }
            }
            return .needsRedirectResolution(url: httpsURL, fallbackName: fallbackName)
        }

        if host == "maps.apple.com" {
            if let parsed = parseAppleMapsURL(url, fallbackName: fallbackName) {
                return parsed
            }
            return .unsupportedLink
        }

        if isAllowedGoogleMapsHost(host, path: url.path) {
            if let parsed = parseGoogleMapsURL(url, fallbackName: fallbackName) {
                return parsed
            }
            return .unsupportedLink
        }

        if isAllowedOpenStreetMapHost(host) {
            if let parsed = parseOpenStreetMapURL(url, fallbackName: fallbackName) {
                return parsed
            }
            return .unsupportedLink
        }

        return .unsupportedLink
    }

    static func parseResolvedAmap(finalURL: URL, htmlBody: String?, fallbackName: String?) -> ShareLinkParseResult? {
        if let direct = parseAmapURL(finalURL, fallbackName: fallbackName) {
            return direct
        }
        guard let htmlBody, !htmlBody.isEmpty else { return nil }
        let ns = htmlBody as NSString
        let range = NSRange(location: 0, length: min(ns.length, 250_000))

        var foundLat: Double?
        var foundLon: Double?

        if let m = htmlLocationRegex.firstMatch(in: htmlBody, range: range),
           let lon = Double(ns.substring(with: m.range(at: 1))),
           let lat = Double(ns.substring(with: m.range(at: 2))),
           LocationUILogic.isValidCoordinate(lat: lat, lon: lon) {
            foundLat = lat
            foundLon = lon
        } else if let m = htmlLatLonRegex.firstMatch(in: htmlBody, range: range),
                  let lat = Double(ns.substring(with: m.range(at: 1))),
                  let lon = Double(ns.substring(with: m.range(at: 2))),
                  LocationUILogic.isValidCoordinate(lat: lat, lon: lon) {
            foundLat = lat
            foundLon = lon
        } else if let m = htmlLonLatRegex.firstMatch(in: htmlBody, range: range),
                  let lon = Double(ns.substring(with: m.range(at: 1))),
                  let lat = Double(ns.substring(with: m.range(at: 2))),
                  LocationUILogic.isValidCoordinate(lat: lat, lon: lon) {
            foundLat = lat
            foundLon = lon
        }

        guard let lat = foundLat, let lon = foundLon else { return nil }
        var name = fallbackName
        if name == nil, let m = htmlNameRegex.firstMatch(in: htmlBody, range: range) {
            let candidate = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty { name = candidate }
        }
        return makeAmapResult(gcjLat: lat, gcjLon: lon, name: name)
    }

    private static func parseAmapURL(_ url: URL, fallbackName: String?) -> ShareLinkParseResult? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = comps.queryItems ?? []
        func param(_ keys: [String]) -> String? {
            for k in keys {
                if let v = items.first(where: { $0.name.lowercased() == k })?.value, !v.isEmpty {
                    return v.removingPercentEncoding ?? v
                }
            }
            return nil
        }

        var name = param(["name", "poiname", "title", "addr"]) ?? fallbackName

        // 1. Explicit lat & lon / lng params
        if let latStr = param(["lat", "latitude"]), let lonStr = param(["lon", "lng", "longitude"]),
           let lat = Double(latStr), let lon = Double(lonStr),
           LocationUILogic.isValidCoordinate(lat: lat, lon: lon) {
            return makeAmapResult(gcjLat: lat, gcjLon: lon, name: name)
        }

        // 2. position=lon,lat or location=lon,lat (Amap URI standard: longitude first)
        if let pos = param(["position", "location", "center"]) {
            let parts = pos.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            if parts.count >= 2, let lon = Double(parts[0]), let lat = Double(parts[1]),
               LocationUILogic.isValidCoordinate(lat: lat, lon: lon) {
                return makeAmapResult(gcjLat: lat, gcjLon: lon, name: name)
            }
        }

        // 3. p=poiid,lat,lon,name (wb.amap.com redirect format)
        if let pVal = param(["p"]) {
            let parts = pVal.split(separator: ",", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
            if parts.count >= 3, let first = Double(parts[1]), let second = Double(parts[2]) {
                let (lat, lon) = resolveLatLonOrder(first, second)
                if LocationUILogic.isValidCoordinate(lat: lat, lon: lon) {
                    if name == nil, parts.count >= 4 {
                        let joined = parts.dropFirst(3).joined(separator: ",").trimmingCharacters(in: .whitespaces)
                        if !joined.isEmpty { name = joined }
                    }
                    return makeAmapResult(gcjLat: lat, gcjLon: lon, name: name)
                }
            }
        }

        // 4. q=lat,lon or q=lat,lon,name (wb.amap.com/?q=lat,lon,name)
        if let qVal = param(["q"]) {
            let parts = qVal.split(separator: ",", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
            if parts.count >= 2, let first = Double(parts[0]), let second = Double(parts[1]) {
                let (lat, lon) = resolveLatLonOrder(first, second)
                if LocationUILogic.isValidCoordinate(lat: lat, lon: lon) {
                    if name == nil, parts.count >= 3 {
                        let joined = parts.dropFirst(2).joined(separator: ",").trimmingCharacters(in: .whitespaces)
                        if !joined.isEmpty { name = joined }
                    }
                    return makeAmapResult(gcjLat: lat, gcjLon: lon, name: name)
                }
            }
        }

        // 5. Path @lon,lat or @lat,lon
        let fullStr = url.absoluteString
        let ns = fullStr as NSString
        if let m = atCoordRegex.firstMatch(in: fullStr, range: NSRange(location: 0, length: ns.length)),
           let a = Double(ns.substring(with: m.range(at: 1))),
           let b = Double(ns.substring(with: m.range(at: 2))) {
            let (lat, lon) = resolveLatLonOrder(a, b)
            if LocationUILogic.isValidCoordinate(lat: lat, lon: lon) {
                return makeAmapResult(gcjLat: lat, gcjLon: lon, name: name)
            }
        }

        return nil
    }

    private static func resolveLatLonOrder(_ a: Double, _ b: Double) -> (Double, Double) {
        // If first number exceeds latitude bounds (e.g. 116.39, 39.90), it is lon,lat.
        if abs(a) > 90 && abs(b) <= 90 { return (b, a) }
        // Inside China, lon is ~73..135 while lat is ~18..54.
        if a > 60 && b >= 0 && b <= 60 { return (b, a) }
        return (a, b)
    }

    private static func makeAmapResult(gcjLat: Double, gcjLon: Double, name: String?) -> ShareLinkParseResult {
        let converted = ChinaCoordinateTransform.isInMainlandChina(lat: gcjLat, lon: gcjLon)
        let finalCoords: (lat: Double, lon: Double) = converted
            ? ChinaCoordinateTransform.gcj02ToWgs84(lat: gcjLat, lon: gcjLon)
            : (lat: gcjLat, lon: gcjLon)
        let title = (name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? String(name!.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
            : "高德分享位置"
        let roundedLat = Double(String(format: "%.6f", finalCoords.lat)) ?? finalCoords.lat
        let roundedLon = Double(String(format: "%.6f", finalCoords.lon)) ?? finalCoords.lon
        return .parsed(
            point: LocationPoint(lat: roundedLat, lon: roundedLon, name: title),
            convertedFromGCJ02: converted,
            source: "高德地图"
        )
    }

    private static func parseCoordPairWithLabel(_ raw: String) -> (lat: Double, lon: Double, label: String?)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = trimmed as NSString
        guard let m = coordWithOptionalLabelRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              let lat = Double(ns.substring(with: m.range(at: 1))),
              let lon = Double(ns.substring(with: m.range(at: 2))),
              LocationUILogic.isValidCoordinate(lat: lat, lon: lon) else {
            return nil
        }
        var label: String?
        if m.range(at: 3).location != NSNotFound {
            let candidate = ns.substring(with: m.range(at: 3))
                .replacingOccurrences(of: "+", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty { label = candidate }
        }
        return (lat, lon, label)
    }

    private static func parseAppleMapsURL(_ url: URL, fallbackName: String?) -> ShareLinkParseResult? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = comps.queryItems ?? []
        func param(_ keys: [String]) -> String? {
            for k in keys {
                if let v = items.first(where: { $0.name.lowercased() == k })?.value, !v.isEmpty {
                    return v
                }
            }
            return nil
        }
        var parsed: (lat: Double, lon: Double, label: String?)?
        var usedQForCoords = false
        for key in ["ll", "coordinate", "sll", "daddr", "q"] {
            if let val = param([key]), let pair = parseCoordPairWithLabel(val) {
                parsed = pair
                usedQForCoords = (key == "q")
                break
            }
        }
        guard let coord = parsed else { return nil }
        let nameParam = usedQForCoords ? param(["name", "address"]) : param(["q", "name", "address"])
        let name = nameParam ?? coord.label ?? fallbackName ?? "Apple 地图位置"
        return .parsed(
            point: LocationPoint(lat: coord.lat, lon: coord.lon, name: String(name.prefix(160))),
            convertedFromGCJ02: false,
            source: "Apple 地图"
        )
    }

    private static func parseGoogleMapsURL(_ url: URL, fallbackName: String?) -> ShareLinkParseResult? {
        let str = url.absoluteString
        let ns = str as NSString
        let range = NSRange(location: 0, length: ns.length)

        var coords: (Double, Double)?
        var queryLabel: String?
        if let m = googleBangRegex.firstMatch(in: str, range: range),
           let lat = Double(ns.substring(with: m.range(at: 1))),
           let lon = Double(ns.substring(with: m.range(at: 2))),
           LocationUILogic.isValidCoordinate(lat: lat, lon: lon) {
            coords = (lat, lon)
        } else if let m = atCoordRegex.firstMatch(in: str, range: range),
                  let lat = Double(ns.substring(with: m.range(at: 1))),
                  let lon = Double(ns.substring(with: m.range(at: 2))),
                  LocationUILogic.isValidCoordinate(lat: lat, lon: lon) {
            coords = (lat, lon)
        } else if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let items = comps.queryItems ?? []
            for key in ["q", "query", "ll", "center", "destination", "daddr"] {
                if let val = items.first(where: { $0.name.lowercased() == key })?.value,
                   let pair = parseCoordPairWithLabel(val) {
                    coords = (pair.lat, pair.lon)
                    queryLabel = pair.label
                    break
                }
            }
        }
        guard let (lat, lon) = coords else { return nil }

        var placeName: String?
        if let m = googlePlaceRegex.firstMatch(in: url.path, range: NSRange(location: 0, length: (url.path as NSString).length)) {
            let rawSeg = (url.path as NSString).substring(with: m.range(at: 1))
            let decoded = rawSeg.replacingOccurrences(of: "+", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !decoded.isEmpty && parseCoordPairWithLabel(decoded) == nil {
                placeName = decoded
            }
        }
        let title = queryLabel ?? placeName ?? fallbackName ?? "Google 地图位置"
        return .parsed(
            point: LocationPoint(lat: lat, lon: lon, name: String(title.prefix(160))),
            convertedFromGCJ02: false,
            source: "Google 地图"
        )
    }

    private static func parseOpenStreetMapURL(_ url: URL, fallbackName: String?) -> ShareLinkParseResult? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = comps.queryItems ?? []
        func param(_ name: String) -> String? {
            items.first(where: { $0.name.lowercased() == name })?.value
        }

        var coords: (Double, Double)?
        if let latStr = param("mlat"), let lonStr = param("mlon"),
           let lat = Double(latStr), let lon = Double(lonStr),
           LocationUILogic.isValidCoordinate(lat: lat, lon: lon) {
            coords = (lat, lon)
        } else if let latStr = param("lat"), let lonStr = param("lon"),
                  let lat = Double(latStr), let lon = Double(lonStr),
                  LocationUILogic.isValidCoordinate(lat: lat, lon: lon) {
            coords = (lat, lon)
        } else if let frag = comps.fragment {
            let ns = frag as NSString
            if let m = osmMapFragmentRegex.firstMatch(in: frag, range: NSRange(location: 0, length: ns.length)),
               let lat = Double(ns.substring(with: m.range(at: 1))),
               let lon = Double(ns.substring(with: m.range(at: 2))),
               LocationUILogic.isValidCoordinate(lat: lat, lon: lon) {
                coords = (lat, lon)
            }
        }
        guard let (lat, lon) = coords else { return nil }
        let title = fallbackName ?? "OpenStreetMap 位置"
        return .parsed(
            point: LocationPoint(lat: lat, lon: lon, name: String(title.prefix(160))),
            convertedFromGCJ02: false,
            source: "OpenStreetMap"
        )
    }
}

enum LocationUILogic {
    static let privacyDisclosure = "地图与搜索由系统 Apple 地图提供；支持直接粘贴高德 / 苹果 / Google / OSM 分享链接。"
    static let invalidCoordinateError = "请输入有效坐标：纬度 −90～90，经度 −180～180。"

    static func disclosureText(mapProvider: MapProvider, searchEngine: MapSearchEngine) -> String {
        if !mapProvider.usesTileOverlay && searchEngine == .appleMaps {
            return privacyDisclosure
        }
        let coordHint = mapProvider.coordinateSystem == .gcj02 ? "（已自动纠偏）" : ""
        return "底图：\(mapProvider.shortName)\(coordHint) · 搜索：\(searchEngine.shortName)；支持粘贴高德 / 苹果 / Google / OSM 分享链接。"
    }

    private static let decimalRegex = try! NSRegularExpression(pattern: #"^[+-]?(?:\d+(?:\.\d*)?|\.\d+)$"#)
    private static let splitRegex = try! NSRegularExpression(pattern: #"\s*[,;]\s*|\s+"#)
    private static let degreeRegex = try! NSRegularExpression(pattern: #"[°′″]"#)
    private static let digitRegex = try! NSRegularExpression(pattern: #"\d"#)
    private static let coordLikeRegex = try! NSRegularExpression(
        pattern: #"^[\d.,;\s+\-()\[\]°'"′″NSEW]+$"#,
        options: [.caseInsensitive]
    )

    static func isValidCoordinate(lat: Double, lon: Double) -> Bool {
        lat.isFinite && lon.isFinite && (-90...90).contains(lat) && (-180...180).contains(lon)
    }

    static func normalizeCoord(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "–", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isDecimal(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return decimalRegex.firstMatch(in: text, range: range) != nil
    }

    static func validateFields(latText: String, lonText: String, currentSelection: LocationPoint) -> LocationPoint? {
        let latNorm = normalizeCoord(latText)
        let lonNorm = normalizeCoord(lonText)
        guard isDecimal(latNorm), isDecimal(lonNorm),
              let rawLat = Double(latNorm), let rawLon = Double(lonNorm),
              isValidCoordinate(lat: rawLat, lon: rawLon) else {
            return nil
        }
        let latFormattedRaw = String(format: "%.6f", rawLat)
        let lonFormattedRaw = String(format: "%.6f", rawLon)
        guard var roundedLat = Double(latFormattedRaw), var roundedLon = Double(lonFormattedRaw) else { return nil }
        if roundedLat == 0 { roundedLat = 0 }
        if roundedLon == 0 { roundedLon = 0 }
        let latFormatted = String(format: "%.6f", roundedLat)
        let lonFormatted = String(format: "%.6f", roundedLon)
        let same = latFormatted == currentSelection.formattedLat && lonFormatted == currentSelection.formattedLon
        return LocationPoint(lat: roundedLat, lon: roundedLon, name: same ? currentSelection.name : "坐标选点")
    }

    static func classifySearchQuery(_ rawQuery: String) -> SearchQueryIntent {
        let query = String(rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        if query.isEmpty { return .empty }

        // 1. Check pasted map share link (Amap / Apple Maps / Google Maps) first
        if let linkResult = MapShareLinkParser.parseShareText(query) {
            return .mapLink(linkResult)
        }

        // 2. Local coordinate parsing
        let normalized = normalizeCoord(query)
        let ns = normalized as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        var parts: [String] = []
        var cursor = 0
        for match in splitRegex.matches(in: normalized, range: fullRange) {
            parts.append(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            cursor = match.range.location + match.range.length
        }
        parts.append(ns.substring(from: cursor))

        if parts.count == 2 && parts.allSatisfy(isDecimal) {
            if let lat = Double(parts[0]), let lon = Double(parts[1]), isValidCoordinate(lat: lat, lon: lon) {
                return .localCoordinate(lat: lat, lon: lon)
            }
            return .outOfRangeCoordinate
        }

        let hasDegree = degreeRegex.firstMatch(in: normalized, range: fullRange) != nil
        let hasDigit = digitRegex.firstMatch(in: normalized, range: fullRange) != nil
        let onlyCoordChars = coordLikeRegex.firstMatch(in: normalized, range: fullRange) != nil
        if (parts.count > 1 || hasDegree) && hasDigit && onlyCoordChars {
            return .malformedCoordinate
        }

        return .placeName(String(query.prefix(200)))
    }

    static func initialStatus(for selection: LocationPoint, lastOperation: [String: Any]?) -> StatusMessage {
        guard let last = lastOperation else {
            return StatusMessage(title: "尚未应用", detail: "选点不会立即更改系统定位。", tone: .neutral)
        }
        let action = last["action"] as? String
        let lat = nonBoolDouble(last["lat"])
        let lon = nonBoolDouble(last["lon"])
        if action == "applied", let lat, let lon,
           abs(lat - selection.lat) < 1e-6 && abs(lon - selection.lon) < 1e-6 {
            return StatusMessage(title: "上次操作：已应用此位置", detail: "重启后请在地图中验证实际定位。", tone: .neutral)
        }
        if action == "restored" {
            return StatusMessage(title: "上次操作：已恢复定位", detail: "当前选点尚未应用。", tone: .neutral)
        }
        return StatusMessage(title: "尚未应用", detail: "当前选点尚未写入系统。", tone: .neutral)
    }

    static func sortSavedPlaces(_ places: [SavedPlace]) -> [SavedPlace] {
        let favorites = places.filter { $0.isFavorite }
        let others = places.filter { !$0.isFavorite }
        return favorites + others
    }

    static func mergeSavedPlace(_ places: [SavedPlace], inserting point: LocationPoint, recentLimit: Int = 6) -> [SavedPlace] {
        var remaining = places
        let existingIndex = remaining.firstIndex { $0.matchesCoordinate(point) }
        let updated: SavedPlace
        if let idx = existingIndex {
            var old = remaining.remove(at: idx)
            let isGeneric = (point.name == "地图选点" || point.name == "坐标选点")
            if !(isGeneric && (old.isFavorite || old.showPin)) {
                old.name = String(point.name.prefix(160))
            }
            old.lat = point.lat
            old.lon = point.lon
            updated = old
        } else {
            updated = SavedPlace(
                id: UUID().uuidString,
                lat: point.lat,
                lon: point.lon,
                name: String(point.name.prefix(160)),
                isFavorite: false,
                showPin: false
            )
        }
        remaining.insert(updated, at: 0)
        return pruneSavedPlaces(remaining, recentLimit: recentLimit)
    }

    static func toggleFavorite(in places: [SavedPlace], for point: LocationPoint, customName: String? = nil, recentLimit: Int = 6) -> ([SavedPlace], SavedPlace) {
        var next = places
        if let idx = next.firstIndex(where: { $0.matchesCoordinate(point) }) {
            next[idx].isFavorite.toggle()
            if next[idx].isFavorite {
                next[idx].showPin = true
                if let customName, !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    next[idx].name = String(customName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
                }
            }
            let item = next.remove(at: idx)
            next.insert(item, at: 0)
            return (pruneSavedPlaces(next, recentLimit: recentLimit), item)
        }
        let finalName: String
        if let customName, !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            finalName = String(customName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        } else {
            finalName = String(point.name.prefix(160))
        }
        let created = SavedPlace(
            id: UUID().uuidString,
            lat: point.lat,
            lon: point.lon,
            name: finalName,
            isFavorite: true,
            showPin: true
        )
        next.insert(created, at: 0)
        return (pruneSavedPlaces(next, recentLimit: recentLimit), created)
    }

    static func toggleFavorite(in places: [SavedPlace], id: String, recentLimit: Int = 6) -> [SavedPlace] {
        var next = places
        guard let idx = next.firstIndex(where: { $0.id == id }) else { return places }
        next[idx].isFavorite.toggle()
        if next[idx].isFavorite {
            next[idx].showPin = true
        }
        return pruneSavedPlaces(next, recentLimit: recentLimit)
    }

    static func togglePin(in places: [SavedPlace], id: String, recentLimit: Int = 6) -> [SavedPlace] {
        var next = places
        guard let idx = next.firstIndex(where: { $0.id == id }) else { return places }
        next[idx].showPin.toggle()
        return pruneSavedPlaces(next, recentLimit: recentLimit)
    }

    static func renamePlace(in places: [SavedPlace], id: String, newName: String) -> ([SavedPlace], SavedPlace?) {
        let trimmed = String(newName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        guard !trimmed.isEmpty else { return (places, nil) }
        var next = places
        guard let idx = next.firstIndex(where: { $0.id == id }) else { return (places, nil) }
        next[idx].name = trimmed
        return (next, next[idx])
    }

    static func removePlace(in places: [SavedPlace], id: String) -> [SavedPlace] {
        places.filter { $0.id != id }
    }

    private static func pruneSavedPlaces(_ places: [SavedPlace], recentLimit: Int) -> [SavedPlace] {
        let kept = places.filter { $0.isFavorite || $0.showPin }
        let ordinary = Array(places.filter { !$0.isFavorite && !$0.showPin }.prefix(recentLimit))
        return sortSavedPlaces(kept + ordinary)
    }

    static func restartOutcome(for status: Int32) -> RestartOutcome {
        switch status {
        case 0:
            return .initiated
        case -128:
            return .cancelled
        case -1743, -1744:
            return .failure("系统未允许自动重启。请点击屏幕左上角  →「重新启动…」，或在「系统设置 → 隐私与安全性 → 自动化」中允许「Mac位置修改」后重试。")
        default:
            return .failure("无法自动发起重启（错误码 \(status)）。请点击屏幕左上角  →「重新启动…」手动重启。")
        }
    }
}

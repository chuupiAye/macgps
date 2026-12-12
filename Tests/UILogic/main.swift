import Foundation

var passed = 0
func expect(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("FAIL: " + message + "\n", stderr)
        exit(1)
    }
}

func test(_ name: String, _ body: () -> Void) {
    body()
    passed += 1
    print("PASS: " + name)
}

test("Initial status reflects applied, restored, changed, and empty history") {
    let p = LocationPoint(lat: 10, lon: 20, name: "测试点")
    let applied = LocationUILogic.initialStatus(for: p, lastOperation: ["lat": 10.0, "lon": 20.0, "action": "applied"])
    expect(applied.title.hasPrefix("上次操作：已应用"), "applied status should describe history")

    let moved = LocationUILogic.initialStatus(for: LocationPoint(lat: 11, lon: 20, name: "其他"), lastOperation: ["lat": 10.0, "lon": 20.0, "action": "applied"])
    expect(moved.title == "尚未应用", "moved point should show unapplied")

    let restored = LocationUILogic.initialStatus(for: p, lastOperation: ["action": "restored"])
    expect(restored.title == "上次操作：已恢复定位", "restored status")

    let fresh = LocationUILogic.initialStatus(for: p, lastOperation: nil)
    expect(fresh.title == "尚未应用", "fresh status")
}

test("Coordinate field validation rejects invalid or empty fields") {
    let base = LocationPoint(lat: 10, lon: 20, name: "测试点")
    expect(LocationUILogic.validateFields(latText: "999", lonText: "20", currentSelection: base) == nil, "lat > 90 rejected")
    expect(LocationUILogic.validateFields(latText: "10", lonText: "", currentSelection: base) == nil, "empty lon rejected")
    expect(LocationUILogic.validateFields(latText: "abc", lonText: "20", currentSelection: base) == nil, "non-numeric rejected")
}

test("Coordinate field validation matches displayed 6-decimal rounding and naming") {
    let base = LocationPoint(lat: 10, lon: 20, name: "测试点")
    let edited = LocationUILogic.validateFields(latText: "-35.1234567", lonText: "+122.25", currentSelection: base)
    expect(edited?.lat == -35.123457 && edited?.lon == 122.25 && edited?.name == "坐标选点", "6-decimal rounding & rename")

    let unchanged = LocationUILogic.validateFields(latText: "10.000000", lonText: "20.000000", currentSelection: base)
    expect(unchanged?.name == "测试点", "unchanged coordinates preserve name")

    let unicodeMinus = LocationUILogic.validateFields(latText: "−31.2", lonText: "＋１２１．５", currentSelection: base)
    expect(unicodeMinus?.lat == -31.2 && unicodeMinus?.lon == 121.5, "unicode minus & fullwidth digits accepted")
}

test("Local coordinate queries parse locally without remote search") {
    for text in ["＋３１．２，－１２１．５", "+31.2 −121.5", "31.2; -121.5", "31.2, -121.5"] {
        expect(LocationUILogic.classifySearchQuery(text) == .localCoordinate(lat: 31.2, lon: -121.5), "local coord failed: \(text)")
    }
}

test("Out-of-range and coordinate-shaped queries never reach remote place search") {
    expect(LocationUILogic.classifySearchQuery("91,0") == .outOfRangeCoordinate, "out-of-range pair blocked")
    expect(LocationUILogic.classifySearchQuery("10 20 30") == .malformedCoordinate, "3-number sequence blocked")
    expect(LocationUILogic.classifySearchQuery("37° 25′ N, 122° 5′ W") == .malformedCoordinate, "DMS coordinate blocked")
}

test("Legitimate place names route cleanly to search") {
    expect(LocationUILogic.classifySearchQuery("  北京市朝阳区  ") == .placeName("北京市朝阳区"), "place name trimmed & routed")
}

test("GCJ-02 <-> WGS-84 transform round-trips accurately and exempts HK/Macau/Taiwan/overseas") {
    // Beijing Tiananmen WGS-84
    let wLat = 39.908722, wLon = 116.397499
    let gcj = ChinaCoordinateTransform.wgs84ToGcj02(lat: wLat, lon: wLon)
    expect(abs(gcj.lat - wLat) > 0.0005 && abs(gcj.lon - wLon) > 0.003, "mainland China shifts")
    let back = ChinaCoordinateTransform.gcj02ToWgs84(lat: gcj.lat, lon: gcj.lon)
    expect(abs(back.lat - wLat) < 1e-7 && abs(back.lon - wLon) < 1e-7, "iterative inverse accurate")

    // Exempt regions: Hong Kong, Macau, Taiwan, Cupertino
    for (lat, lon) in [(22.3193, 114.1694), (22.1987, 113.5439), (25.0330, 121.5654), (37.335556, -122.009167)] {
        let out = ChinaCoordinateTransform.gcj02ToWgs84(lat: lat, lon: lon)
        expect(out.lat == lat && out.lon == lon, "non-mainland coord unchanged: \(lat), \(lon)")
    }
}

test("Amap, Apple Maps, and Google Maps share links parse directly or request short-link resolution") {
    // 1. Direct Amap URI link (lon,lat GCJ-02 -> WGS-84)
    let amapURI = "https://uri.amap.com/marker?position=116.403874,39.914885&name=%E5%A4%A9%E5%AE%89%E9%97%A8"
    if case .mapLink(.parsed(let p, let converted, let source)) = LocationUILogic.classifySearchQuery(amapURI) {
        expect(converted && source == "高德地图" && p.name == "天安门", "Amap URI metadata")
        expect(abs(p.lat - 39.9134) < 0.002 && abs(p.lon - 116.3976) < 0.002, "Amap URI converted to WGS-84")
    } else {
        expect(false, "Amap URI should parse directly")
    }

    // 2. Amap wb redirect format p=poiid,lat,lon,name
    let amapWB = "https://wb.amap.com/?p=B00155L3N2,31.239703,121.499763,%E4%B8%9C%E6%96%B9%E6%98%8E%E7%8F%A0"
    if case .mapLink(.parsed(let p, let converted, _)) = LocationUILogic.classifySearchQuery(amapWB) {
        expect(converted && p.name == "东方明珠" && p.lat > 31.23 && p.lon < 121.50, "Amap wb format parsed")
    } else {
        expect(false, "Amap wb format should parse")
    }

    // 3. Pasted WeChat/Amap short link snippet extracts name and requests resolution
    let snippet = "我在高德地图上发现了这个地点：上海外滩 https://surl.amap.com/abc123XY"
    if case .mapLink(.needsRedirectResolution(let url, let fallbackName)) = LocationUILogic.classifySearchQuery(snippet) {
        expect(url.absoluteString == "https://surl.amap.com/abc123XY" && fallbackName == "上海外滩", "short link & prefix name extracted")
    } else {
        expect(false, "Amap short link should request redirect resolution")
    }

    // 4. HTML fallback extraction from Amap page
    let fakeHTML = #"{"name":"西湖景区","location":"120.155070,30.274085"}"#
    if case .parsed(let p, let converted, _) = MapShareLinkParser.parseResolvedAmap(
        finalURL: URL(string: "https://m.amap.com/detail/index/poiid=B001")!,
        htmlBody: fakeHTML,
        fallbackName: nil
    ) {
        expect(converted && p.name == "西湖景区" && p.lat > 30.2 && p.lon > 120.1, "HTML fallback parsed")
    } else {
        expect(false, "HTML fallback should parse")
    }

    // 5. Apple Maps & Google Maps direct links (no GCJ-02 shift)
    if case .mapLink(.parsed(let p, let converted, let source)) = LocationUILogic.classifySearchQuery("https://maps.apple.com/?ll=37.335556,-122.009167&q=Apple%20Park") {
        expect(!converted && source == "Apple 地图" && p.name == "Apple Park" && p.lat == 37.335556, "Apple Maps link parsed")
    } else {
        expect(false, "Apple Maps link should parse")
    }
    if case .mapLink(.parsed(let p, let converted, let source)) = LocationUILogic.classifySearchQuery("https://www.google.com/maps/@35.681236,139.767125,15z") {
        expect(!converted && source == "Google 地图" && p.lat == 35.681236 && p.lon == 139.767125, "Google Maps link parsed")
    } else {
        expect(false, "Google Maps link should parse")
    }
}

test("Restart status codes map cleanly to initiated, cancelled, permission guidance, and fallback") {
    expect(LocationUILogic.restartOutcome(for: 0) == .initiated, "noErr initiates restart")
    expect(LocationUILogic.restartOutcome(for: -128) == .cancelled, "user cancel handled")
    if case .failure(let msg) = LocationUILogic.restartOutcome(for: -1743) {
        expect(msg.contains("自动化") && msg.contains("重新启动"), "permission error provides manual fallback")
    } else {
        expect(false, "-1743 should report permission failure")
    }
    if case .failure(let msg) = LocationUILogic.restartOutcome(for: -600) {
        expect(msg.contains("-600") && msg.contains("重新启动"), "unknown error includes code and fallback")
    } else {
        expect(false, "-600 should report failure")
    }
}

test("Saved places support favorites, custom name on favorite, rename, map pin toggles, legacy migration, and never evict favorites") {
    let legacy = SavedPlace.fromDictionary(["lat": 31.2304, "lon": 121.4737, "name": "上海"])
    expect(legacy != nil && legacy?.isFavorite == false && legacy?.showPin == false, "legacy recent migrates cleanly")

    var places: [SavedPlace] = []
    let (afterFav, favItem) = LocationUILogic.toggleFavorite(in: places, for: LocationPoint(lat: 35.68, lon: 139.76, name: "地图选点"), customName: "东京")
    places = afterFav
    expect(places.count == 1 && favItem.isFavorite && favItem.showPin && favItem.name == "东京", "favoriting creates pinned named favorite")

    let (renamed, renamedItem) = LocationUILogic.renamePlace(in: places, id: favItem.id, newName: "  东京办公室  ")
    places = renamed
    expect(renamedItem?.name == "东京办公室", "rename trims whitespace")

    let (emptyRename, emptyItem) = LocationUILogic.renamePlace(in: places, id: favItem.id, newName: "   ")
    expect(emptyItem == nil && emptyRename.first?.name == "东京办公室", "blank rename rejected")

    places = LocationUILogic.togglePin(in: places, id: favItem.id)
    expect(places.first?.showPin == false && places.first?.isFavorite == true, "pin toggles independently")

    for i in 1...10 {
        places = LocationUILogic.mergeSavedPlace(places, inserting: LocationPoint(lat: Double(i), lon: Double(i), name: "临时点\(i)"))
    }
    expect(places.first?.name == "东京办公室" && places.first?.isFavorite == true, "favorite sorted first and never evicted")
    expect(places.filter { !$0.isFavorite && !$0.showPin }.count == 6, "ordinary recents capped at 6")

    places = LocationUILogic.removePlace(in: places, id: favItem.id)
    expect(!places.contains { $0.id == favItem.id }, "delete removes by id")
}

test("Map provider catalog resolves tiles, subdomains, dark variants, TMS {-y}, and WGS-84/GCJ-02 display coordinates") {
    expect(MapProviderCatalog.builtInProviders.count >= 8, "built-in catalog offers rich providers")
    expect(MapProviderCatalog.defaultProvider.id == .amapStandard, "default map provider is Amap street")
    expect(MapProviderCatalog.resolveStored(providerIDRaw: nil, customDict: nil).provider.id == .amapStandard, "unset stored provider falls back to Amap street")
    let amap = MapProviderCatalog.provider(for: .amapStandard, customConfig: nil)
    expect(amap.usesTileOverlay && amap.coordinateSystem == .gcj02, "Amap uses GCJ-02 tile overlay")

    if case .tileOverlay(let spec) = amap.kind {
        let u = spec.resolvedURL(x: 13520, y: 6201, z: 14, isDark: false)
        expect(u != nil && u!.absoluteString.contains("webrd0") && u!.absoluteString.contains("x=13520&y=6201&z=14"), "Amap URL expanded")
    } else {
        expect(false, "Amap must be tileOverlay")
    }

    let carto = MapProviderCatalog.provider(for: .cartoVoyager, customConfig: nil)
    expect(carto.supportsDarkTileVariant && carto.coordinateSystem == .wgs84, "CARTO supports dark tiles and WGS-84")
    if case .tileOverlay(let spec) = carto.kind {
        let light = spec.resolvedURL(x: 1, y: 2, z: 3, isDark: false)?.absoluteString ?? ""
        let dark = spec.resolvedURL(x: 1, y: 2, z: 3, isDark: true)?.absoluteString ?? ""
        expect(light.contains("/voyager/3/1/2@2x.png") && dark.contains("/dark_all/3/1/2@2x.png"), "CARTO switches light/dark URL")
    }

    // GCJ-02 provider shifts Beijing display coord and round-trips back to WGS-84 accurately
    let wLat = 39.908722, wLon = 116.397499
    let display = amap.toDisplayCoordinate(lat: wLat, lon: wLon)
    expect(abs(display.lat - wLat) > 0.0005 && abs(display.lon - wLon) > 0.003, "GCJ-02 provider shifts mainland display coord")
    let back = amap.toWGS84Coordinate(lat: display.lat, lon: display.lon)
    expect(abs(back.lat - wLat) < 1e-7 && abs(back.lon - wLon) < 1e-7, "GCJ-02 provider inverse recovers WGS-84")

    // WGS-84 provider leaves coordinates untouched
    let osm = MapProviderCatalog.provider(for: .osmStandard, customConfig: nil)
    let osmDisp = osm.toDisplayCoordinate(lat: wLat, lon: wLon)
    expect(osmDisp.lat == wLat && osmDisp.lon == wLon, "OSM keeps WGS-84 untouched")

    // TMS {-y} placeholder math: at z=3, max index = 7, y=2 -> -y = 5
    let tmsSpec = TileOverlaySpec(urlTemplate: "https://example.com/{z}/{x}/{-y}.png", darkURLTemplate: nil, subdomains: [], minZoom: 0, maxZoom: 18, coordinateSystem: .wgs84)
    expect(tmsSpec.resolvedURL(x: 4, y: 2, z: 3, isDark: false)?.absoluteString == "https://example.com/3/4/5.png", "TMS {-y} flipped correctly")
}

test("Custom map provider config validates templates, subdomains, schemes, and persists cleanly") {
    if case .failure(let err) = CustomMapProviderConfig.validated(name: "", urlTemplate: "ftp://example.com/{z}/{x}/{y}.png", subdomainsText: "", maxZoom: 18, coordinateSystem: .wgs84) {
        expect(err == .invalidScheme, "non-http scheme rejected")
    } else { expect(false, "ftp should fail") }

    if case .failure(let err) = CustomMapProviderConfig.validated(name: "Test", urlTemplate: "https://example.com/{z}/{x}.png", subdomainsText: "", maxZoom: 18, coordinateSystem: .wgs84) {
        expect(err == .missingPlaceholders, "missing {y} rejected")
    } else { expect(false, "missing {y} should fail") }

    if case .failure(let err) = CustomMapProviderConfig.validated(name: "Test", urlTemplate: "https://{s}.example.com/{z}/{x}/{y}.png", subdomainsText: "  ", maxZoom: 18, coordinateSystem: .wgs84) {
        expect(err == .missingSubdomains, "missing subdomains for {s} rejected")
    } else { expect(false, "missing subdomains should fail") }

    if case .success(let cfg) = CustomMapProviderConfig.validated(name: "  我的瓦片  ", urlTemplate: "https://{s}.tiles.example.com/{z}/{x}/{y}.png", subdomainsText: "a, b，c", maxZoom: 99, coordinateSystem: .gcj02) {
        expect(cfg.name == "我的瓦片" && cfg.subdomains == ["a", "b", "c"] && cfg.maxZoom == 22 && cfg.coordinateSystem == .gcj02, "valid custom config normalized")
        let roundTrip = CustomMapProviderConfig.fromDictionary(cfg.toDictionary())
        expect(roundTrip == cfg, "custom config dictionary round-trip")
        let resolved = MapProviderCatalog.resolveStored(providerIDRaw: MapProviderID.custom.rawValue, customDict: cfg.toDictionary())
        expect(resolved.provider.id == .custom && resolved.provider.name == "我的瓦片" && resolved.provider.coordinateSystem == .gcj02, "stored custom provider resolved")
    } else {
        expect(false, "valid custom config should succeed")
    }
}

test("Nominatim parser and provider disclosure text work cleanly") {
    let json = #"[{"name":"天安门","display_name":"天安门, 东城区, 北京市, 中国","lat":"39.908722","lon":"116.397499"},{"name":"无效点","display_name":"Bad","lat":"999","lon":"0"}]"#
    let items = NominatimSearchParser.parse(data: Data(json.utf8), fallbackQuery: "天安门")
    expect(items.count == 1 && items[0].name == "天安门" && items[0].detail.contains("北京市") && abs(items[0].lat - 39.908722) < 1e-6, "Nominatim valid item parsed and invalid skipped")

    let appleText = LocationUILogic.disclosureText(mapProvider: MapProviderCatalog.provider(for: .appleStandard, customConfig: nil), searchEngine: .appleMaps)
    expect(appleText == LocationUILogic.privacyDisclosure, "Apple Maps keeps standard disclosure")

    let amapText = LocationUILogic.disclosureText(mapProvider: MapProviderCatalog.defaultProvider, searchEngine: .nominatim)
    expect(amapText.contains("高德地图") && amapText.contains("已自动纠偏") && amapText.contains("OSM Nominatim"), "default Amap disclosure reflects active map & search")
}

test("v1.4 Beta country presets, coordinate fallback resolver, and helper response parser work accurately") {
    expect(CountryCodePreset.normalizedPreference(nil) == "AUTO", "nil defaults to AUTO")
    expect(CountryCodePreset.normalizedPreference(" jp ") == "JP", "lowercase trimmed")
    expect(CountryCodePreset.normalizedPreference("bad!") == "AUTO", "invalid falls back to AUTO")

    expect(CoordinateCountryResolver.resolve(preference: "JP", geocodedISO: "US", lat: 37.33, lon: -122.01) == "JP", "explicit preference wins")
    expect(CoordinateCountryResolver.resolve(preference: "AUTO", geocodedISO: "fr", lat: 37.33, lon: -122.01) == "FR", "geocoded ISO wins in AUTO")
    expect(CoordinateCountryResolver.resolve(preference: "AUTO", geocodedISO: nil, lat: 37.335556, lon: -122.009167) == "US", "Apple Park fallback -> US")
    expect(CoordinateCountryResolver.resolve(preference: "AUTO", geocodedISO: nil, lat: 35.6812, lon: 139.7671) == "JP", "Tokyo fallback -> JP")
    expect(CoordinateCountryResolver.resolve(preference: "AUTO", geocodedISO: nil, lat: 22.3193, lon: 114.1694) == "HK", "Hong Kong fallback -> HK")
    expect(CoordinateCountryResolver.resolve(preference: "AUTO", geocodedISO: nil, lat: 25.0330, lon: 121.5654) == "TW", "Taipei fallback -> TW")
    expect(CoordinateCountryResolver.resolve(preference: "AUTO", geocodedISO: nil, lat: 51.5074, lon: -0.1278) == "GB", "London fallback -> GB")
    expect(CoordinateCountryResolver.resolve(preference: "AUTO", geocodedISO: nil, lat: 39.9087, lon: 116.3975) == "CN", "Beijing fallback -> CN")

    expect(HelperResponseParser.parse("applied") == ParsedHelperOutcome(baseAction: "applied", country: .none), "plain applied")
    expect(HelperResponseParser.parse("applied|country_applied:US") == ParsedHelperOutcome(baseAction: "applied", country: .applied("US")), "applied with country")
    expect(HelperResponseParser.parse("applied|country_restored") == ParsedHelperOutcome(baseAction: "applied", country: .restored), "applied with country restored")
    expect(HelperResponseParser.parse("applied|country_skipped_missing") == ParsedHelperOutcome(baseAction: "applied", country: .skippedMissing), "applied skipped missing")
    expect(HelperResponseParser.parse("applied|country_error:权限受限") == ParsedHelperOutcome(baseAction: "applied", country: .error("权限受限")), "applied with country error")
    expect(HelperResponseParser.parse("restored|country_restored") == ParsedHelperOutcome(baseAction: "restored", country: .restored), "restored both")
    expect(HelperResponseParser.parse("nothing") == ParsedHelperOutcome(baseAction: "nothing", country: .none), "nothing")
    expect(HelperResponseParser.parse("unexpected") == nil, "invalid response rejected")
}

test("v1.4 Beta diagnostics parser and advice generator handle locales, GeoServices store, and Wi-Fi CN override") {
    expect(RegionDiagnosticsReader.extractRegionCode(from: "en_US") == "US", "en_US -> US")
    expect(RegionDiagnosticsReader.extractRegionCode(from: "zh_CN@rg=uszzzz") == "US", "region override -> US")
    expect(RegionDiagnosticsReader.extractRegionCode(from: "zh_CN") == "CN", "zh_CN -> CN")

    let geoPlist: [String: Any] = ["DeviceCountryCodeSourced": ["cc": "CN"]]
    let geoData = try! PropertyListSerialization.data(fromPropertyList: geoPlist, format: .binary, options: 0)
    expect(RegionDiagnosticsReader.parseGeoServicesDirectStore(geoData) == "CN", "GeoServices store parsed")

    let blockedSnap = RegionDiagnosticsSnapshot(
        localeIdentifier: "zh_CN",
        systemRegionCode: "CN",
        pepGcc: "CN",
        countrydCombined: ["CN"],
        countrydWiFi: ["CN"],
        countrydGeoIP: ["US"],
        countrydLocked: false,
        countrydPresent: true,
        geoServicesCountryCode: "CN"
    )
    let blockedAdvice = RegionDiagnosticsReader.adviceText(for: blockedSnap)
    expect(blockedAdvice.contains("Wi-Fi") && blockedAdvice.contains("pep/gcc") && blockedAdvice.contains("Apple News") && blockedAdvice.contains("高德"), "all 4 warnings surfaced")

    let readySnap = RegionDiagnosticsSnapshot(
        localeIdentifier: "en_US",
        systemRegionCode: "US",
        pepGcc: "US",
        countrydCombined: ["US"],
        countrydWiFi: ["US"],
        countrydGeoIP: ["US"],
        countrydLocked: true,
        countrydPresent: true,
        geoServicesCountryCode: "US",
        tileGroupStatus: .international,
        mapsTileReachable: true,
        siriReachable: true,
        proxyMode: .tunActive,
        osVersionString: "Version 26.2"
    )
    let readyAdvice = RegionDiagnosticsReader.adviceText(for: readySnap)
    expect(readyAdvice.contains("均已就绪"), "clean state reports ready")
}

test("v1.4.0-beta.2 pre-flight guard, proxy mode classifier, locale helper, tile group inspector, and report generator") {
    // AUTO skips locking CN when mainland China selected
    expect(CoordinateCountryResolver.effectiveSyncTarget(preference: "AUTO", geocodedISO: nil, lat: 39.9087, lon: 116.3975) == nil, "AUTO skips CN")
    expect(CoordinateCountryResolver.effectiveSyncTarget(preference: "AUTO", geocodedISO: nil, lat: 37.335556, lon: -122.009167) == "US", "AUTO syncs US")
    expect(CoordinateCountryResolver.effectiveSyncTarget(preference: "JP", geocodedISO: "CN", lat: 39.9087, lon: 116.3975) == "JP", "explicit override honored")

    // Proxy mode classification
    expect(ProxyModeClassifier.classify(httpEnabled: true, httpsEnabled: true, socksEnabled: false, pacEnabled: false, activeIPv4UtunCount: 0) == .systemProxyOnly, "HTTP without utun -> systemProxyOnly")
    expect(ProxyModeClassifier.classify(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, activeIPv4UtunCount: 1) == .tunActive, "utun only -> tunActive")
    expect(ProxyModeClassifier.classify(httpEnabled: true, httpsEnabled: true, socksEnabled: false, pacEnabled: false, activeIPv4UtunCount: 1) == .tunAndSystemProxy, "HTTP + utun -> tunAndSystemProxy")
    expect(ProxyModeClassifier.classify(httpEnabled: false, httpsEnabled: false, socksEnabled: false, pacEnabled: false, activeIPv4UtunCount: 0) == .directOrRouter, "neither -> directOrRouter")

    // Locale helper preserves UI language while switching region
    expect(RegionLocaleHelper.targetLocale(currentLocale: "zh_CN", targetRegion: "US") == "zh-Hans_US", "zh_CN -> zh-Hans_US")
    expect(RegionLocaleHelper.targetLocale(currentLocale: "zh-Hans_CN", targetRegion: "US") == "zh-Hans_US", "zh-Hans_CN -> zh-Hans_US")
    expect(RegionLocaleHelper.targetLocale(currentLocale: "zh_TW", targetRegion: "US") == "zh-Hant_US", "zh_TW -> zh-Hant_US")
    expect(RegionLocaleHelper.targetLocale(currentLocale: "zh_CN@rg=jpzzzz", targetRegion: "US") == "zh-Hans_US", "strips @rg suffix")
    expect(RegionLocaleHelper.targetLocale(currentLocale: "en_CN", targetRegion: "gb") == "en_GB", "en_CN -> en_GB")
    expect(RegionLocaleHelper.proxyRulesSnippet.contains("ls.apple.com") && RegionLocaleHelper.proxyRulesSnippet.contains("guzzoni.apple.com"), "proxy rules include maps & Siri")

    // ActiveTileGroup inspection
    expect(RegionDiagnosticsReader.inspectActiveTileGroup(data: nil) == .missing, "nil -> missing")
    expect(RegionDiagnosticsReader.inspectActiveTileGroup(data: Data("https://gspe19-cn-ssl.ls.apple.com/tile".utf8)) == .chinaAutoNavi, "CN tile detected")
    expect(RegionDiagnosticsReader.inspectActiveTileGroup(data: Data("https://gspe19-ssl.ls.apple.com/tile.vf".utf8)) == .international, "International tile detected")

    // Pre-flight guard prevents black-grid maps
    let safeProbes = NetworkProbeResults(pepGcc: "US", mapsTileReachable: true, siriReachable: true, proxyMode: .tunActive)
    expect(RegionDiagnosticsReader.assessPreflight(targetCountry: "US", probes: safeProbes) == .safe, "healthy probes pass preflight")

    let httpOnlyProbes = NetworkProbeResults(pepGcc: "US", mapsTileReachable: true, siriReachable: false, proxyMode: .systemProxyOnly)
    if case .risky(let reasons) = RegionDiagnosticsReader.assessPreflight(targetCountry: "US", probes: httpOnlyProbes) {
        expect(reasons.contains { $0.contains("TUN") }, "warns about HTTP-only proxy without TUN")
    } else {
        expect(false, "HTTP-only proxy should trigger preflight warning")
    }

    let blockedMapsProbes = NetworkProbeResults(pepGcc: "CN", mapsTileReachable: false, siriReachable: false, proxyMode: .directOrRouter)
    if case .risky(let reasons) = RegionDiagnosticsReader.assessPreflight(targetCountry: "US", probes: blockedMapsProbes) {
        expect(reasons.count >= 2 && reasons.contains { $0.contains("黑格") }, "warns about CN exit & unreachable international maps")
    } else {
        expect(false, "unreachable maps should trigger preflight warning")
    }

    // Diagnostic report formatting
    let report = RegionDiagnosticsReader.diagnosticReportText(
        for: RegionDiagnosticsSnapshot(
            localeIdentifier: "zh-Hans_US",
            systemRegionCode: "US",
            pepGcc: "US",
            countrydCombined: ["US"],
            countrydWiFi: ["US"],
            countrydGeoIP: ["US"],
            countrydLocked: true,
            countrydPresent: true,
            geoServicesCountryCode: "US",
            tileGroupStatus: .international,
            mapsTileReachable: true,
            siriReachable: true,
            pccRelayReachable: true,
            fakeIPDetected: false,
            proxyMode: .directOrRouter,
            osVersionString: "Version 26.2"
        ),
        appVersion: "1.4.0-beta.3",
        architecture: "Apple Silicon (arm64)"
    )
    expect(report.contains("1.4.0-beta.3") && report.contains("International") && report.contains("PCC Relay (apple-relay): OK"), "diagnostic report complete")
}

test("v1.4.0-beta.3 Fake-IP detection, PCC relay diagnostics, and complete Siri/PCC proxy rules") {
    expect(ProxyModeClassifier.isFakeIPv4("198.18.0.1"), "198.18.x.x is Fake-IP")
    expect(ProxyModeClassifier.isFakeIPv4("198.19.255.254"), "198.19.x.x is Fake-IP")
    expect(!ProxyModeClassifier.isFakeIPv4("198.20.0.1"), "198.20.x.x is not Fake-IP")
    expect(!ProxyModeClassifier.isFakeIPv4("17.248.171.55"), "Apple IP is not Fake-IP")
    expect(!ProxyModeClassifier.isFakeIPv4("invalid"), "malformed IP rejected")

    let rules = RegionLocaleHelper.proxyRulesSnippet
    expect(rules.contains("cp4.cloudflare.com") && rules.contains("mask.icloud.com") && rules.contains("apple-relay.mask.apple-dns.net"), "PCC & OHTTP domains included")
    expect(rules.contains("PROCESS-NAME,assistantd") && rules.contains("BlackPowderInferenceExtension") && rules.contains("fake-ip-filter"), "Clash process rules & fake-ip-filter included")

    let pccFailSnap = RegionDiagnosticsSnapshot(
        localeIdentifier: "en_US",
        systemRegionCode: "US",
        pepGcc: "US",
        countrydCombined: ["US"],
        countrydWiFi: ["US"],
        countrydGeoIP: ["US"],
        countrydLocked: true,
        countrydPresent: true,
        geoServicesCountryCode: "US",
        tileGroupStatus: .international,
        mapsTileReachable: true,
        siriReachable: true,
        pccRelayReachable: false,
        fakeIPDetected: true,
        proxyMode: .tunActive,
        osVersionString: "Version 26.2"
    )
    let pccAdvice = RegionDiagnosticsReader.adviceText(for: pccFailSnap)
    expect(pccAdvice.contains("apple-relay") && pccAdvice.contains("Fake-IP") && pccAdvice.contains("UDP"), "PCC failure and Fake-IP warnings surfaced")
}

test("v1.4.0-beta.4 polygon mainland China boundary excludes HK/Macau/TW/KR/JP/neighbors and keeps Shenzhen/Zhuhai in mainland") {
    let mainlandPoints: [(String, Double, Double)] = [
        ("Shenzhen Futian", 22.543, 114.058),
        ("Shenzhen Nanshan", 22.533, 113.930),
        ("Shenzhen Luohu", 22.548, 114.131),
        ("Shenzhen Baoan", 22.555, 113.883),
        ("Zhuhai Gongbei", 22.220, 113.550),
        ("Haikou Hainan", 20.044, 110.199),
        ("Beijing", 39.9087, 116.3975),
        ("Shanghai", 31.2304, 121.4737),
        ("Shenyang", 41.8057, 123.4315),
    ]
    for (label, lat, lon) in mainlandPoints {
        expect(ChinaCoordinateTransform.isInMainlandChina(lat: lat, lon: lon), "\(label) must be in mainland China")
        let shifted = ChinaCoordinateTransform.wgs84ToGcj02(lat: lat, lon: lon)
        expect(abs(shifted.lat - lat) > 0.0002 || abs(shifted.lon - lon) > 0.0002, "\(label) must apply GCJ-02 shift")
    }

    let nonMainlandPoints: [(String, Double, Double)] = [
        ("HK Tsim Sha Tsui", 22.297, 114.172),
        ("HK Central", 22.281, 114.158),
        ("Macau Peninsula", 22.1987, 113.5439),
        ("Taipei", 25.0330, 121.5654),
        ("Seoul", 37.5665, 126.9780),
        ("Busan", 35.1796, 129.0756),
        ("Fukuoka", 33.5902, 130.4017),
        ("Okinawa Naha", 26.2124, 127.6809),
        ("Tokyo", 35.6812, 139.7671),
        ("Pyongyang", 39.0392, 125.7625),
        ("Ulaanbaatar", 47.9184, 106.9177),
        ("Hanoi", 21.0285, 105.8542),
    ]
    for (label, lat, lon) in nonMainlandPoints {
        expect(!ChinaCoordinateTransform.isInMainlandChina(lat: lat, lon: lon), "\(label) must NOT be in mainland China")
        let unchanged = ChinaCoordinateTransform.wgs84ToGcj02(lat: lat, lon: lon)
        expect(unchanged.lat == lat && unchanged.lon == lon, "\(label) must NOT be GCJ-02 shifted")
    }
}

test("v1.4.0-beta.4 AUTO country fallback separates KR/JP/CN/HK/CA/US/GB/DE and returns nil/unknown for unmatched regions") {
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 37.5665, lon: 126.9780) == "KR", "Seoul -> KR (not JP)")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 35.1796, lon: 129.0756) == "KR", "Busan -> KR")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 35.6812, lon: 139.7671) == "JP", "Tokyo -> JP")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 34.6937, lon: 135.5023) == "JP", "Osaka -> JP")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 41.8057, lon: 123.4315) == "CN", "Shenyang -> CN (not JP)")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 22.543, lon: 114.058) == "CN", "Shenzhen Futian -> CN (not HK)")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 22.297, lon: 114.172) == "HK", "HK Tsim Sha Tsui -> HK")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 43.6532, lon: -79.3832) == "CA", "Toronto -> CA (not US)")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 45.5017, lon: -73.5673) == "CA", "Montreal -> CA (not US)")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 49.2827, lon: -123.1207) == "CA", "Vancouver -> CA (not US)")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 37.335556, lon: -122.009167) == "US", "Apple Park -> US")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 40.7128, lon: -74.0060) == "US", "New York -> US")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 51.5074, lon: -0.1278) == "GB", "London -> GB")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 53.3498, lon: -6.2603) == nil, "Dublin -> nil (not GB)")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 52.5200, lon: 13.4050) == "DE", "Berlin -> DE")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 47.3769, lon: 8.5417) == nil, "Zurich -> nil (not DE)")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 50.0755, lon: 14.4378) == nil, "Prague -> nil (not DE)")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: 0.0, lon: -30.0) == nil, "Atlantic Ocean -> nil (not US)")
    expect(CoordinateCountryResolver.fallbackCountryCode(lat: -23.5505, lon: -46.6333) == nil, "Sao Paulo -> nil (not US)")

    expect(CoordinateCountryResolver.evaluateSyncTarget(preference: "AUTO", geocodedISO: nil, lat: 22.543, lon: 114.058) == .skipMainlandChina, "Shenzhen skips country lock")
    expect(CoordinateCountryResolver.evaluateSyncTarget(preference: "AUTO", geocodedISO: nil, lat: 22.297, lon: 114.172) == .sync("HK"), "HK syncs HK")
    expect(CoordinateCountryResolver.evaluateSyncTarget(preference: "AUTO", geocodedISO: nil, lat: 0.0, lon: -30.0) == .unknown, "Ocean returns unknown")
    expect(CoordinateCountryResolver.evaluateSyncTarget(preference: "AUTO", geocodedISO: "BR", lat: -23.5505, lon: -46.6333) == .sync("BR"), "Geocoded ISO resolves Brazil")
}

test("v1.4.0-beta.4 helper partial-restore parsing, osascript error cleanup, and tightened proxy rules") {
    let partial = HelperResponseParser.parse("location_error:存在未管理的定位配置|country_restored")
    expect(partial == ParsedHelperOutcome(baseAction: "location_error", locationError: "存在未管理的定位配置", country: .restored), "parses location_error with country_restored")

    let nothingErr = HelperResponseParser.parse("nothing|country_error:解锁失败")
    expect(nothingErr == ParsedHelperOutcome(baseAction: "nothing", country: .error("解锁失败")), "parses nothing with country_error")

    let restoredErr = HelperResponseParser.parse("restored|country_error:权限不足")
    expect(restoredErr == ParsedHelperOutcome(baseAction: "restored", country: .error("权限不足")), "parses restored with country_error")

    let cleaned = LocationUILogic.cleanPrivilegedError("0:142: execution error: 定位组件完整性校验失败 (1)")
    expect(cleaned == "定位组件完整性校验失败", "strips osascript execution error prefix and exit code")

    let rules = RegionLocaleHelper.proxyRulesSnippet
    expect(!rules.contains("DOMAIN-KEYWORD,siri"), "removed overly broad DOMAIN-KEYWORD,siri")
    expect(rules.contains("DOMAIN-SUFFIX,siri.apple.com") && rules.contains("DOMAIN-SUFFIX,ls.apple.com"), "keeps targeted siri & ls.apple.com rules")
    expect(rules.contains("云上贵州"), "documents iCloud proxy caveat")
}

test("v1.4.0-beta.5 AI Agent troubleshooting prompt packages sanitized diagnostics, errors, preflight warnings, and safety boundaries") {
    let snap = RegionDiagnosticsSnapshot(
        localeIdentifier: "zh-Hans_US",
        systemRegionCode: "US",
        pepGcc: "US",
        countrydCombined: ["US"],
        countrydWiFi: ["US"],
        countrydGeoIP: ["US"],
        countrydLocked: true,
        countrydPresent: true,
        geoServicesCountryCode: "US",
        tileGroupStatus: .missing,
        mapsTileReachable: false,
        siriReachable: false,
        pccRelayReachable: false,
        fakeIPDetected: true,
        proxyMode: .systemProxyOnly,
        osVersionString: "Version 26.2"
    )
    let ctx = AITroubleshootingContext(
        appVersion: "1.4.0-beta.5",
        architecture: "Apple Silicon (arm64)",
        syncCountryEnabled: true,
        targetCountryPreference: "AUTO",
        resolvedTargetCountry: "US",
        lastOperationAction: "applied",
        recentErrorTitle: "定位已恢复 · 国家码解锁失败",
        recentErrorDetail: "无法解锁 countryCodeCache.plist",
        preflightWarnings: ["检测到仅开启了系统 HTTP/SOCKS 代理（未开 TUN / 增强模式）"]
    )
    let prompt = RegionDiagnosticsReader.aiAgentTroubleshootingPrompt(for: snap, context: ctx)
    expect(prompt.contains("1.4.0-beta.5") && prompt.contains("Apple Silicon (arm64)"), "includes version and arch")
    expect(prompt.contains("定位已恢复 · 国家码解锁失败") && prompt.contains("无法解锁 countryCodeCache.plist"), "includes recent error title & detail")
    expect(prompt.contains("未开 TUN / 增强模式"), "includes preflight warning")
    expect(prompt.contains("/var/db/mac-location-preferences-probe/") && prompt.contains("/private/var/db/com.apple.countryd/countryCodeCache.plist"), "includes MacGPS paths & backup safety rule")
    expect(prompt.contains("scutil --proxy") && prompt.contains("dig +short apple-relay.mask.apple-dns.net") && prompt.contains("ls -lO"), "includes safe read-only verification commands")
    expect(prompt.contains("严禁删除") && prompt.contains("With You"), "includes safety red lines")
    expect(prompt.contains("Fake-IP: detected") && prompt.contains("PCC Relay (apple-relay): FAIL"), "includes live probe snapshot")
    expect(prompt.contains("openai.com") && prompt.contains("SiriPreferenceExtension") && prompt.contains("发回给 MacGPS 开发者的环境汇总"), "includes ChatGPT extension checks & developer summary request")
}

test("v1.4.0-beta.6 Siri ChatGPT extension probe, advice, report, and OpenAI/SiriPreferenceExtension proxy rules") {
    let rules = RegionLocaleHelper.proxyRulesSnippet
    expect(rules.contains("DOMAIN-SUFFIX,openai.com,PROXY") && rules.contains("DOMAIN-SUFFIX,chatgpt.com,PROXY") && rules.contains("DOMAIN-SUFFIX,oaiusercontent.com,PROXY"), "includes ChatGPT extension OpenAI domains")
    expect(rules.contains("PROCESS-NAME,Siri,PROXY") && rules.contains("PROCESS-NAME,SiriPreferenceExtension,PROXY"), "includes Siri & SiriPreferenceExtension process rules")

    let gptBlockedSnap = RegionDiagnosticsSnapshot(
        localeIdentifier: "zh-Hans_US",
        systemRegionCode: "US",
        pepGcc: "US",
        countrydCombined: ["US"],
        countrydWiFi: ["US"],
        countrydGeoIP: ["US"],
        countrydLocked: true,
        countrydPresent: true,
        geoServicesCountryCode: "US",
        tileGroupStatus: .international,
        mapsTileReachable: true,
        siriReachable: true,
        pccRelayReachable: true,
        chatgptReachable: false,
        fakeIPDetected: false,
        proxyMode: .tunActive,
        osVersionString: "Version 26.2"
    )
    let advice = RegionDiagnosticsReader.adviceText(for: gptBlockedSnap)
    expect(advice.contains("ChatGPT") && advice.contains("api.openai.com") && advice.contains("SiriPreferenceExtension"), "surfaces ChatGPT extension advice")
    let report = RegionDiagnosticsReader.diagnosticReportText(for: gptBlockedSnap, appVersion: "1.4.0-beta.6", architecture: "Apple Silicon (arm64)")
    expect(report.contains("ChatGPT (openai): FAIL"), "diagnostic report prints ChatGPT probe status")
}

test("v1.4.0-beta.7 detects Surge dual TUN+SystemProxy, AMFI boot-args bypass, RegionSpoof language mismatch, and wloc/PCC prompt checks") {
    let dualProbes = NetworkProbeResults(pepGcc: "US", mapsTileReachable: true, siriReachable: true, pccRelayReachable: true, chatgptReachable: true, proxyMode: .tunAndSystemProxy)
    expect(RegionDiagnosticsReader.assessPreflight(targetCountry: "US", probes: dualProbes) == .safe, "TUN+SystemProxy does not block Maps preflight")

    let pccTrapSnap = RegionDiagnosticsSnapshot(
        localeIdentifier: "zh-Hans_US",
        systemRegionCode: "US",
        pepGcc: "US",
        countrydCombined: ["US"],
        countrydWiFi: ["US"],
        countrydGeoIP: ["US"],
        countrydLocked: true,
        countrydPresent: true,
        geoServicesCountryCode: "US",
        tileGroupStatus: .international,
        mapsTileReachable: true,
        siriReachable: false,
        pccRelayReachable: false,
        chatgptReachable: false,
        fakeIPDetected: false,
        proxyMode: .tunAndSystemProxy,
        osVersionString: "Version 27.3",
        amfiBypassDetected: true,
        hasRegionSpoofKext: true,
        primaryLanguage: "zh-Hans-CN"
    )
    let advice = RegionDiagnosticsReader.adviceText(for: pccTrapSnap)
    expect(advice.contains("amfi_get_out_of_my_way=1"), "warns on AMFI bypass boot-arg")
    expect(advice.contains("RegionSpoof.kext") && advice.contains("perapp-zh"), "warns on non-English global language with RegionSpoof")
    expect(advice.contains("Surge") && advice.contains("增强模式"), "warns on simultaneous TUN + System Proxy when PCC fails")
    expect(advice.contains("32001") && advice.contains("wloc"), "surfaces rate-limit and wloc MITM reminders")

    let report = RegionDiagnosticsReader.diagnosticReportText(for: pccTrapSnap, appVersion: "1.4.0-beta.7", architecture: "Apple Silicon (arm64)")
    expect(report.contains("RegionSpoof.kext (enableMacosAI): present") && report.contains("amfi_get_out_of_my_way=1"), "report includes RegionSpoof and AMFI warning")

    let prompt = RegionDiagnosticsReader.aiAgentTroubleshootingPrompt(
        for: pccTrapSnap,
        context: AITroubleshootingContext(appVersion: "1.4.0-beta.7", architecture: "Apple Silicon (arm64)", syncCountryEnabled: true, targetCountryPreference: "AUTO")
    )
    expect(prompt.contains("nvram boot-args") && prompt.contains("wloc") && prompt.contains("install.sh pcc") && prompt.contains("privatecloudcomputed"), "AI prompt covers video & enableMacosAI troubleshooting checklist")
}

print("\(passed) UI logic tests passed.")

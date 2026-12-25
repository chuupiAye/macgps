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

test("GCJ-02 inverse does not oscillate near HK/Macau/border boundaries and handles non-finite inputs") {
    // Regression: calling wgs84ToGcj02 inside gcj02ToWgs84 previously oscillated across bounding box edges
    for (lat, lon) in [(22.40, 114.452), (22.15, 113.602), (22.099, 113.55), (22.129, 114.10), (39.0, 73.502)] {
        let out = ChinaCoordinateTransform.gcj02ToWgs84(lat: lat, lon: lon)
        expect(abs(out.lon - lon) > 0.002 && abs(out.lon - lon) < 0.015, "border point shifted properly without oscillation: \(lat),\(lon)")
        expect(LocationUILogic.isValidCoordinate(lat: out.lat, lon: out.lon), "border inverse valid")
    }
    // Round-trip across major mainland cities
    for (lat, lon) in [(31.230416, 121.473701), (30.658601, 104.064856), (45.803775, 126.534967), (18.252847, 109.511909), (43.825592, 87.616848)] {
        let gcj = ChinaCoordinateTransform.wgs84ToGcj02(lat: lat, lon: lon)
        let back = ChinaCoordinateTransform.gcj02ToWgs84(lat: gcj.lat, lon: gcj.lon)
        expect(abs(back.lat - lat) < 1e-7 && abs(back.lon - lon) < 1e-7, "city round-trip accurate: \(lat),\(lon)")
    }
    // Non-finite and out-of-range inputs never crash or claim mainland China
    expect(!ChinaCoordinateTransform.isInMainlandChina(lat: .nan, lon: 116.0), "NaN not in China")
    expect(!ChinaCoordinateTransform.isInMainlandChina(lat: .infinity, lon: 116.0), "Inf not in China")
    expect(!ChinaCoordinateTransform.isInMainlandChina(lat: 91.0, lon: 116.0), "out-of-range lat not in China")
    let oob = ChinaCoordinateTransform.wgs84ToGcj02(lat: -90.0, lon: -180.0)
    expect(oob.lat == -90.0 && oob.lon == -180.0, "polar boundary untouched")
}

test("Share link parser supports OSM, regional Google Maps, parenthesized Apple/Google URLs, and blocks spoofed hosts") {
    // OpenStreetMap: marker mlat/mlon wins over #map viewport
    let osmMarker = "https://www.openstreetmap.org/?mlat=35.681236&mlon=139.767125#map=16/35.0000/139.0000"
    if case .mapLink(.parsed(let p, let converted, let source)) = LocationUILogic.classifySearchQuery(osmMarker) {
        expect(!converted && source == "OpenStreetMap" && abs(p.lat - 35.681236) < 1e-6 && abs(p.lon - 139.767125) < 1e-6, "OSM marker parsed")
    } else { expect(false, "OSM marker should parse") }

    let osmFragment = "https://openstreetmap.org/#map=17/51.50735/-0.12776"
    if case .mapLink(.parsed(let p, let converted, let source)) = LocationUILogic.classifySearchQuery(osmFragment) {
        expect(!converted && source == "OpenStreetMap" && abs(p.lat - 51.50735) < 1e-6 && abs(p.lon + 0.12776) < 1e-6, "OSM fragment parsed")
    } else { expect(false, "OSM fragment should parse") }

    // Google Maps: regional domain + /place/ name + !3d!4d + query/loc/label formats
    let googlePlace = "https://www.google.co.jp/maps/place/Tokyo+Tower/@35.6585,139.7454,17z/data=!3m1!4b1!4m5!3m4!1s0x0:0x0!8m2!3d35.658581!4d139.745433"
    if case .mapLink(.parsed(let p, let converted, let source)) = LocationUILogic.classifySearchQuery(googlePlace) {
        expect(!converted && source == "Google 地图" && p.name == "Tokyo Tower" && abs(p.lat - 35.658581) < 1e-6, "Google regional place parsed")
    } else { expect(false, "Google regional place should parse") }

    let googleQueryLabel = "https://maps.google.com/?q=loc:37.335556,-122.009167(Apple+Park)"
    if case .mapLink(.parsed(let p, _, _)) = LocationUILogic.classifySearchQuery(googleQueryLabel) {
        expect(p.name == "Apple Park" && abs(p.lat - 37.335556) < 1e-6, "Google loc:label parsed")
    } else { expect(false, "Google loc:label should parse") }

    let googleAPIQuery = "https://www.google.com.hk/maps/search/?api=1&query=22.3193,114.1694"
    if case .mapLink(.parsed(let p, _, _)) = LocationUILogic.classifySearchQuery(googleAPIQuery) {
        expect(abs(p.lat - 22.3193) < 1e-6 && abs(p.lon - 114.1694) < 1e-6, "Google api=1 query parsed")
    } else { expect(false, "Google api=1 query should parse") }

    // Spoofed Google / Amap hostnames rejected
    expect(LocationUILogic.classifySearchQuery("https://google.com.evil.com/maps/@35.68,139.76,15z") == .mapLink(.unsupportedLink), "spoofed Google host rejected")
    expect(!MapShareLinkParser.isAllowedAmapHost(".amap.com"), "leading-dot amap host rejected")
    expect(!MapShareLinkParser.isAllowedAmapHost("..amap.com"), "double-dot amap host rejected")
    expect(!MapShareLinkParser.isAllowedAmapHost("amap.com.evil.org"), "suffix spoof amap host rejected")

    // Apple Maps wrapped in ASCII parentheses + coordinate-valued q=
    if case .mapLink(.parsed(let p, _, let source)) = LocationUILogic.classifySearchQuery("(https://maps.apple.com/?q=37.335556,-122.009167)") {
        expect(source == "Apple 地图" && abs(p.lat - 37.335556) < 1e-6 && p.name == "Apple 地图位置", "parenthesized Apple Maps q=coord parsed")
    } else { expect(false, "parenthesized Apple Maps link should parse") }

    // Amap: comma inside place name preserved + http short link upgraded & credentials stripped
    let amapComma = "https://wb.amap.com/?p=B001,31.239703,121.499763,东方明珠,浦东"
    if case .mapLink(.parsed(let p, let converted, _)) = LocationUILogic.classifySearchQuery(amapComma) {
        expect(converted && p.name == "东方明珠,浦东", "Amap p= comma name preserved")
    } else { expect(false, "Amap comma name should parse") }

    if case .mapLink(.needsRedirectResolution(let url, _)) = LocationUILogic.classifySearchQuery("http://user:pass@surl.amap.com/abc") {
        expect(url.scheme == "https" && url.user == nil && url.password == nil, "Amap short link upgraded to HTTPS without credentials")
    } else { expect(false, "Amap short link should upgrade and strip credentials") }

    // HTML fallback rejects bogus "l" key match, accepts integer coords
    let falsePositiveHTML = #"{"lat":39.9,"l":116.4}"#
    expect(MapShareLinkParser.parseResolvedAmap(finalURL: URL(string: "https://m.amap.com/detail")!, htmlBody: falsePositiveHTML, fallbackName: nil) == nil, "bogus key 'l' rejected")
    let intCoordHTML = #"{"name":"整数点","lat":30,"lng":120}"#
    if case .parsed(let p, let converted, _) = MapShareLinkParser.parseResolvedAmap(finalURL: URL(string: "https://m.amap.com/detail")!, htmlBody: intCoordHTML, fallbackName: nil) {
        expect(converted && p.name == "整数点", "integer HTML coords parsed")
    } else { expect(false, "integer HTML coords should parse") }
}

test("Custom tile URL blocks plaintext http://, SSRF hosts, credential injection, subdomain hijacking, and overflow") {
    // Plaintext HTTP intercepted
    if case .failure(let err) = CustomMapProviderConfig.validated(name: "HTTP", urlTemplate: "http://tiles.example.com/{z}/{x}/{y}.png", subdomainsText: "", maxZoom: 18, coordinateSystem: .wgs84) {
        expect(err == .invalidScheme, "plaintext http:// tile URL blocked")
    } else { expect(false, "http:// must be rejected") }

    // javascript: / file: / data: blocked
    for badScheme in ["javascript:alert(1)/{z}/{x}/{y}", "file:///etc/{z}/{x}/{y}", "data:text/html,{z}/{x}/{y}"] {
        if case .failure(let err) = CustomMapProviderConfig.validated(name: "Bad", urlTemplate: badScheme, subdomainsText: "", maxZoom: 18, coordinateSystem: .wgs84) {
            expect(err == .invalidScheme || err == .invalidURL, "unsafe scheme blocked: \(badScheme)")
        } else { expect(false, "unsafe scheme must fail: \(badScheme)") }
    }

    // Subdomain {s} host-hijacking injection blocked
    for evilSub in ["evil.com#", "a@evil.com", "../etc", "a.b", "-bad", "bad-"] {
        if case .failure(let err) = CustomMapProviderConfig.validated(name: "Sub", urlTemplate: "https://{s}.tiles.example.com/{z}/{x}/{y}.png", subdomainsText: "a, \(evilSub)", maxZoom: 18, coordinateSystem: .wgs84) {
            expect(err == .invalidSubdomain, "evil subdomain rejected: \(evilSub)")
        } else { expect(false, "evil subdomain must fail: \(evilSub)") }
    }

    // Embedded credentials / whitespace / control chars blocked
    for badURL in [
        "https://user:pass@tiles.example.com/{z}/{x}/{y}.png",
        "https://tiles.example.com/{z}/{x}/{y}.png\r\nX-Inject: 1",
        "https://tiles.example.com/{z}/{x}/{y}.png\" onclick=1",
    ] {
        if case .failure(let err) = CustomMapProviderConfig.validated(name: "Bad", urlTemplate: badURL, subdomainsText: "", maxZoom: 18, coordinateSystem: .wgs84) {
            expect(err == .invalidURL, "malicious URL rejected: \(badURL)")
        } else { expect(false, "malicious URL must fail: \(badURL)") }
    }

    // Loopback / link-local / cloud metadata SSRF hosts blocked
    for ssrfURL in [
        "https://localhost/{z}/{x}/{y}.png",
        "https://127.0.0.1/{z}/{x}/{y}.png",
        "https://169.254.169.254/{z}/{x}/{y}.png",
        "https://0.0.0.0/{z}/{x}/{y}.png",
        "https://[::1]/{z}/{x}/{y}.png",
    ] {
        if case .failure(let err) = CustomMapProviderConfig.validated(name: "SSRF", urlTemplate: ssrfURL, subdomainsText: "", maxZoom: 18, coordinateSystem: .wgs84) {
            expect(err == .unsafeHost, "SSRF host blocked: \(ssrfURL)")
        } else { expect(false, "SSRF host must fail: \(ssrfURL)") }
    }

    // TileOverlaySpec bounds, non-HTTPS rejection, and Int overflow safety
    let httpSpec = TileOverlaySpec(urlTemplate: "http://tiles.example.com/{z}/{x}/{y}.png", darkURLTemplate: nil, subdomains: [], minZoom: 0, maxZoom: 18, coordinateSystem: .wgs84)
    expect(httpSpec.resolvedURL(x: 1, y: 1, z: 2, isDark: false) == nil, "resolvedURL rejects http://")

    let goodSpec = TileOverlaySpec(urlTemplate: "https://{s}.tiles.example.com/{z}/{x}/{y}.png", darkURLTemplate: nil, subdomains: ["a", "b"], minZoom: 0, maxZoom: 18, coordinateSystem: .wgs84)
    expect(goodSpec.resolvedURL(x: -1, y: 0, z: 2, isDark: false) == nil, "negative x rejected")
    expect(goodSpec.resolvedURL(x: 0, y: 0, z: 29, isDark: false) == nil, "excessive zoom rejected")
    expect(goodSpec.resolvedURL(x: Int.max, y: Int.max, z: 10, isDark: false) != nil, "Int.max addition does not crash")
}

test("Dictionary decoding rejects Bool-as-NSNumber, field validation handles -0.0, and Nominatim handles malformed JSON") {
    expect(LocationPoint.fromDictionary(["lat": true, "lon": false, "name": "Bad"]) == nil, "Bool lat/lon rejected")
    expect(LocationPoint.fromDictionary(["lat": Double.nan, "lon": 0.0]) == nil, "NaN dict rejected")
    expect(LocationUILogic.initialStatus(for: LocationPoint(lat: 1, lon: 0, name: "A"), lastOperation: ["action": "applied", "lat": true, "lon": false]).title == "尚未应用", "Bool lastOperation ignored")

    // -0.0000001 rounds to 0.0 and preserves existing point name at (0, 0)
    let origin = LocationPoint(lat: 0, lon: 0, name: "零点")
    let nearZero = LocationUILogic.validateFields(latText: "-0.0000001", lonText: "–0.0", currentSelection: origin)
    expect(nearZero?.lat == 0 && nearZero?.lon == 0 && nearZero?.name == "零点", "near-zero negative preserves name & normalizes en-dash")

    // Nominatim malformed, empty, non-array, blank display_name, numeric lat/lon
    expect(NominatimSearchParser.parse(data: Data(), fallbackQuery: "x").isEmpty, "empty data returns empty")
    expect(NominatimSearchParser.parse(data: Data("{broken".utf8), fallbackQuery: "x").isEmpty, "malformed JSON returns empty")
    expect(NominatimSearchParser.parse(data: Data(#"{"error":"rate limited"}"#.utf8), fallbackQuery: "x").isEmpty, "JSON object returns empty")
    let trickyJSON = #"[{"name":"","display_name":", , ","lat":31.23,"lon":121.47},{"name":"BoolBad","lat":true,"lon":false},{"name":"NaNBad","lat":"NaN","lon":"121.47"}]"#
    let tricky = NominatimSearchParser.parse(data: Data(trickyJSON.utf8), fallbackQuery: "  ")
    expect(tricky.count == 1 && tricky[0].name == "未知地点" && abs(tricky[0].lat - 31.23) < 1e-6, "blank display_name falls back cleanly and numeric coords accepted")
}

print("\(passed) UI logic tests passed.")

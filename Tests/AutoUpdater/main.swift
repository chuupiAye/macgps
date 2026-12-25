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

final class MockUpdateTransport: UpdateHTTPTransport {
    var requestedURLs: [String] = []
    var handler: ((URLRequest) -> Result<UpdateHTTPResponse, Error>)?

    func fetch(request: URLRequest, completion: @escaping (Result<UpdateHTTPResponse, Error>) -> Void) {
        let urlStr = request.url?.absoluteString ?? ""
        requestedURLs.append(urlStr)
        if let handler {
            completion(handler(request))
        } else {
            completion(.failure(NSError(domain: "MockUpdateTransport", code: -1009, userInfo: nil)))
        }
    }

    func invalidate() {}
}

final class InMemoryTimestampStore: UpdateTimestampStore {
    var date: Date?
    func lastCheckDate() -> Date? { date }
    func setLastCheckDate(_ date: Date) { self.date = date }
}

func runSyncCheck(
    updater: AutoUpdater,
    currentVersion: String,
    mirror: String,
    silent: Bool = false,
    now: Date = Date(timeIntervalSince1970: 1_700_000_000)
) -> UpdateCheckOutcome {
    var result: UpdateCheckOutcome?
    updater.checkForUpdates(currentVersion: currentVersion, mirrorRaw: mirror, silent: silent, now: now) { outcome in
        result = outcome
    }
    guard let result else {
        fputs("FAIL: checkForUpdates did not invoke completion\n", stderr)
        exit(1)
    }
    return result
}

test("SemVer 2.0 parses 2-part/3-part versions, pre-releases, build metadata, and rejects invalid strings") {
    // 2-part and v-prefix compatibility with Info.plist "1.3"
    expect(SemVer("1.3") == SemVer("v1.3.0"), "1.3 equals v1.3.0")
    expect(SemVer.isNewer("v1.3.1", than: "1.3"), "v1.3.1 > 1.3")
    expect(SemVer.isNewer("1.10.0", than: "1.9.9"), "1.10.0 > 1.9.9")
    expect(!SemVer.isNewer("v1.3.0", than: "1.3"), "equal version is not newer")
    expect(!SemVer.isNewer("v1.2.9", than: "1.3"), "older version is not newer")

    // SemVer 2.0 §11 precedence ladder
    let ladder = [
        "1.0.0-alpha",
        "1.0.0-alpha.1",
        "1.0.0-alpha.beta",
        "1.0.0-beta",
        "1.0.0-beta.2",
        "1.0.0-beta.11",
        "1.0.0-rc.1",
        "1.0.0",
    ]
    for i in 0..<(ladder.count - 1) {
        expect(SemVer.isNewer(ladder[i + 1], than: ladder[i]), "\(ladder[i + 1]) > \(ladder[i])")
        expect(!SemVer.isNewer(ladder[i], than: ladder[i + 1]), "not \(ladder[i]) > \(ladder[i + 1])")
    }

    // Build metadata ignored for precedence
    expect(SemVer("1.3.0+build.1") == SemVer("1.3.0+sha.abc"), "build metadata ignored")
    expect(!SemVer.isNewer("1.3.0+20261225", than: "1.3.0+20260101"), "build metadata does not make newer")

    // Invalid strings rejected
    for bad in ["", "v", "1", "1.2.3.4", "01.2.3", "1.02.3", "1.2.3-", "1.2.3+", "1.2.3-01", "1.-2.3", "abc"] {
        expect(SemVer(bad) == nil, "invalid SemVer rejected: \(bad)")
    }
}

test("Mirror validator normalizes direct/ghfast/custom, strips pasted GitHub tails, and blocks injection") {
    expect(UpdateMirrorValidator.validateAndNormalize("") == .valid(prefix: ""), "empty -> direct")
    expect(UpdateMirrorValidator.validateAndNormalize("   ") == .valid(prefix: ""), "whitespace -> direct")
    expect(UpdateMirrorValidator.validateAndNormalize("ghfast.top") == .valid(prefix: "https://ghfast.top/"), "bare host normalized")
    expect(UpdateMirrorValidator.validateAndNormalize("https://ghfast.top///") == .valid(prefix: "https://ghfast.top/"), "trailing slashes collapsed")

    // Auto-strip accidentally pasted GitHub URL tail
    expect(
        UpdateMirrorValidator.validateAndNormalize("https://ghfast.top/https://github.com/chuupiAye/macgps/releases/latest")
            == .valid(prefix: "https://ghfast.top/"),
        "pasted github.com tail stripped"
    )
    expect(
        UpdateMirrorValidator.validateAndNormalize("ghfast.top/https://raw.githubusercontent.com/chuupiAye/macgps/main/install.sh")
            == .valid(prefix: "https://ghfast.top/"),
        "bare host + pasted raw.githubusercontent tail stripped"
    )
    expect(
        UpdateMirrorValidator.validateAndNormalize("https://mirror.example.com/gh/https://github.com/chuupiAye/macgps")
            == .valid(prefix: "https://mirror.example.com/gh/"),
        "custom mirror subpath preserved after stripping github tail"
    )

    // Reject shell injection, non-HTTPS, credentials, query/fragment, loopback, and bare GitHub
    let invalidMirrors = [
        "http://ghfast.top/",
        "ftp://ghfast.top/",
        "file:///etc/passwd",
        "javascript:alert(1)",
        "https://ghfast.top/;rm -rf /",
        "https://ghfast.top/$(id)",
        "https://ghfast.top/`whoami`",
        "https://ghfast.top/'test",
        "https://ghfast.top/\nevil",
        "https://user:pass@ghfast.top/",
        "https://ghfast.top/?foo=bar",
        "https://ghfast.top/#frag",
        "https://localhost/",
        "https://127.0.0.1/",
        "https://169.254.169.254/",
        "https://github.com/chuupiAye/macgps",
        "https://raw.githubusercontent.com/",
    ]
    for bad in invalidMirrors {
        if case .invalid = UpdateMirrorValidator.validateAndNormalize(bad) {
            // expected
        } else {
            expect(false, "invalid mirror must be rejected: \(bad)")
        }
    }

    // Upgrade commands cleanly quoted
    let directCmd = UpdateMirrorValidator.installUpgradeCommand(mirrorPrefix: "")
    expect(directCmd == "curl -fsSL 'https://raw.githubusercontent.com/chuupiAye/macgps/main/install.sh' | sh", "direct install command")
    let mirrorCmd = UpdateMirrorValidator.installUpgradeCommand(mirrorPrefix: "https://ghfast.top/")
    expect(mirrorCmd == "curl -fsSL 'https://ghfast.top/https://raw.githubusercontent.com/chuupiAye/macgps/main/install.sh' | sh -s -- --mirror 'https://ghfast.top/'", "mirrored install command")
}

test("Path 1 direct GitHub API selects non-source app ZIP and detects newer SemVer release") {
    let transport = MockUpdateTransport()
    let store = InMemoryTimestampStore()
    let apiJSON = #"""
    {
      "tag_name": "v1.4.0",
      "html_url": "https://github.com/chuupiAye/macgps/releases/tag/v1.4.0",
      "assets": [
        {"name": "Mac位置修改源码-1.4.0.zip", "browser_download_url": "https://github.com/chuupiAye/macgps/releases/download/v1.4.0/src.zip"},
        {"name": "Mac位置修改-1.4.0-SHA256.txt", "browser_download_url": "https://github.com/chuupiAye/macgps/releases/download/v1.4.0/sha.txt"},
        {"name": "Mac位置修改-1.4.0.zip", "browser_download_url": "https://github.com/chuupiAye/macgps/releases/download/v1.4.0/MacGPS-1.4.0.zip"}
      ]
    }
    """#
    transport.handler = { req in
        .success(UpdateHTTPResponse(statusCode: 200, finalURL: req.url!, data: Data(apiJSON.utf8)))
    }
    let updater = AutoUpdater(transport: transport, store: store)
    let outcome = runSyncCheck(updater: updater, currentVersion: "1.3", mirror: "")
    if case .updateAvailable(let info) = outcome {
        expect(info.tag == "v1.4.0", "detected v1.4.0")
        expect(info.downloadURL == "https://github.com/chuupiAye/macgps/releases/download/v1.4.0/MacGPS-1.4.0.zip", "picked app ZIP over source ZIP")
        expect(transport.requestedURLs == ["https://api.github.com/repos/chuupiAye/macgps/releases/latest"], "stopped after Path 1 success")
        expect(store.date != nil, "recorded timestamp")
    } else {
        expect(false, "expected updateAvailable, got \(outcome)")
    }
}

test("Path 1 failure falls back to Path 2 releases/latest redirect & UTF-8 safe HTML probe") {
    let transport = MockUpdateTransport()
    let store = InMemoryTimestampStore()
    transport.handler = { req in
        if req.url!.host == "api.github.com" {
            return .failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: nil))
        }
        // Simulate body containing tag + truncated invalid UTF-8 bytes at tail
        var body = Data("<a href=\"/chuupiAye/macgps/releases/tag/v1.5.0\">v1.5.0</a>".utf8)
        body.append(contentsOf: [0xE4, 0xB8]) // incomplete 3-byte Chinese UTF-8 sequence
        return .success(UpdateHTTPResponse(statusCode: 200, finalURL: req.url!, data: body))
    }
    let updater = AutoUpdater(transport: transport, store: store)
    let outcome = runSyncCheck(updater: updater, currentVersion: "1.3", mirror: "")
    if case .updateAvailable(let info) = outcome {
        expect(info.tag == "v1.5.0", "Path 2 extracted tag despite broken trailing UTF-8")
        expect(transport.requestedURLs.count == 2, "Path 1 then Path 2")
    } else {
        expect(false, "expected updateAvailable via Path 2, got \(outcome)")
    }
}

test("Mirror mode uses Path 2 first, and falls back to Path 3 API while wrapping download URL with mirror") {
    // 1. Path 2 succeeds on mirror redirect
    let t1 = MockUpdateTransport()
    t1.handler = { req in
        .success(UpdateHTTPResponse(
            statusCode: 200,
            finalURL: URL(string: "https://ghfast.top/https://github.com/chuupiAye/macgps/releases/tag/v1.4.2")!,
            data: Data()
        ))
    }
    let u1 = AutoUpdater(transport: t1, store: InMemoryTimestampStore())
    if case .updateAvailable(let info) = runSyncCheck(updater: u1, currentVersion: "1.3", mirror: "https://ghfast.top/") {
        expect(info.tag == "v1.4.2" && info.downloadURL.hasPrefix("https://ghfast.top/https://github.com/"), "Path 2 mirror wrapped")
        expect(t1.requestedURLs == ["https://ghfast.top/https://github.com/chuupiAye/macgps/releases/latest"], "mirror used Path 2 first")
    } else { expect(false, "mirror Path 2 should succeed") }

    // 2. Mirror HTML probe fails -> Path 3 Direct API discovers asset -> download URL still wrapped with mirror
    let t2 = MockUpdateTransport()
    let apiJSON = #"{"tag_name":"v2.0.0","html_url":"https://github.com/chuupiAye/macgps/releases/tag/v2.0.0","assets":[{"name":"MacGPS-2.0.0.zip","browser_download_url":"https://github.com/chuupiAye/macgps/releases/download/v2.0.0/MacGPS-2.0.0.zip"}]}"#
    t2.handler = { req in
        if req.url!.host == "ghfast.top" {
            return .failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost, userInfo: nil))
        }
        return .success(UpdateHTTPResponse(statusCode: 200, finalURL: req.url!, data: Data(apiJSON.utf8)))
    }
    let u2 = AutoUpdater(transport: t2, store: InMemoryTimestampStore())
    if case .updateAvailable(let info) = runSyncCheck(updater: u2, currentVersion: "1.3", mirror: "https://ghfast.top/") {
        expect(info.tag == "v2.0.0", "Path 3 recovered tag")
        expect(info.downloadURL == "https://ghfast.top/https://github.com/chuupiAye/macgps/releases/download/v2.0.0/MacGPS-2.0.0.zip", "Path 3 wrapped download URL with mirror")
        expect(t2.requestedURLs.count == 2, "Path 2 then Path 3")
    } else { expect(false, "mirror Path 3 fallback should succeed") }
}

test("HTTP 404 reports up-to-date; total network error reports failure without burning cooldown") {
    let t404 = MockUpdateTransport()
    let s404 = InMemoryTimestampStore()
    t404.handler = { req in
        .success(UpdateHTTPResponse(statusCode: 404, finalURL: req.url!, data: Data()))
    }
    let u404 = AutoUpdater(transport: t404, store: s404)
    expect(runSyncCheck(updater: u404, currentVersion: "1.3", mirror: "") == .upToDate(currentVersion: "1.3", latestTag: nil), "404 means no release yet -> upToDate")
    expect(s404.date != nil, "404 reached server so records cooldown")

    let tFail = MockUpdateTransport()
    let sFail = InMemoryTimestampStore()
    let uFail = AutoUpdater(transport: tFail, store: sFail)
    if case .failed = runSyncCheck(updater: uFail, currentVersion: "1.3", mirror: "") {
        expect(sFail.date == nil, "network failure does not burn 6h cooldown")
    } else { expect(false, "expected .failed") }
}

test("6-hour silent cooldown skips network within 6h, allows manual override, and re-runs after 6h") {
    let transport = MockUpdateTransport()
    let store = InMemoryTimestampStore()
    transport.handler = { req in
        .success(UpdateHTTPResponse(statusCode: 200, finalURL: req.url!, data: Data(#"{"tag_name":"v1.3.0","html_url":"https://github.com/chuupiAye/macgps/releases/tag/v1.3.0","assets":[]}"#.utf8)))
    }
    let updater = AutoUpdater(transport: transport, store: store)
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // 1. First silent check executes
    expect(runSyncCheck(updater: updater, currentVersion: "1.3", mirror: "", silent: true, now: t0) == .upToDate(currentVersion: "1.3", latestTag: "v1.3.0"), "first silent check runs")
    expect(transport.requestedURLs.count == 1, "1 request made")

    // 2. Silent check at 5h 59m 59s skipped with 0 requests
    let tAlmost = t0.addingTimeInterval(AutoUpdater.silentCheckCooldownSeconds - 1)
    expect(runSyncCheck(updater: updater, currentVersion: "1.3", mirror: "", silent: true, now: tAlmost) == .skippedCooldown, "silent check skipped within 6h")
    expect(transport.requestedURLs.count == 1, "no network call during cooldown")

    // 3. Manual check during cooldown still executes
    let tMid = t0.addingTimeInterval(600)
    expect(runSyncCheck(updater: updater, currentVersion: "1.3", mirror: "", silent: false, now: tMid) == .upToDate(currentVersion: "1.3", latestTag: "v1.3.0"), "manual check bypasses cooldown")
    expect(transport.requestedURLs.count == 2, "manual check sent request")

    // 4. Silent check 6 hours after manual check runs again
    let tAfter = tMid.addingTimeInterval(AutoUpdater.silentCheckCooldownSeconds)
    expect(runSyncCheck(updater: updater, currentVersion: "1.3", mirror: "", silent: true, now: tAfter) == .upToDate(currentVersion: "1.3", latestTag: "v1.3.0"), "silent check runs after 6h")
    expect(transport.requestedURLs.count == 3, "post-cooldown request sent")

    // 5. Clock rollback allows silent check
    let tPast = tAfter.addingTimeInterval(-3600)
    expect(updater.shouldPerformSilentCheck(now: tPast), "clock rollback does not wedge silent checks")
}

print("\(passed) AutoUpdater tests passed.")

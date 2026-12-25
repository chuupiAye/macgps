import Foundation

/// Strict Semantic Versioning 2.0.0 parser & comparator (also accepts 2-part versions like "1.3" as 1.3.0).
struct SemVer: Equatable, Comparable {
    enum PreReleasePart: Equatable, Comparable {
        case numeric(Int)
        case alphanumeric(String)

        static func < (lhs: PreReleasePart, rhs: PreReleasePart) -> Bool {
            switch (lhs, rhs) {
            case (.numeric(let a), .numeric(let b)):
                return a < b
            case (.numeric, .alphanumeric):
                // SemVer 2.0.0 §11.4.3: Numeric identifiers always have lower precedence than non-numeric.
                return true
            case (.alphanumeric, .numeric):
                return false
            case (.alphanumeric(let a), .alphanumeric(let b)):
                return a < b
            }
        }
    }

    let major: Int
    let minor: Int
    let patch: Int
    let preRelease: [PreReleasePart]

    init?(_ raw: String) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        guard !s.isEmpty else { return nil }

        // Strip and validate optional +build metadata (ignored for precedence per SemVer 2.0.0 §10)
        if let plusIdx = s.firstIndex(of: "+") {
            let build = String(s[s.index(after: plusIdx)...])
            guard !build.isEmpty,
                  build.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ seg in
                      !seg.isEmpty && seg.utf8.allSatisfy { Self.isIdentChar($0) }
                  }) else {
                return nil
            }
            s = String(s[..<plusIdx])
        }

        // Split optional -prerelease
        var preParts: [PreReleasePart] = []
        if let dashIdx = s.firstIndex(of: "-") {
            let preRaw = String(s[s.index(after: dashIdx)...])
            guard !preRaw.isEmpty else { return nil }
            let rawTokens = preRaw.split(separator: ".", omittingEmptySubsequences: false)
            for tokenSub in rawTokens {
                let token = String(tokenSub)
                guard !token.isEmpty, token.utf8.allSatisfy({ Self.isIdentChar($0) }) else {
                    return nil
                }
                if token.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) {
                    // SemVer 2.0.0 §9: numeric pre-release identifiers must not include leading zeroes
                    if token.count > 1 && token.hasPrefix("0") { return nil }
                    guard let num = Int(token) else { return nil }
                    preParts.append(.numeric(num))
                } else {
                    preParts.append(.alphanumeric(token))
                }
            }
            s = String(s[..<dashIdx])
        }

        let coreParts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard coreParts.count == 2 || coreParts.count == 3 else { return nil }
        var nums: [Int] = []
        for partSub in coreParts {
            let part = String(partSub)
            guard !part.isEmpty, part.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
            if part.count > 1 && part.hasPrefix("0") { return nil }
            guard let n = Int(part), n >= 0 else { return nil }
            nums.append(n)
        }

        self.major = nums[0]
        self.minor = nums[1]
        self.patch = nums.count == 3 ? nums[2] : 0
        self.preRelease = preParts
    }

    private static func isIdentChar(_ b: UInt8) -> Bool {
        (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 45
    }

    static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        // SemVer 2.0.0 §11.3: normal version has higher precedence than a pre-release version.
        if lhs.preRelease.isEmpty && rhs.preRelease.isEmpty { return false }
        if lhs.preRelease.isEmpty { return false }
        if rhs.preRelease.isEmpty { return true }

        let count = min(lhs.preRelease.count, rhs.preRelease.count)
        for i in 0..<count {
            if lhs.preRelease[i] != rhs.preRelease[i] {
                return lhs.preRelease[i] < rhs.preRelease[i]
            }
        }
        return lhs.preRelease.count < rhs.preRelease.count
    }

    static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let c = SemVer(candidate), let cur = SemVer(current) else { return false }
        return c > cur
    }
}

enum UpdateMirrorValidationResult: Equatable {
    case valid(prefix: String)
    case invalid(message: String)
}

enum UpdateMirrorValidator {
    static let defaultPreset = "https://ghfast.top/"

    private static let githubTailMarkers = [
        "https://github.com",
        "http://github.com",
        "https://raw.githubusercontent.com",
        "http://raw.githubusercontent.com",
        "https://api.github.com",
        "http://api.github.com",
    ]

    private static let disallowedMirrorHosts: Set<String> = [
        "github.com",
        "www.github.com",
        "raw.githubusercontent.com",
        "api.github.com",
        "localhost",
        "0.0.0.0",
        "::1",
        "::",
    ]

    static func validateAndNormalize(_ raw: String) -> UpdateMirrorValidationResult {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return .valid(prefix: "") }

        let unsafe = CharacterSet.whitespacesAndNewlines
            .union(.controlCharacters)
            .union(CharacterSet(charactersIn: "'\"`$;|&<>\\(){}[]"))
        if s.rangeOfCharacter(from: unsafe) != nil {
            return .invalid(message: "加速镜像格式无效：不能包含空格或特殊符号（示例：https://ghfast.top/）")
        }

        let lowerStart = s.lowercased()
        if lowerStart.hasPrefix("http://") {
            return .invalid(message: "出于安全考虑，加速镜像必须使用 https://（示例：https://ghfast.top/）")
        }
        if !lowerStart.hasPrefix("https://") {
            // Reject explicit non-HTTPS schemes such as ftp://, file://, javascript:, data:
            if let colon = s.firstIndex(of: ":") {
                let prefix = String(s[..<colon]).lowercased()
                let after = s[s.index(after: colon)...]
                let looksLikePort = after.first.map({ $0 >= "0" && $0 <= "9" }) ?? false
                let looksLikeNestedTail = after.hasPrefix("//github.com") || after.hasPrefix("//raw.githubusercontent.com")
                if !looksLikePort && !looksLikeNestedTail && !prefix.contains("/") && !prefix.contains(".") {
                    return .invalid(message: "加速镜像仅支持 https:// 协议（示例：https://ghfast.top/）")
                }
            }
            s = "https://" + s
        }

        // Strip accidentally pasted GitHub target URL tail (e.g. https://ghfast.top/https://github.com/...)
        for tail in githubTailMarkers {
            if let range = s.range(of: tail, options: .caseInsensitive), range.lowerBound > s.startIndex {
                s = String(s[..<range.lowerBound])
                break
            }
        }

        guard let comps = URLComponents(string: s),
              comps.scheme?.lowercased() == "https",
              comps.user == nil, comps.password == nil,
              comps.query == nil, comps.fragment == nil,
              let host = comps.host?.lowercased(), !host.isEmpty else {
            return .invalid(message: "加速镜像地址无效，请填写如 https://ghfast.top/ 或留空直连")
        }

        if host.hasPrefix(".") || host.hasSuffix(".") || host.contains("..") || !host.contains(".") {
            return .invalid(message: "加速镜像域名无效，请填写如 https://ghfast.top/ 或留空直连")
        }
        if disallowedMirrorHosts.contains(host) || host.hasSuffix(".localhost") || host.hasPrefix("127.") || host.hasPrefix("169.254.") {
            return .invalid(message: "不能将 GitHub 官方域名或本机地址作为加速镜像，请留空直连或填写如 https://ghfast.top/")
        }

        while s.hasSuffix("//") && s.count > "https://".count {
            s.removeLast()
        }
        if !s.hasSuffix("/") {
            s += "/"
        }
        return .valid(prefix: s)
    }

    static func wrapURL(_ rawURL: String, mirrorPrefix: String) -> String {
        guard !mirrorPrefix.isEmpty else { return rawURL }
        if rawURL.hasPrefix(mirrorPrefix) { return rawURL }
        return mirrorPrefix + rawURL
    }

    static func installUpgradeCommand(repo: String = AutoUpdater.defaultRepo, mirrorPrefix: String) -> String {
        let safePrefix: String
        if case .valid(let normalized) = validateAndNormalize(mirrorPrefix) {
            safePrefix = normalized
        } else {
            safePrefix = ""
        }
        let rawScript = "https://raw.githubusercontent.com/\(repo)/main/install.sh"
        let scriptURL = wrapURL(rawScript, mirrorPrefix: safePrefix)
        if safePrefix.isEmpty {
            return "curl -fsSL '\(scriptURL)' | sh"
        }
        return "curl -fsSL '\(scriptURL)' | sh -s -- --mirror '\(safePrefix)'"
    }
}

struct UpdateHTTPResponse: Equatable {
    let statusCode: Int
    let finalURL: URL
    let data: Data
}

protocol UpdateHTTPTransport {
    func fetch(request: URLRequest, completion: @escaping (Result<UpdateHTTPResponse, Error>) -> Void)
    func invalidate()
}

final class URLSessionUpdateTransport: UpdateHTTPTransport {
    private let session: URLSession

    init(timeout: TimeInterval = 8) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 4
        self.session = URLSession(configuration: config)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func fetch(request: URLRequest, completion: @escaping (Result<UpdateHTTPResponse, Error>) -> Void) {
        let task = session.dataTask(with: request) { data, response, error in
            if let error {
                completion(.failure(error))
                return
            }
            guard let http = response as? HTTPURLResponse,
                  let finalURL = http.url else {
                completion(.failure(NSError(domain: "AutoUpdater", code: -1, userInfo: [NSLocalizedDescriptionKey: "无效的网络响应"])))
                return
            }
            completion(.success(UpdateHTTPResponse(statusCode: http.statusCode, finalURL: finalURL, data: data ?? Data())))
        }
        task.resume()
    }

    func invalidate() {
        session.invalidateAndCancel()
    }
}

protocol UpdateTimestampStore {
    func lastCheckDate() -> Date?
    func setLastCheckDate(_ date: Date)
}

final class UserDefaultsUpdateStore: UpdateTimestampStore {
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "macgpsLastUpdateCheckTimestamp") {
        self.defaults = defaults
        self.key = key
    }

    func lastCheckDate() -> Date? {
        let ts = defaults.double(forKey: key)
        return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }

    func setLastCheckDate(_ date: Date) {
        defaults.set(date.timeIntervalSince1970, forKey: key)
    }
}

struct UpdateReleaseInfo: Equatable {
    let tag: String
    let downloadURL: String
    let releasePageURL: String
}

enum UpdateCheckOutcome: Equatable {
    case updateAvailable(UpdateReleaseInfo)
    case upToDate(currentVersion: String, latestTag: String?)
    case skippedCooldown
    case invalidMirror(String)
    case failed(String)
}

struct GitHubReleasePayload: Decodable {
    struct Asset: Decodable {
        let name: String
        let browser_download_url: String
    }
    let tag_name: String
    let html_url: String
    let assets: [Asset]?
}

/// Magpie-style 3-way fault-tolerant GitHub release updater with mirror validation, SemVer 2.0, and 6h silent cooldown.
final class AutoUpdater {
    static let defaultRepo = "chuupiAye/macgps"
    static let silentCheckCooldownSeconds: TimeInterval = 6 * 60 * 60 // 6 hours

    private static let tagRegex = try! NSRegularExpression(pattern: #"/releases/tag/([A-Za-z0-9._+-]+)"#)

    let repo: String
    private let transport: UpdateHTTPTransport
    private let store: UpdateTimestampStore
    private let lock = NSLock()
    private var checking = false

    init(
        repo: String = AutoUpdater.defaultRepo,
        transport: UpdateHTTPTransport = URLSessionUpdateTransport(),
        store: UpdateTimestampStore = UserDefaultsUpdateStore()
    ) {
        self.repo = repo
        self.transport = transport
        self.store = store
    }

    func invalidate() {
        transport.invalidate()
    }

    func shouldPerformSilentCheck(now: Date = Date()) -> Bool {
        guard let last = store.lastCheckDate() else { return true }
        let elapsed = now.timeIntervalSince(last)
        if elapsed < 0 { return true } // Clock moved backward
        return elapsed >= Self.silentCheckCooldownSeconds
    }

    static func extractReleaseTag(from text: String) -> String? {
        let ns = text as NSString
        let range = NSRange(location: 0, length: min(ns.length, 65_536))
        guard let m = tagRegex.firstMatch(in: text, range: range), m.numberOfRanges >= 2 else { return nil }
        let tag = ns.substring(with: m.range(at: 1))
        return tag.isEmpty ? nil : tag
    }

    static func isTrustedGitHubDownloadURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "github.com" || host == "objects.githubusercontent.com" || host == "release-assets.githubusercontent.com"
    }

    static func selectBestAssetURL(from assets: [GitHubReleasePayload.Asset]?, fallbackHTMLURL: String) -> String {
        let candidates = (assets ?? []).filter { asset in
            let lower = asset.name.lowercased()
            let isArchive = lower.hasSuffix(".zip") || lower.hasSuffix(".dmg")
            let isSource = lower.contains("源码") || lower.contains("source") || lower.contains("src")
            return isArchive && !isSource && isTrustedGitHubDownloadURL(asset.browser_download_url)
        }
        if let preferredZip = candidates.first(where: { $0.name.lowercased().hasSuffix(".zip") }) {
            return preferredZip.browser_download_url
        }
        if let preferredDmg = candidates.first(where: { $0.name.lowercased().hasSuffix(".dmg") }) {
            return preferredDmg.browser_download_url
        }
        return isTrustedGitHubDownloadURL(fallbackHTMLURL)
            ? fallbackHTMLURL
            : "https://github.com/\(defaultRepo)/releases/latest"
    }

    func checkForUpdates(
        currentVersion: String,
        mirrorRaw: String,
        silent: Bool = false,
        now: Date = Date(),
        completion: @escaping (UpdateCheckOutcome) -> Void
    ) {
        let mirrorPrefix: String
        switch UpdateMirrorValidator.validateAndNormalize(mirrorRaw) {
        case .valid(let prefix):
            mirrorPrefix = prefix
        case .invalid(let msg):
            completion(.invalidMirror(msg))
            return
        }

        if silent && !shouldPerformSilentCheck(now: now) {
            completion(.skippedCooldown)
            return
        }

        lock.lock()
        if checking {
            lock.unlock()
            return
        }
        checking = true
        lock.unlock()

        let userAgent = "MacGPS/\(currentVersion)"
        let finish: (UpdateCheckOutcome, Bool) -> Void = { [weak self] outcome, recordTimestamp in
            if let self {
                if recordTimestamp {
                    self.store.setLastCheckDate(now)
                }
                self.lock.lock()
                self.checking = false
                self.lock.unlock()
            }
            completion(outcome)
        }

        func finalize(tag: String?, rawDownloadURL: String?, reachedServer: Bool) {
            if let tag, !tag.isEmpty {
                let rawReleasePage = "https://github.com/\(repo)/releases/tag/\(tag)"
                let baseDownload = rawDownloadURL ?? rawReleasePage
                let finalDownload = baseDownload.hasPrefix("https://github.com/")
                    ? UpdateMirrorValidator.wrapURL(baseDownload, mirrorPrefix: mirrorPrefix)
                    : baseDownload
                let finalReleasePage = UpdateMirrorValidator.wrapURL(rawReleasePage, mirrorPrefix: mirrorPrefix)

                if SemVer.isNewer(tag, than: currentVersion) {
                    finish(.updateAvailable(UpdateReleaseInfo(
                        tag: tag,
                        downloadURL: finalDownload,
                        releasePageURL: finalReleasePage
                    )), true)
                } else {
                    finish(.upToDate(currentVersion: currentVersion, latestTag: tag), true)
                }
            } else if reachedServer {
                finish(.upToDate(currentVersion: currentVersion, latestTag: nil), true)
            } else {
                finish(.failed("检查更新失败，可填写国内镜像前缀（如 https://ghfast.top/）后重试"), false)
            }
        }

        func queryDirectGitHubAPI(next: @escaping (_ tag: String?, _ downloadURL: String?, _ reached: Bool) -> Void) {
            guard let apiURL = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
                next(nil, nil, false)
                return
            }
            var req = URLRequest(url: apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            transport.fetch(request: req) { result in
                switch result {
                case .success(let resp):
                    if resp.statusCode == 200,
                       let rel = try? JSONDecoder().decode(GitHubReleasePayload.self, from: resp.data),
                       !rel.tag_name.isEmpty {
                        let dl = Self.selectBestAssetURL(from: rel.assets, fallbackHTMLURL: rel.html_url)
                        next(rel.tag_name, dl, true)
                    } else if resp.statusCode == 404 {
                        next(nil, nil, true)
                    } else {
                        next(nil, nil, false)
                    }
                case .failure:
                    next(nil, nil, false)
                }
            }
        }

        func probeReleasesLatestHTML(priorReached: Bool, next: @escaping (_ tag: String?, _ reached: Bool) -> Void) {
            let targetRaw = "https://github.com/\(repo)/releases/latest"
            let probeStr = UpdateMirrorValidator.wrapURL(targetRaw, mirrorPrefix: mirrorPrefix)
            guard let probeURL = URL(string: probeStr) else {
                next(nil, priorReached)
                return
            }
            var req = URLRequest(url: probeURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            transport.fetch(request: req) { result in
                switch result {
                case .success(let resp):
                    let reached = priorReached || resp.statusCode == 200 || resp.statusCode == 404
                    var tag = Self.extractReleaseTag(from: resp.finalURL.absoluteString)
                    if tag == nil, !resp.data.isEmpty {
                        let body = String(decoding: resp.data.prefix(65_536), as: UTF8.self)
                        tag = Self.extractReleaseTag(from: body)
                    }
                    next(tag, reached)
                case .failure:
                    next(nil, priorReached)
                }
            }
        }

        // 3-way fault-tolerant resolution:
        // Direct mode: Path 1 (GitHub API) -> Path 2 (github.com/releases/latest redirect & HTML probe)
        // Mirror mode: Path 2 (<mirror>github.com/releases/latest probe) -> Path 3 (fallback Direct API + mirror-wrapped download)
        if mirrorPrefix.isEmpty {
            queryDirectGitHubAPI { tag, dl, reached in
                if let tag {
                    finalize(tag: tag, rawDownloadURL: dl, reachedServer: reached)
                    return
                }
                probeReleasesLatestHTML(priorReached: reached) { htmlTag, htmlReached in
                    finalize(tag: htmlTag, rawDownloadURL: nil, reachedServer: htmlReached)
                }
            }
        } else {
            probeReleasesLatestHTML(priorReached: false) { htmlTag, htmlReached in
                if let htmlTag {
                    finalize(tag: htmlTag, rawDownloadURL: nil, reachedServer: htmlReached)
                    return
                }
                queryDirectGitHubAPI { apiTag, apiDL, apiReached in
                    finalize(tag: apiTag, rawDownloadURL: apiDL, reachedServer: htmlReached || apiReached)
                }
            }
        }
    }
}

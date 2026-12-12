import AppKit
import CoreLocation
import CoreServices
import Foundation
import MapKit
import QuartzCore
import SystemConfiguration

private let appVersionString = "1.4.0-beta.7"
private let appAgent = "MacGPS/1.4.0-beta.7 (macOS desktop map picker)"
private let projectGitHubURL = URL(string: "https://github.com/chuupiAye/macgps")!
private let defaultSpanMeters: CLLocationDistance = 22_000 // District-level (区级) default view

enum SystemNetworkInspector {
    private static let dnsQueue = DispatchQueue(label: "local.movepin.desktop.dnsprobe")
    private static let stateLock = NSLock()
    private static var fakeIPProbeInFlight = false
    private static var lastFakeIPResult = false

    /// Serialized, non-stacking DNS probe checking whether Apple AI/relay hosts resolve into Clash/Mihomo's Fake-IP pool (198.18.0.0/15).
    static func detectFakeIPAsync(
        hosts: [String] = ["guzzoni.apple.com", "cp4.cloudflare.com", "apple-relay.cloudflare.com"],
        completion: @escaping (Bool) -> Void
    ) {
        stateLock.lock()
        if fakeIPProbeInFlight {
            let cached = lastFakeIPResult
            stateLock.unlock()
            completion(cached)
            return
        }
        fakeIPProbeInFlight = true
        stateLock.unlock()

        dnsQueue.async {
            var detected = false
            outer: for host in hosts {
                var hints = addrinfo()
                hints.ai_family = AF_INET
                hints.ai_socktype = SOCK_STREAM
                var result: UnsafeMutablePointer<addrinfo>?
                if getaddrinfo(host, nil, &hints, &result) == 0, let first = result {
                    defer { freeaddrinfo(first) }
                    var ptr: UnsafeMutablePointer<addrinfo>? = first
                    while let cur = ptr {
                        if let addr = cur.pointee.ai_addr {
                            var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                            if getnameinfo(addr, cur.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                                if ProxyModeClassifier.isFakeIPv4(String(cString: buf)) {
                                    detected = true
                                    break outer
                                }
                            }
                        }
                        ptr = cur.pointee.ai_next
                    }
                }
            }
            stateLock.lock()
            lastFakeIPResult = detected
            fakeIPProbeInFlight = false
            stateLock.unlock()
            completion(detected)
        }
    }

    static func detectProxyMode() -> ProxyModeKind {
        var http = false
        var https = false
        var socks = false
        var pac = false
        if let dict = SCDynamicStoreCopyProxies(nil) as? [String: Any] {
            http = (dict[kSCPropNetProxiesHTTPEnable as String] as? NSNumber)?.intValue == 1
            https = (dict[kSCPropNetProxiesHTTPSEnable as String] as? NSNumber)?.intValue == 1
            socks = (dict[kSCPropNetProxiesSOCKSEnable as String] as? NSNumber)?.intValue == 1
            pac = (dict[kSCPropNetProxiesProxyAutoConfigEnable as String] as? NSNumber)?.intValue == 1
        }
        let primaryInterface: String? = {
            guard let store = SCDynamicStoreCreate(nil, "MacGPS" as CFString, nil, nil),
                  let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any] else {
                return nil
            }
            return global["PrimaryInterface"] as? String
        }()

        // Only count a utun as a proxy TUN if it is the global PrimaryInterface OR carries a proxy TUN address (198.18.0.0/15),
        // avoiding false positives from Tailscale (100.64.x.x) or split-tunnel corporate VPNs.
        var proxyTunCount = 0
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            defer { freeifaddrs(first) }
            var ptr: UnsafeMutablePointer<ifaddrs>? = first
            while let cur = ptr {
                let name = String(cString: cur.pointee.ifa_name)
                let flags = Int32(cur.pointee.ifa_flags)
                let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
                if isUp && name.hasPrefix("utun"),
                   let addr = cur.pointee.ifa_addr,
                   addr.pointee.sa_family == UInt8(AF_INET) {
                    var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let ip = (getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0)
                        ? String(cString: buf)
                        : ""
                    if name == primaryInterface || ProxyModeClassifier.isFakeIPv4(ip) {
                        proxyTunCount += 1
                    }
                }
                ptr = cur.pointee.ifa_next
            }
        }
        return ProxyModeClassifier.classify(
            httpEnabled: http,
            httpsEnabled: https,
            socksEnabled: socks,
            pacEnabled: pac,
            activeIPv4UtunCount: proxyTunCount
        )
    }
}

enum SystemLocaleSwitcher {
    private static let backupKey = "originalAppleLocaleBackup"
    private static let absentSentinel = "__MACGPS_LOCALE_ABSENT__"

    private static func explicitGlobalAppleLocale() -> String? {
        guard let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLocale"] as? String,
              !global.isEmpty else {
            return nil
        }
        return global
    }

    static func currentAppleLocale() -> String {
        explicitGlobalAppleLocale() ?? Locale.current.identifier
    }

    static func hasBackup(defaults: UserDefaults) -> Bool {
        if let saved = defaults.string(forKey: backupKey), !saved.isEmpty {
            return true
        }
        return false
    }

    static func switchRegion(to regionCode: String, defaults: UserDefaults) -> (previous: String, updated: String) {
        let explicit = explicitGlobalAppleLocale()
        let current = explicit ?? Locale.current.identifier
        if !hasBackup(defaults: defaults) {
            defaults.set(explicit ?? absentSentinel, forKey: backupKey)
        }
        let target = RegionLocaleHelper.targetLocale(currentLocale: current, targetRegion: regionCode)
        CFPreferencesSetValue(
            "AppleLocale" as CFString,
            target as CFString,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        return (current, target)
    }

    static func restoreIfBackedUp(defaults: UserDefaults) -> String? {
        guard let saved = defaults.string(forKey: backupKey), !saved.isEmpty else {
            return nil
        }
        if saved == absentSentinel {
            CFPreferencesSetValue(
                "AppleLocale" as CFString,
                nil,
                kCFPreferencesAnyApplication,
                kCFPreferencesCurrentUser,
                kCFPreferencesAnyHost
            )
            CFPreferencesSynchronize(
                kCFPreferencesAnyApplication,
                kCFPreferencesCurrentUser,
                kCFPreferencesAnyHost
            )
            defaults.removeObject(forKey: backupKey)
            return "系统默认"
        }
        CFPreferencesSetValue(
            "AppleLocale" as CFString,
            saved as CFString,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        defaults.removeObject(forKey: backupKey)
        return saved
    }
}

enum SystemRestart {
    /// Requests a standard graceful macOS restart via loginwindow (apps can prompt to save work).
    static func requestGracefulRestart() -> OSStatus {
        var targetDesc = AEAddressDesc()
        let bundleID = Array("com.apple.loginwindow".utf8)
        let descErr = AECreateDesc(DescType(typeApplicationBundleID), bundleID, bundleID.count, &targetDesc)
        guard descErr == noErr else { return OSStatus(descErr) }
        defer { AEDisposeDesc(&targetDesc) }

        let permErr = AEDeterminePermissionToAutomateTarget(
            &targetDesc,
            AEEventClass(kCoreEventClass),
            AEEventID(kAERestart),
            true
        )
        guard permErr == noErr else { return permErr }

        var event = AppleEvent()
        let eventErr = AECreateAppleEvent(
            AEEventClass(kCoreEventClass),
            AEEventID(kAERestart),
            &targetDesc,
            AEReturnID(kAutoGenerateReturnID),
            AETransactionID(kAnyTransactionID),
            &event
        )
        guard eventErr == noErr else { return OSStatus(eventErr) }
        defer { AEDisposeDesc(&event) }

        var reply = AppleEvent()
        return AESendMessage(&event, &reply, AESendMode(kAENoReply), Int(kAEDefaultTimeout))
    }
}

/// Restricted ephemeral URLSession delegate that only follows HTTPS redirects on allowlisted Amap hosts.
final class AmapRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              let scheme = url.scheme?.lowercased(), (scheme == "https" || scheme == "http"),
              let host = url.host, MapShareLinkParser.isAllowedAmapHost(host) else {
            completionHandler(nil)
            return
        }
        var next = request
        if scheme == "http", var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            comps.scheme = "https"
            if let upgraded = comps.url { next.url = upgraded }
        }
        completionHandler(next)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, MKMapViewDelegate, NSWindowDelegate, NSTextFieldDelegate, NSGestureRecognizerDelegate {
    var window: NSWindow!
    var activeAboutSheet: ClosableSheetWindow?
    var activeDiagnosticsSheet: ClosableSheetWindow?
    var mapView: MKMapView!
    var activeAnnotation: ActiveLocationAnnotation!
    var savedAnnotations: [SavedPlaceAnnotation] = []
    var activeTileOverlay: ProviderTileOverlay?
    var activeLocalSearch: MKLocalSearch?
    var activeSearchTask: URLSessionDataTask?
    var activeLinkTask: URLSessionDataTask?
    var activeDiagTasks: [URLSessionDataTask] = []
    var lastDiagnosticsSnapshot: RegionDiagnosticsSnapshot?
    var lastErrorStatus: StatusMessage?
    var lastPreflightWarnings: [String] = []
    var lastPreflightProbes: NetworkProbeResults?
    var searchID = 0
    var busy = false
    var selected: LocationPoint = .defaultApplePark
    var savedPlaces: [SavedPlace] = []
    var currentMapProvider: MapProvider = MapProviderCatalog.defaultProvider
    var customMapConfig: CustomMapProviderConfig?
    var currentSearchEngine: MapSearchEngine = .appleMaps
    var syncCountryCodeBeta = false
    var countryCodePreference: String = CountryCodePreset.autoCode
    var resolvedGeocodedISO: String?
    let countryGeocoder = CLGeocoder()
    var geocodeWorkItem: DispatchWorkItem?
    var geocodeGeneration = 0
    var diagRefreshToken = 0
    var isDarkMode = false
    var recentsExpanded = false
    var revertingCoordinates = false
    var restartRecommended = false
    var toastTimer: DispatchWorkItem?
    var clickMonitor: Any?

    let defaults = UserDefaults.standard
    var searchCache: [String: (date: Date, items: [SearchResultItem])] = [:]
    let amapRedirectDelegate = AmapRedirectDelegate()
    let tileURLCache = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 0, directory: nil)
    lazy var tileSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = tileURLCache
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 12
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config)
    }()
    lazy var searchSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 12
        return URLSession(configuration: config)
    }()
    lazy var linkSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 12
        return URLSession(configuration: config, delegate: amapRedirectDelegate, delegateQueue: nil)
    }()

    // Floating Liquid Glass views
    var titlebarDragView: TitlebarDragView!
    var inspectorCard: GlassSurfaceView!
    var searchWell: TranslucentWellView!
    var searchField: NSTextField!
    var searchKeyBadge: NSTextField!
    var clearSearchButton: GlassIconButton!
    var privacyLabel: NSTextField!
    var resultsCard: GlassSurfaceView!
    var resultsStack: NSStackView!
    var resultsHeightConstraint: NSLayoutConstraint!

    // Permanent compact favorites capsule bar
    var favoritesSection: NSView!
    var favoritesDivider: HairlineView!
    var favoritesScroll: NSScrollView!
    var favoritesChipStack: NSStackView!

    var locationTitleLabel: NSTextField!
    var favoriteHeaderButton: GlassIconButton!
    var copyButton: GlassIconButton!
    var coordWell: TranslucentWellView!
    var latField: NSTextField!
    var lonField: NSTextField!
    var inputErrorLabel: NSTextField!

    var statusDot: NSView!
    var statusTitleLabel: NSTextField!
    var statusDetailScroll: NSScrollView!
    var statusDetailLabel: NSTextField!
    var statusDetailHeightConstraint: NSLayoutConstraint!
    var statusAIPromptButton: GlassPillButton!

    var applyButton: GlassPillButton!
    var restoreButton: GlassPillButton!
    var restartButton: GlassPillButton!

    // v1.4 Beta: Country-code cache sync & environment diagnostics
    var countrySyncWell: TranslucentWellView!
    var syncCountrySwitch: NSSwitch!
    var countryPickerContainer: NSStackView!
    var countryPopup: NSPopUpButton!
    var countryRowDetailLabel: NSTextField!
    var diagnosticsButton: NSButton!

    // Live diagnostics sheet labels
    var diagLocaleValue: NSTextField?
    var diagLocaleBadge: NSTextField?
    var diagPepValue: NSTextField?
    var diagPepBadge: NSTextField?
    var diagGeoValue: NSTextField?
    var diagGeoBadge: NSTextField?
    var diagProxyValue: NSTextField?
    var diagProxyBadge: NSTextField?
    var diagCountrydValue: NSTextField?
    var diagCountrydBadge: NSTextField?
    var diagAdviceLabel: NSTextField?
    var diagLocaleActionButton: GlassPillButton?

    var recentChevron: NSImageView!
    var recentCountLabel: NSTextField!
    var recentDisclosureBody: NSStackView!
    var recentListScroll: NSScrollView!
    var recentListHeightConstraint: NSLayoutConstraint!
    var recentListStack: NSStackView!
    var clearHistoryButton: NSButton!

    var providerGlass: GlassSurfaceView!
    var providerButton: GlassProviderPickerButton!
    var mapProviderMenu: NSMenu!
    var rightControlCluster: GlassClusterView!
    var utilityGlass: GlassSurfaceView!
    var aboutButton: GlassIconButton!
    var centerButton: GlassIconButton!
    var zoomGlass: GlassSurfaceView!
    var zoomInButton: GlassIconButton!
    var zoomOutButton: GlassIconButton!
    var compassGlass: GlassSurfaceView!
    var compassButton: CompassDialButton!

    var offlineBanner: GlassSurfaceView!
    var offlineLabel: NSTextField!
    var instructionPill: GlassSurfaceView!
    var attributionPill: GlassSurfaceView!
    var attributionLabel: NSTextField!
    var toastPill: GlassSurfaceView!
    var toastLabel: NSTextField!

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Version 1.1 stored searches in defaults and used the shared HTTP cache.
        if !defaults.bool(forKey: "migratedSearchPrivacyV12") || defaults.object(forKey: "searchCache") != nil {
            defaults.removeObject(forKey: "searchCache")
            URLCache.shared.removeAllCachedResponses()
            defaults.set(true, forKey: "migratedSearchPrivacyV12")
        }
        if let value = defaults.dictionary(forKey: "selection"), let point = LocationPoint.fromDictionary(value) {
            selected = point
        }
        let storedPlaces = defaults.array(forKey: "savedPlaces") as? [[String: Any]]
            ?? defaults.array(forKey: "recents") as? [[String: Any]]
            ?? []
        savedPlaces = LocationUILogic.sortSavedPlaces(storedPlaces.compactMap(SavedPlace.fromDictionary))

        let resolvedProvider = MapProviderCatalog.resolveStored(
            providerIDRaw: defaults.string(forKey: "mapProviderID"),
            customDict: defaults.dictionary(forKey: "customMapProvider")
        )
        currentMapProvider = resolvedProvider.provider
        customMapConfig = resolvedProvider.customConfig
        if let rawSearch = defaults.string(forKey: "searchEngine"),
           let engine = MapSearchEngine(rawValue: rawSearch) {
            currentSearchEngine = engine
        }
        if defaults.object(forKey: "syncCountryCodeBetaV2") != nil {
            syncCountryCodeBeta = defaults.bool(forKey: "syncCountryCodeBetaV2")
        } else if defaults.object(forKey: "syncCountryCodeBeta") != nil {
            syncCountryCodeBeta = defaults.bool(forKey: "syncCountryCodeBeta")
        } else {
            syncCountryCodeBeta = true
        }
        countryCodePreference = CountryCodePreset.normalizedPreference(defaults.string(forKey: "countryCodePreference"))

        setupMainMenu()
        setupWindow()
        isDarkMode = currentAppearanceIsDark()
        setupMapView()
        setupGlassOverlay()
        setupClickDismissMonitor()

        window.layoutIfNeeded()
        applyMapProvider(currentMapProvider, preserveViewport: false, announce: false)
        applySelectionToUI(selected, moveMap: true, fly: false, persist: false, resetStatus: false)
        renderSavedPlacesUI()
        refreshProviderUI()
        refreshCountrySyncUI()
        refreshDiagnosticsButtonBadge()
        scheduleCountryGeocode(for: selected)
        let initial = LocationUILogic.initialStatus(for: selected, lastOperation: defaults.dictionary(forKey: "lastOperation"))
        setStatus(initial)
        checkOSUpgradeNotice()
        setBusy(false)

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if busy { NSSound.beep(); return .terminateCancel }
        return .terminateNow
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if busy { NSSound.beep(); return false }
        return true
    }

    // MARK: - Menu & Window

    private func setupMainMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        menu.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "关于 MacGPS", action: #selector(about), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Mac位置修改", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let editItem = NSMenuItem()
        editItem.title = "编辑"
        menu.addItem(editItem)
        let edit = NSMenu(title: "编辑")
        editItem.submenu = edit
        for (title, selector, key) in [
            ("撤销", "undo:", "z"),
            ("剪切", "cut:", "x"),
            ("复制", "copy:", "c"),
            ("粘贴", "paste:", "v"),
            ("全选", "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: title, action: Selector(selector), keyEquivalent: key)
        }

        let viewItem = NSMenuItem()
        viewItem.title = "显示"
        menu.addItem(viewItem)
        let view = NSMenu(title: "显示")
        viewItem.submenu = view
        view.addItem(withTitle: "搜索地点或粘贴链接", action: #selector(focusSearch), keyEquivalent: "f")
        view.addItem(withTitle: "回到选定位置", action: #selector(centerPin), keyEquivalent: "0")
        view.addItem(.separator())
        let providerMenuItem = NSMenuItem(title: "地图提供商", action: nil, keyEquivalent: "")
        mapProviderMenu = NSMenu(title: "地图提供商")
        providerMenuItem.submenu = mapProviderMenu
        view.addItem(providerMenuItem)
        view.addItem(.separator())
        view.addItem(withTitle: "放大", action: #selector(zoomIn), keyEquivalent: "=")
        view.addItem(withTitle: "缩小", action: #selector(zoomOut), keyEquivalent: "-")
        view.addItem(.separator())
        view.addItem(withTitle: "环境诊断（Beta）…", action: #selector(openDiagnosticsClicked), keyEquivalent: "d")
        let aiPromptItem = NSMenuItem(title: "复制 AI 排障提示词", action: #selector(copyAIPromptFromMenuClicked), keyEquivalent: "P")
        aiPromptItem.keyEquivalentModifierMask = [.command, .shift]
        view.addItem(aiPromptItem)

        NSApp.mainMenu = menu
    }

    private func setupWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Mac位置修改"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 760, height: 560)
        window.backgroundColor = .windowBackgroundColor
        window.delegate = self
        window.setFrameAutosaveName("MacLocationWindow")
        window.center()

        let rootView = AppearanceObservingView(frame: window.contentRect(forFrameRect: window.frame))
        rootView.wantsLayer = true
        rootView.onAppearanceChange = { [weak self] in
            self?.handleAppearanceChange()
        }
        window.contentView = rootView
    }

    private func setupMapView() {
        guard let rootView = window.contentView else { return }
        mapView = MKMapView(frame: .zero)
        mapView.translatesAutoresizingMaskIntoConstraints = false
        mapView.delegate = self
        mapView.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
        mapView.showsUserLocation = false
        mapView.showsCompass = false
        mapView.showsZoomControls = false
        mapView.showsScale = false
        mapView.isRotateEnabled = true
        mapView.isPitchEnabled = false
        mapView.register(ActivePinAnnotationView.self, forAnnotationViewWithReuseIdentifier: ActivePinAnnotationView.reuseID)
        mapView.register(SavedPinAnnotationView.self, forAnnotationViewWithReuseIdentifier: SavedPinAnnotationView.reuseID)

        let click = NSClickGestureRecognizer(target: self, action: #selector(handleMapClick(_:)))
        click.delegate = self
        click.delaysPrimaryMouseButtonEvents = false
        mapView.addGestureRecognizer(click)

        activeAnnotation = ActiveLocationAnnotation(
            coordinate: toMapCoordinate(selected),
            title: selected.name
        )
        mapView.addAnnotation(activeAnnotation)

        rootView.addSubview(mapView)
        NSLayoutConstraint.activate([
            mapView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            mapView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            mapView.topAnchor.constraint(equalTo: rootView.topAnchor),
            mapView.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
        ])
    }

    // MARK: - Liquid Glass Floating UI

    private func setupGlassOverlay() {
        guard let rootView = window.contentView else { return }
        let safeTop = (window.contentLayoutGuide as? NSLayoutGuide)?.topAnchor ?? rootView.topAnchor

        titlebarDragView = TitlebarDragView()
        buildInspectorCard()
        buildResultsPopover()
        buildProviderPicker()
        buildRightControls()
        buildBannersAndPills()

        rootView.addSubview(titlebarDragView)
        rootView.addSubview(inspectorCard)
        rootView.addSubview(resultsCard)
        rootView.addSubview(providerGlass)
        rootView.addSubview(rightControlCluster)
        rootView.addSubview(offlineBanner)
        rootView.addSubview(instructionPill)
        rootView.addSubview(attributionPill)
        rootView.addSubview(toastPill)

        let offlineCenter = offlineBanner.centerXAnchor.constraint(equalTo: rootView.centerXAnchor, constant: 80)
        offlineCenter.priority = .defaultHigh
        let instructionCenter = instructionPill.centerXAnchor.constraint(equalTo: rootView.centerXAnchor, constant: 120)
        instructionCenter.priority = .defaultHigh

        NSLayoutConstraint.activate([
            titlebarDragView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            titlebarDragView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            titlebarDragView.topAnchor.constraint(equalTo: rootView.topAnchor),
            titlebarDragView.bottomAnchor.constraint(equalTo: safeTop, constant: 8),

            inspectorCard.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 12),
            inspectorCard.topAnchor.constraint(equalTo: safeTop, constant: 8),
            inspectorCard.widthAnchor.constraint(equalToConstant: 308),
            inspectorCard.bottomAnchor.constraint(lessThanOrEqualTo: rootView.bottomAnchor, constant: -14),

            resultsCard.leadingAnchor.constraint(equalTo: inspectorCard.leadingAnchor),
            resultsCard.trailingAnchor.constraint(equalTo: inspectorCard.trailingAnchor),
            resultsCard.topAnchor.constraint(equalTo: searchWell.bottomAnchor, constant: 8),
            resultsCard.bottomAnchor.constraint(lessThanOrEqualTo: rootView.bottomAnchor, constant: -20),

            rightControlCluster.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -14),
            rightControlCluster.topAnchor.constraint(equalTo: safeTop, constant: 8),

            providerGlass.trailingAnchor.constraint(equalTo: rightControlCluster.leadingAnchor, constant: -10),
            providerGlass.topAnchor.constraint(equalTo: rightControlCluster.topAnchor),
            providerGlass.heightAnchor.constraint(equalToConstant: 38),

            offlineBanner.topAnchor.constraint(equalTo: safeTop, constant: 10),
            offlineCenter,
            offlineBanner.leadingAnchor.constraint(greaterThanOrEqualTo: inspectorCard.trailingAnchor, constant: 14),
            offlineBanner.trailingAnchor.constraint(lessThanOrEqualTo: providerGlass.leadingAnchor, constant: -12),

            instructionCenter,
            instructionPill.bottomAnchor.constraint(equalTo: rootView.bottomAnchor, constant: -18),
            instructionPill.leadingAnchor.constraint(greaterThanOrEqualTo: inspectorCard.trailingAnchor, constant: 14),
            instructionPill.trailingAnchor.constraint(lessThanOrEqualTo: attributionPill.leadingAnchor, constant: -10),

            attributionPill.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -14),
            attributionPill.bottomAnchor.constraint(equalTo: rootView.bottomAnchor, constant: -18),

            toastPill.centerXAnchor.constraint(equalTo: instructionPill.centerXAnchor),
            toastPill.bottomAnchor.constraint(equalTo: instructionPill.topAnchor, constant: -10),
        ])
    }

    private func buildInspectorCard() {
        inspectorCard = GlassSurfaceView(
            cornerRadius: 24,
            style: .regular,
            interactive: false,
            allowsWindowDrag: true,
            fallbackMaterial: .hudWindow
        )

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        inspectorCard.contentContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: inspectorCard.contentContainer.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: inspectorCard.contentContainer.trailingAnchor),
            stack.topAnchor.constraint(equalTo: inspectorCard.contentContainer.topAnchor),
            stack.bottomAnchor.constraint(equalTo: inspectorCard.contentContainer.bottomAnchor),
        ])

        // 1. Search Section (Apple Maps search + Coordinates + Amap/Apple/Google Share Links)
        let searchSection = NSStackView()
        searchSection.orientation = .vertical
        searchSection.alignment = .leading
        searchSection.spacing = 7
        searchSection.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 11, right: 14)

        searchWell = TranslucentWellView(cornerRadius: 17)
        let searchIcon = makeSymbolView("magnifyingglass", size: 13.5, weight: .semibold, tint: .secondaryLabelColor)

        searchField = NSTextField()
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 12.5)
        searchField.textColor = .labelColor
        searchField.placeholderString = "搜索地点、坐标或粘贴高德链接"
        searchField.usesSingleLineMode = true
        searchField.cell?.isScrollable = true
        searchField.cell?.wraps = false
        searchField.delegate = self
        searchField.setAccessibilityLabel("搜索地点、坐标或粘贴高德链接")

        searchKeyBadge = makeLabel("⌘F", size: 10.5, weight: .medium, color: .tertiaryLabelColor)
        clearSearchButton = GlassIconButton(
            symbol: "xmark.circle.fill",
            pointSize: 13,
            weight: .medium,
            tint: .tertiaryLabelColor,
            tooltip: "清空搜索",
            accessibilityLabel: "清空搜索",
            hoverRadius: 10,
            target: self,
            action: #selector(clearSearchClicked)
        )
        clearSearchButton.isHidden = true

        searchWell.addSubview(searchIcon)
        searchWell.addSubview(searchField)
        searchWell.addSubview(searchKeyBadge)
        searchWell.addSubview(clearSearchButton)
        NSLayoutConstraint.activate([
            searchWell.heightAnchor.constraint(equalToConstant: 34),
            searchIcon.leadingAnchor.constraint(equalTo: searchWell.leadingAnchor, constant: 11),
            searchIcon.centerYAnchor.constraint(equalTo: searchWell.centerYAnchor),
            searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 7),
            searchField.centerYAnchor.constraint(equalTo: searchWell.centerYAnchor),
            searchField.trailingAnchor.constraint(equalTo: clearSearchButton.leadingAnchor, constant: -4),
            searchKeyBadge.trailingAnchor.constraint(equalTo: searchWell.trailingAnchor, constant: -11),
            searchKeyBadge.centerYAnchor.constraint(equalTo: searchWell.centerYAnchor),
            clearSearchButton.trailingAnchor.constraint(equalTo: searchWell.trailingAnchor, constant: -7),
            clearSearchButton.centerYAnchor.constraint(equalTo: searchWell.centerYAnchor),
            clearSearchButton.widthAnchor.constraint(equalToConstant: 20),
            clearSearchButton.heightAnchor.constraint(equalToConstant: 20),
        ])

        privacyLabel = makeWrappingLabel(
            LocationUILogic.disclosureText(mapProvider: currentMapProvider, searchEngine: currentSearchEngine),
            size: 10.5,
            color: .secondaryLabelColor
        )
        searchSection.addArrangedSubview(searchWell)
        searchSection.addArrangedSubview(privacyLabel)
        searchWell.widthAnchor.constraint(equalTo: searchSection.widthAnchor, constant: -28).isActive = true
        privacyLabel.widthAnchor.constraint(equalTo: searchSection.widthAnchor, constant: -28).isActive = true

        let sep1 = HairlineView()
        stack.addArrangedSubview(searchSection)
        stack.addArrangedSubview(sep1)
        searchSection.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        sep1.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 2. Permanent Compact Favorites Capsule Bar (visible whenever >= 1 favorite exists)
        favoritesSection = NSView()
        favoritesSection.translatesAutoresizingMaskIntoConstraints = false
        favoritesSection.isHidden = true

        let favHeader = makeLabel("常用收藏", size: 10.5, weight: .medium, color: .secondaryLabelColor)
        favoritesChipStack = NSStackView()
        favoritesChipStack.translatesAutoresizingMaskIntoConstraints = false
        favoritesChipStack.orientation = .horizontal
        favoritesChipStack.alignment = .centerY
        favoritesChipStack.spacing = 6

        favoritesScroll = NSScrollView()
        favoritesScroll.translatesAutoresizingMaskIntoConstraints = false
        favoritesScroll.drawsBackground = false
        favoritesScroll.hasHorizontalScroller = false
        favoritesScroll.hasVerticalScroller = false
        favoritesScroll.borderType = .noBorder
        favoritesScroll.documentView = favoritesChipStack

        favoritesSection.addSubview(favHeader)
        favoritesSection.addSubview(favoritesScroll)
        NSLayoutConstraint.activate([
            favHeader.leadingAnchor.constraint(equalTo: favoritesSection.leadingAnchor, constant: 16),
            favHeader.topAnchor.constraint(equalTo: favoritesSection.topAnchor, constant: 9),

            favoritesScroll.leadingAnchor.constraint(equalTo: favoritesSection.leadingAnchor, constant: 14),
            favoritesScroll.trailingAnchor.constraint(equalTo: favoritesSection.trailingAnchor, constant: -14),
            favoritesScroll.topAnchor.constraint(equalTo: favHeader.bottomAnchor, constant: 6),
            favoritesScroll.bottomAnchor.constraint(equalTo: favoritesSection.bottomAnchor, constant: -10),
            favoritesScroll.heightAnchor.constraint(equalToConstant: 28),
            favoritesChipStack.heightAnchor.constraint(equalToConstant: 28),
        ])

        favoritesDivider = HairlineView()
        favoritesDivider.isHidden = true
        stack.addArrangedSubview(favoritesSection)
        stack.addArrangedSubview(favoritesDivider)
        favoritesSection.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        favoritesDivider.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 3. Selection & Actions Section
        let selectionSection = NSStackView()
        selectionSection.orientation = .vertical
        selectionSection.alignment = .leading
        selectionSection.spacing = 11
        selectionSection.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 12, right: 16)

        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 10

        let badge = NSView()
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 11
        badge.layer?.cornerCurve = .continuous
        badge.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
        let pinIcon = makeSymbolView("mappin.and.ellipse", size: 17, weight: .semibold, tint: .controlAccentColor)
        badge.addSubview(pinIcon)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 36),
            badge.heightAnchor.constraint(equalToConstant: 36),
            pinIcon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            pinIcon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
        ])

        let titleStack = NSStackView()
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 2
        let subLabel = makeLabel("所选位置", size: 10.5, weight: .regular, color: .secondaryLabelColor)
        locationTitleLabel = makeLabel(selected.name, size: 16.5, weight: .semibold, color: .labelColor)
        locationTitleLabel.lineBreakMode = .byTruncatingTail
        locationTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleStack.addArrangedSubview(subLabel)
        titleStack.addArrangedSubview(locationTitleLabel)

        favoriteHeaderButton = GlassIconButton(
            symbol: "star",
            pointSize: 13.5,
            weight: .medium,
            tint: .secondaryLabelColor,
            tooltip: "收藏并在地图上标记",
            accessibilityLabel: "收藏当前位置",
            hoverRadius: 8,
            target: self,
            action: #selector(toggleHeaderFavorite)
        )
        copyButton = GlassIconButton(
            symbol: "doc.on.doc",
            pointSize: 13.5,
            weight: .medium,
            tint: .secondaryLabelColor,
            tooltip: "复制坐标",
            accessibilityLabel: "复制坐标",
            hoverRadius: 8,
            target: self,
            action: #selector(copyCoordinates)
        )
        NSLayoutConstraint.activate([
            favoriteHeaderButton.widthAnchor.constraint(equalToConstant: 28),
            favoriteHeaderButton.heightAnchor.constraint(equalToConstant: 28),
            copyButton.widthAnchor.constraint(equalToConstant: 28),
            copyButton.heightAnchor.constraint(equalToConstant: 28),
        ])

        headerRow.addArrangedSubview(badge)
        headerRow.addArrangedSubview(titleStack)
        headerRow.addArrangedSubview(favoriteHeaderButton)
        headerRow.addArrangedSubview(copyButton)
        headerRow.setCustomSpacing(4, after: favoriteHeaderButton)
        titleStack.setContentHuggingPriority(.defaultLow, for: .horizontal)

        // Coordinate Inputs Group
        coordWell = TranslucentWellView(cornerRadius: 12)
        latField = makeCoordTextField(label: "纬度")
        lonField = makeCoordTextField(label: "经度")
        let latRow = makeCoordRow(title: "纬度", field: latField)
        let coordDivider = HairlineView()
        let lonRow = makeCoordRow(title: "经度", field: lonField)

        let coordStack = NSStackView(views: [latRow, coordDivider, lonRow])
        coordStack.translatesAutoresizingMaskIntoConstraints = false
        coordStack.orientation = .vertical
        coordStack.alignment = .leading
        coordStack.spacing = 0
        coordWell.addSubview(coordStack)
        NSLayoutConstraint.activate([
            coordStack.leadingAnchor.constraint(equalTo: coordWell.leadingAnchor, constant: 12),
            coordStack.trailingAnchor.constraint(equalTo: coordWell.trailingAnchor, constant: -12),
            coordStack.topAnchor.constraint(equalTo: coordWell.topAnchor),
            coordStack.bottomAnchor.constraint(equalTo: coordWell.bottomAnchor),
            latRow.widthAnchor.constraint(equalTo: coordStack.widthAnchor),
            coordDivider.widthAnchor.constraint(equalTo: coordStack.widthAnchor),
            lonRow.widthAnchor.constraint(equalTo: coordStack.widthAnchor),
        ])

        inputErrorLabel = makeWrappingLabel(LocationUILogic.invalidCoordinateError, size: 11, color: .systemRed)
        inputErrorLabel.isHidden = true

        // v1.4 Beta: Optional Country Code Cache Sync + GeoServices Cache Cleanup
        countrySyncWell = TranslucentWellView(cornerRadius: 12)
        let countryWellStack = NSStackView()
        countryWellStack.translatesAutoresizingMaskIntoConstraints = false
        countryWellStack.orientation = .vertical
        countryWellStack.alignment = .leading
        countryWellStack.spacing = 0

        let toggleRow = NSView()
        toggleRow.translatesAutoresizingMaskIntoConstraints = false
        let syncTitleLabel = makeLabel("海外地区同步", size: 12, weight: .medium, color: .labelColor)
        syncTitleLabel.setContentHuggingPriority(.required, for: .horizontal)

        let betaPill = NSView()
        betaPill.translatesAutoresizingMaskIntoConstraints = false
        betaPill.wantsLayer = true
        betaPill.layer?.cornerRadius = 5
        betaPill.layer?.cornerCurve = .continuous
        betaPill.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.18).cgColor
        let betaText = makeLabel("Beta", size: 9.5, weight: .semibold, color: .systemOrange)
        betaPill.addSubview(betaText)
        NSLayoutConstraint.activate([
            betaText.leadingAnchor.constraint(equalTo: betaPill.leadingAnchor, constant: 5),
            betaText.trailingAnchor.constraint(equalTo: betaPill.trailingAnchor, constant: -5),
            betaText.topAnchor.constraint(equalTo: betaPill.topAnchor, constant: 1.5),
            betaText.bottomAnchor.constraint(equalTo: betaPill.bottomAnchor, constant: -1.5),
        ])

        syncCountrySwitch = NSSwitch()
        syncCountrySwitch.translatesAutoresizingMaskIntoConstraints = false
        syncCountrySwitch.controlSize = .mini
        syncCountrySwitch.state = syncCountryCodeBeta ? .on : .off
        syncCountrySwitch.target = self
        syncCountrySwitch.action = #selector(syncCountryToggled)
        syncCountrySwitch.toolTip = "实验性功能：同步改写并锁定 countryd 国家码缓存并清理地图缓存，尝试去除苹果地图高德标并解锁地区功能"
        syncCountrySwitch.setAccessibilityLabel("同步国家码 Beta")

        toggleRow.addSubview(syncTitleLabel)
        toggleRow.addSubview(betaPill)
        toggleRow.addSubview(syncCountrySwitch)
        NSLayoutConstraint.activate([
            toggleRow.heightAnchor.constraint(equalToConstant: 34),
            syncTitleLabel.leadingAnchor.constraint(equalTo: toggleRow.leadingAnchor),
            syncTitleLabel.centerYAnchor.constraint(equalTo: toggleRow.centerYAnchor),
            betaPill.leadingAnchor.constraint(equalTo: syncTitleLabel.trailingAnchor, constant: 6),
            betaPill.centerYAnchor.constraint(equalTo: toggleRow.centerYAnchor),
            syncCountrySwitch.trailingAnchor.constraint(equalTo: toggleRow.trailingAnchor),
            syncCountrySwitch.centerYAnchor.constraint(equalTo: toggleRow.centerYAnchor),
        ])

        countryPickerContainer = NSStackView()
        countryPickerContainer.translatesAutoresizingMaskIntoConstraints = false
        countryPickerContainer.orientation = .vertical
        countryPickerContainer.alignment = .leading
        countryPickerContainer.spacing = 5
        countryPickerContainer.isHidden = !syncCountryCodeBeta

        let countryDivider = HairlineView()
        let pickerRow = NSView()
        pickerRow.translatesAutoresizingMaskIntoConstraints = false
        let countryPickerLabel = makeLabel("目标国家", size: 11.5, weight: .regular, color: .secondaryLabelColor)
        countryPickerLabel.setContentHuggingPriority(.required, for: .horizontal)

        countryPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        countryPopup.translatesAutoresizingMaskIntoConstraints = false
        countryPopup.controlSize = .small
        countryPopup.font = .systemFont(ofSize: 11.5)
        countryPopup.target = self
        countryPopup.action = #selector(countryPresetChanged)
        countryPopup.setAccessibilityLabel("目标国家码")
        for preset in CountryCodePreset.presets {
            countryPopup.addItem(withTitle: preset.label)
            countryPopup.lastItem?.representedObject = preset.code
        }

        pickerRow.addSubview(countryPickerLabel)
        pickerRow.addSubview(countryPopup)
        NSLayoutConstraint.activate([
            pickerRow.heightAnchor.constraint(equalToConstant: 28),
            countryPickerLabel.leadingAnchor.constraint(equalTo: pickerRow.leadingAnchor),
            countryPickerLabel.centerYAnchor.constraint(equalTo: pickerRow.centerYAnchor),
            countryPopup.leadingAnchor.constraint(greaterThanOrEqualTo: countryPickerLabel.trailingAnchor, constant: 8),
            countryPopup.trailingAnchor.constraint(equalTo: pickerRow.trailingAnchor),
            countryPopup.centerYAnchor.constraint(equalTo: pickerRow.centerYAnchor),
            countryPopup.widthAnchor.constraint(lessThanOrEqualToConstant: 162),
        ])

        countryRowDetailLabel = makeWrappingLabel("应用时备份并锁定 countryd 缓存，同时清理地图缓存。", size: 10, color: .tertiaryLabelColor)

        countryPickerContainer.addArrangedSubview(countryDivider)
        countryPickerContainer.addArrangedSubview(pickerRow)
        countryPickerContainer.addArrangedSubview(countryRowDetailLabel)
        countryPickerContainer.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)
        NSLayoutConstraint.activate([
            countryDivider.widthAnchor.constraint(equalTo: countryPickerContainer.widthAnchor),
            pickerRow.widthAnchor.constraint(equalTo: countryPickerContainer.widthAnchor),
            countryRowDetailLabel.widthAnchor.constraint(equalTo: countryPickerContainer.widthAnchor),
        ])

        countryWellStack.addArrangedSubview(toggleRow)
        countryWellStack.addArrangedSubview(countryPickerContainer)
        countrySyncWell.addSubview(countryWellStack)
        NSLayoutConstraint.activate([
            countryWellStack.leadingAnchor.constraint(equalTo: countrySyncWell.leadingAnchor, constant: 12),
            countryWellStack.trailingAnchor.constraint(equalTo: countrySyncWell.trailingAnchor, constant: -12),
            countryWellStack.topAnchor.constraint(equalTo: countrySyncWell.topAnchor),
            countryWellStack.bottomAnchor.constraint(equalTo: countrySyncWell.bottomAnchor),
            toggleRow.widthAnchor.constraint(equalTo: countryWellStack.widthAnchor),
            countryPickerContainer.widthAnchor.constraint(equalTo: countryWellStack.widthAnchor),
        ])

        // Status Strip
        let statusRow = NSView()
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        statusDot = NSView()
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 3
        statusDot.layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor

        statusTitleLabel = makeLabel("尚未应用", size: 11, weight: .medium, color: .secondaryLabelColor)
        statusTitleLabel.lineBreakMode = .byTruncatingTail

        statusDetailLabel = makeWrappingLabel("", size: 11, color: .secondaryLabelColor)
        statusDetailLabel.isSelectable = false

        statusDetailScroll = NSScrollView()
        statusDetailScroll.translatesAutoresizingMaskIntoConstraints = false
        statusDetailScroll.drawsBackground = false
        statusDetailScroll.hasVerticalScroller = true
        statusDetailScroll.autohidesScrollers = true
        statusDetailScroll.borderType = .noBorder
        let detailDoc = FlippedView()
        detailDoc.translatesAutoresizingMaskIntoConstraints = false
        detailDoc.addSubview(statusDetailLabel)
        statusDetailScroll.documentView = detailDoc
        statusDetailHeightConstraint = statusDetailScroll.heightAnchor.constraint(equalToConstant: 0)
        statusDetailHeightConstraint.priority = .defaultHigh
        statusDetailScroll.isHidden = true

        statusRow.addSubview(statusDot)
        statusRow.addSubview(statusTitleLabel)
        statusRow.addSubview(statusDetailScroll)
        NSLayoutConstraint.activate([
            statusDot.leadingAnchor.constraint(equalTo: statusRow.leadingAnchor, constant: 2),
            statusDot.topAnchor.constraint(equalTo: statusRow.topAnchor, constant: 4.5),
            statusDot.widthAnchor.constraint(equalToConstant: 6),
            statusDot.heightAnchor.constraint(equalToConstant: 6),

            statusTitleLabel.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 7),
            statusTitleLabel.trailingAnchor.constraint(equalTo: statusRow.trailingAnchor),
            statusTitleLabel.topAnchor.constraint(equalTo: statusRow.topAnchor),

            statusDetailScroll.leadingAnchor.constraint(equalTo: statusTitleLabel.leadingAnchor),
            statusDetailScroll.trailingAnchor.constraint(equalTo: statusRow.trailingAnchor),
            statusDetailScroll.topAnchor.constraint(equalTo: statusTitleLabel.bottomAnchor, constant: 4),
            statusDetailScroll.bottomAnchor.constraint(equalTo: statusRow.bottomAnchor),
            statusDetailHeightConstraint,

            detailDoc.widthAnchor.constraint(equalTo: statusDetailScroll.contentView.widthAnchor),
            statusDetailLabel.leadingAnchor.constraint(equalTo: detailDoc.leadingAnchor),
            statusDetailLabel.trailingAnchor.constraint(equalTo: detailDoc.trailingAnchor),
            statusDetailLabel.topAnchor.constraint(equalTo: detailDoc.topAnchor),
            statusDetailLabel.bottomAnchor.constraint(equalTo: detailDoc.bottomAnchor),
        ])

        let actionsRow = NSStackView()
        actionsRow.orientation = .horizontal
        actionsRow.alignment = .centerY
        actionsRow.distribution = .fill
        actionsRow.spacing = 8

        applyButton = GlassButtonFactory.makeActionButton(title: "应用位置", primary: true, target: self, action: #selector(applyClicked))
        restoreButton = GlassButtonFactory.makeActionButton(title: "恢复定位", primary: false, target: self, action: #selector(restoreClicked))
        actionsRow.addArrangedSubview(applyButton)
        actionsRow.addArrangedSubview(restoreButton)
        NSLayoutConstraint.activate([
            applyButton.widthAnchor.constraint(equalTo: restoreButton.widthAnchor, multiplier: 1.25),
        ])

        restartButton = GlassButtonFactory.makeRestartButton(target: self, action: #selector(restartClicked))
        let restartNote = makeLabel("应用或恢复后，需重启 Mac 生效", size: 10.5, weight: .regular, color: .tertiaryLabelColor)
        restartNote.alignment = .center

        diagnosticsButton = NSButton(title: "环境诊断与修复（高德标 / News / 代理）", target: self, action: #selector(openDiagnosticsClicked))
        diagnosticsButton.translatesAutoresizingMaskIntoConstraints = false
        diagnosticsButton.isBordered = false
        diagnosticsButton.font = .systemFont(ofSize: 11, weight: .medium)
        diagnosticsButton.contentTintColor = .controlAccentColor
        diagnosticsButton.alignment = .center
        diagnosticsButton.toolTip = "一键检测系统地区、Apple 出口、国际地图瓦片、代理 TUN 模式与 countryd 缓存"

        statusAIPromptButton = GlassPillButton(
            title: "复制 AI 排障提示词（交给电脑 AI 排查）",
            symbol: "sparkles",
            style: .secondary,
            height: 26,
            fontSize: 11,
            target: self,
            action: #selector(copyAIPromptFromErrorClicked)
        )
        statusAIPromptButton.toolTip = "复制包含本次报错与本机脱敏环境信息的排障提示词，粘贴给本机 AI Agent 即可继续排查修复"
        statusAIPromptButton.isHidden = true

        selectionSection.addArrangedSubview(headerRow)
        selectionSection.addArrangedSubview(coordWell)
        selectionSection.addArrangedSubview(inputErrorLabel)
        selectionSection.addArrangedSubview(countrySyncWell)
        selectionSection.addArrangedSubview(statusRow)
        selectionSection.addArrangedSubview(statusAIPromptButton)
        selectionSection.addArrangedSubview(actionsRow)
        selectionSection.addArrangedSubview(restartButton)
        selectionSection.addArrangedSubview(restartNote)
        selectionSection.addArrangedSubview(diagnosticsButton)
        selectionSection.setCustomSpacing(8, after: coordWell)
        selectionSection.setCustomSpacing(6, after: statusRow)
        selectionSection.setCustomSpacing(8, after: actionsRow)
        selectionSection.setCustomSpacing(5, after: restartButton)
        selectionSection.setCustomSpacing(4, after: restartNote)

        let selectionRows: [NSView] = [headerRow, coordWell!, inputErrorLabel!, countrySyncWell!, statusRow, statusAIPromptButton!, actionsRow, restartButton!, restartNote, diagnosticsButton!]
        for child in selectionRows {
            child.widthAnchor.constraint(equalTo: selectionSection.widthAnchor, constant: -32).isActive = true
        }

        let sep2 = HairlineView()
        stack.addArrangedSubview(selectionSection)
        stack.addArrangedSubview(sep2)
        selectionSection.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        sep2.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 4. Collapsible Location Records Section
        let recentSection = NSStackView()
        recentSection.orientation = .vertical
        recentSection.alignment = .leading
        recentSection.spacing = 0
        recentSection.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 6, right: 10)

        let disclosureHeader = InteractiveRowButton(cornerRadius: 10)
        disclosureHeader.onClick = { [weak self] in self?.toggleRecents() }
        let bookmarkIcon = makeSymbolView("bookmark", size: 12.5, weight: .medium, tint: .secondaryLabelColor)
        let recentLabel = makeLabel("位置记录", size: 11.5, weight: .medium, color: .secondaryLabelColor)
        recentCountLabel = makeLabel("0", size: 10.5, weight: .regular, color: .tertiaryLabelColor)
        recentChevron = makeSymbolView("chevron.right", size: 10, weight: .semibold, tint: .tertiaryLabelColor)

        disclosureHeader.addSubview(bookmarkIcon)
        disclosureHeader.addSubview(recentLabel)
        disclosureHeader.addSubview(recentCountLabel)
        disclosureHeader.addSubview(recentChevron)
        NSLayoutConstraint.activate([
            disclosureHeader.heightAnchor.constraint(equalToConstant: 34),
            bookmarkIcon.leadingAnchor.constraint(equalTo: disclosureHeader.leadingAnchor, constant: 6),
            bookmarkIcon.centerYAnchor.constraint(equalTo: disclosureHeader.centerYAnchor),
            recentLabel.leadingAnchor.constraint(equalTo: bookmarkIcon.trailingAnchor, constant: 7),
            recentLabel.centerYAnchor.constraint(equalTo: disclosureHeader.centerYAnchor),
            recentChevron.trailingAnchor.constraint(equalTo: disclosureHeader.trailingAnchor, constant: -6),
            recentChevron.centerYAnchor.constraint(equalTo: disclosureHeader.centerYAnchor),
            recentCountLabel.trailingAnchor.constraint(equalTo: recentChevron.leadingAnchor, constant: -6),
            recentCountLabel.centerYAnchor.constraint(equalTo: disclosureHeader.centerYAnchor),
        ])

        recentDisclosureBody = NSStackView()
        recentDisclosureBody.orientation = .vertical
        recentDisclosureBody.alignment = .leading
        recentDisclosureBody.spacing = 6
        recentDisclosureBody.edgeInsets = NSEdgeInsets(top: 4, left: 2, bottom: 6, right: 2)
        recentDisclosureBody.isHidden = true

        recentListStack = NSStackView()
        recentListStack.translatesAutoresizingMaskIntoConstraints = false
        recentListStack.orientation = .vertical
        recentListStack.alignment = .leading
        recentListStack.spacing = 2

        let recentDoc = FlippedView()
        recentDoc.translatesAutoresizingMaskIntoConstraints = false
        recentDoc.addSubview(recentListStack)
        recentListScroll = NSScrollView()
        recentListScroll.translatesAutoresizingMaskIntoConstraints = false
        recentListScroll.drawsBackground = false
        recentListScroll.hasVerticalScroller = true
        recentListScroll.autohidesScrollers = true
        recentListScroll.borderType = .noBorder
        recentListScroll.documentView = recentDoc
        recentListHeightConstraint = recentListScroll.heightAnchor.constraint(equalToConstant: 0)
        recentListHeightConstraint.priority = .defaultHigh
        NSLayoutConstraint.activate([
            recentListHeightConstraint,
            recentDoc.widthAnchor.constraint(equalTo: recentListScroll.contentView.widthAnchor),
            recentListStack.leadingAnchor.constraint(equalTo: recentDoc.leadingAnchor),
            recentListStack.trailingAnchor.constraint(equalTo: recentDoc.trailingAnchor),
            recentListStack.topAnchor.constraint(equalTo: recentDoc.topAnchor),
            recentListStack.bottomAnchor.constraint(equalTo: recentDoc.bottomAnchor),
        ])

        clearHistoryButton = NSButton(title: "清除本机位置记录…", target: self, action: #selector(clearHistoryClicked))
        clearHistoryButton.translatesAutoresizingMaskIntoConstraints = false
        clearHistoryButton.isBordered = false
        clearHistoryButton.font = .systemFont(ofSize: 11.5, weight: .regular)
        clearHistoryButton.contentTintColor = .controlAccentColor

        recentDisclosureBody.addArrangedSubview(recentListScroll)
        recentDisclosureBody.addArrangedSubview(clearHistoryButton)
        recentListScroll.widthAnchor.constraint(equalTo: recentDisclosureBody.widthAnchor, constant: -4).isActive = true

        recentSection.addArrangedSubview(disclosureHeader)
        recentSection.addArrangedSubview(recentDisclosureBody)
        disclosureHeader.widthAnchor.constraint(equalTo: recentSection.widthAnchor, constant: -20).isActive = true
        recentDisclosureBody.widthAnchor.constraint(equalTo: recentSection.widthAnchor, constant: -20).isActive = true

        stack.addArrangedSubview(recentSection)
        recentSection.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func buildResultsPopover() {
        resultsCard = GlassSurfaceView(cornerRadius: 18, style: .regular, interactive: false, fallbackMaterial: .popover)
        resultsCard.isHidden = true

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        resultsStack = NSStackView()
        resultsStack.translatesAutoresizingMaskIntoConstraints = false
        resultsStack.orientation = .vertical
        resultsStack.alignment = .leading
        resultsStack.spacing = 2
        resultsStack.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)

        let resultsDoc = FlippedView()
        resultsDoc.translatesAutoresizingMaskIntoConstraints = false
        resultsDoc.addSubview(resultsStack)
        scroll.documentView = resultsDoc
        resultsCard.contentContainer.addSubview(scroll)
        resultsHeightConstraint = scroll.heightAnchor.constraint(equalToConstant: 44)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: resultsCard.contentContainer.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: resultsCard.contentContainer.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: resultsCard.contentContainer.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: resultsCard.contentContainer.bottomAnchor),
            resultsHeightConstraint,
            resultsDoc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            resultsStack.leadingAnchor.constraint(equalTo: resultsDoc.leadingAnchor),
            resultsStack.trailingAnchor.constraint(equalTo: resultsDoc.trailingAnchor),
            resultsStack.topAnchor.constraint(equalTo: resultsDoc.topAnchor),
            resultsStack.bottomAnchor.constraint(equalTo: resultsDoc.bottomAnchor),
        ])
    }

    private func buildProviderPicker() {
        providerGlass = GlassSurfaceView(cornerRadius: 19, style: .regular, interactive: true, fallbackMaterial: .hudWindow)
        providerButton = GlassProviderPickerButton(
            title: currentMapProvider.shortName,
            symbol: currentMapProvider.symbolName
        )
        providerButton.onClick = { [weak self] in
            self?.showProviderPickerMenu()
        }
        providerGlass.contentContainer.addSubview(providerButton)
        NSLayoutConstraint.activate([
            providerButton.leadingAnchor.constraint(equalTo: providerGlass.contentContainer.leadingAnchor),
            providerButton.trailingAnchor.constraint(equalTo: providerGlass.contentContainer.trailingAnchor),
            providerButton.topAnchor.constraint(equalTo: providerGlass.contentContainer.topAnchor),
            providerButton.bottomAnchor.constraint(equalTo: providerGlass.contentContainer.bottomAnchor),
        ])
    }

    private func buildRightControls() {
        rightControlCluster = GlassClusterView(spacing: 10)
        let clusterStack = NSStackView()
        clusterStack.translatesAutoresizingMaskIntoConstraints = false
        clusterStack.orientation = .vertical
        clusterStack.alignment = .centerX
        clusterStack.spacing = 10

        utilityGlass = GlassSurfaceView(cornerRadius: 19, style: .regular, interactive: true, fallbackMaterial: .hudWindow)
        aboutButton = GlassIconButton(
            symbol: "info.circle",
            pointSize: 15,
            weight: .medium,
            tint: .labelColor,
            tooltip: "关于 MacGPS · 给项目标 Star / 联系作者",
            accessibilityLabel: "关于 MacGPS",
            hoverRadius: 12,
            target: self,
            action: #selector(about)
        )
        let utilDivider = HairlineView()
        centerButton = GlassIconButton(
            symbol: "location.fill",
            pointSize: 14.5,
            weight: .medium,
            tint: .controlAccentColor,
            tooltip: "回到选定位置 ⌘0",
            accessibilityLabel: "回到选定位置",
            hoverRadius: 12,
            target: self,
            action: #selector(centerPin)
        )
        let utilStack = NSStackView(views: [aboutButton, utilDivider, centerButton])
        utilStack.translatesAutoresizingMaskIntoConstraints = false
        utilStack.orientation = .vertical
        utilStack.alignment = .centerX
        utilStack.spacing = 0
        utilityGlass.contentContainer.addSubview(utilStack)
        NSLayoutConstraint.activate([
            utilityGlass.widthAnchor.constraint(equalToConstant: 38),
            utilStack.leadingAnchor.constraint(equalTo: utilityGlass.contentContainer.leadingAnchor),
            utilStack.trailingAnchor.constraint(equalTo: utilityGlass.contentContainer.trailingAnchor),
            utilStack.topAnchor.constraint(equalTo: utilityGlass.contentContainer.topAnchor),
            utilStack.bottomAnchor.constraint(equalTo: utilityGlass.contentContainer.bottomAnchor),
            aboutButton.widthAnchor.constraint(equalToConstant: 38),
            aboutButton.heightAnchor.constraint(equalToConstant: 37),
            utilDivider.widthAnchor.constraint(equalToConstant: 20),
            centerButton.widthAnchor.constraint(equalToConstant: 38),
            centerButton.heightAnchor.constraint(equalToConstant: 37),
        ])

        zoomGlass = GlassSurfaceView(cornerRadius: 19, style: .regular, interactive: true, fallbackMaterial: .hudWindow)
        zoomInButton = GlassIconButton(
            symbol: "plus",
            pointSize: 15,
            weight: .medium,
            tint: .labelColor,
            tooltip: "放大 ⌘+",
            accessibilityLabel: "放大",
            hoverRadius: 12,
            target: self,
            action: #selector(zoomIn)
        )
        let zoomDivider = HairlineView()
        zoomOutButton = GlassIconButton(
            symbol: "minus",
            pointSize: 15,
            weight: .medium,
            tint: .labelColor,
            tooltip: "缩小 ⌘-",
            accessibilityLabel: "缩小",
            hoverRadius: 12,
            target: self,
            action: #selector(zoomOut)
        )
        let zoomStack = NSStackView(views: [zoomInButton, zoomDivider, zoomOutButton])
        zoomStack.translatesAutoresizingMaskIntoConstraints = false
        zoomStack.orientation = .vertical
        zoomStack.alignment = .centerX
        zoomStack.spacing = 0
        zoomGlass.contentContainer.addSubview(zoomStack)
        NSLayoutConstraint.activate([
            zoomGlass.widthAnchor.constraint(equalToConstant: 38),
            zoomStack.leadingAnchor.constraint(equalTo: zoomGlass.contentContainer.leadingAnchor),
            zoomStack.trailingAnchor.constraint(equalTo: zoomGlass.contentContainer.trailingAnchor),
            zoomStack.topAnchor.constraint(equalTo: zoomGlass.contentContainer.topAnchor),
            zoomStack.bottomAnchor.constraint(equalTo: zoomGlass.contentContainer.bottomAnchor),
            zoomInButton.widthAnchor.constraint(equalToConstant: 38),
            zoomInButton.heightAnchor.constraint(equalToConstant: 37),
            zoomDivider.widthAnchor.constraint(equalToConstant: 20),
            zoomOutButton.widthAnchor.constraint(equalToConstant: 38),
            zoomOutButton.heightAnchor.constraint(equalToConstant: 37),
        ])

        compassGlass = GlassSurfaceView(cornerRadius: 19, style: .regular, interactive: true, fallbackMaterial: .hudWindow)
        compassButton = CompassDialButton(tooltip: "指南针（点击恢复正北 / 区级视野）", target: self, action: #selector(compassClicked))
        compassGlass.contentContainer.addSubview(compassButton)
        NSLayoutConstraint.activate([
            compassGlass.widthAnchor.constraint(equalToConstant: 38),
            compassGlass.heightAnchor.constraint(equalToConstant: 38),
            compassButton.leadingAnchor.constraint(equalTo: compassGlass.contentContainer.leadingAnchor),
            compassButton.trailingAnchor.constraint(equalTo: compassGlass.contentContainer.trailingAnchor),
            compassButton.topAnchor.constraint(equalTo: compassGlass.contentContainer.topAnchor),
            compassButton.bottomAnchor.constraint(equalTo: compassGlass.contentContainer.bottomAnchor),
        ])

        clusterStack.addArrangedSubview(utilityGlass)
        clusterStack.addArrangedSubview(zoomGlass)
        clusterStack.addArrangedSubview(compassGlass)
        rightControlCluster.contentContainer.addSubview(clusterStack)
        NSLayoutConstraint.activate([
            clusterStack.leadingAnchor.constraint(equalTo: rightControlCluster.contentContainer.leadingAnchor),
            clusterStack.trailingAnchor.constraint(equalTo: rightControlCluster.contentContainer.trailingAnchor),
            clusterStack.topAnchor.constraint(equalTo: rightControlCluster.contentContainer.topAnchor),
            clusterStack.bottomAnchor.constraint(equalTo: rightControlCluster.contentContainer.bottomAnchor),
        ])
    }

    private func buildBannersAndPills() {
        offlineBanner = GlassSurfaceView(cornerRadius: 16, style: .regular, interactive: false, fallbackMaterial: .hudWindow)
        offlineBanner.isHidden = true
        offlineLabel = makeLabel("地图暂时无法加载。你仍可以输入坐标、粘贴分享链接或切换地图提供商。", size: 11.5, weight: .medium, color: .secondaryLabelColor)
        offlineLabel.lineBreakMode = .byTruncatingTail
        offlineBanner.contentContainer.addSubview(offlineLabel)
        NSLayoutConstraint.activate([
            offlineLabel.leadingAnchor.constraint(equalTo: offlineBanner.contentContainer.leadingAnchor, constant: 14),
            offlineLabel.trailingAnchor.constraint(equalTo: offlineBanner.contentContainer.trailingAnchor, constant: -14),
            offlineLabel.topAnchor.constraint(equalTo: offlineBanner.contentContainer.topAnchor, constant: 8),
            offlineLabel.bottomAnchor.constraint(equalTo: offlineBanner.contentContainer.bottomAnchor, constant: -8),
        ])

        instructionPill = GlassSurfaceView(cornerRadius: 16, style: .regular, interactive: false, fallbackMaterial: .hudWindow)
        let instructionLabel = makeLabel("点击地图或拖动红色标记来选点", size: 11.5, weight: .medium, color: .secondaryLabelColor)
        instructionPill.contentContainer.addSubview(instructionLabel)
        NSLayoutConstraint.activate([
            instructionLabel.leadingAnchor.constraint(equalTo: instructionPill.contentContainer.leadingAnchor, constant: 14),
            instructionLabel.trailingAnchor.constraint(equalTo: instructionPill.contentContainer.trailingAnchor, constant: -14),
            instructionLabel.topAnchor.constraint(equalTo: instructionPill.contentContainer.topAnchor, constant: 7),
            instructionLabel.bottomAnchor.constraint(equalTo: instructionPill.contentContainer.bottomAnchor, constant: -7),
        ])

        attributionPill = GlassSurfaceView(cornerRadius: 12, style: .clear, interactive: false, fallbackMaterial: .hudWindow)
        attributionPill.isHidden = true
        attributionLabel = makeLabel("", size: 10, weight: .medium, color: .secondaryLabelColor)
        attributionLabel.lineBreakMode = .byTruncatingTail
        attributionPill.contentContainer.addSubview(attributionLabel)
        NSLayoutConstraint.activate([
            attributionLabel.leadingAnchor.constraint(equalTo: attributionPill.contentContainer.leadingAnchor, constant: 10),
            attributionLabel.trailingAnchor.constraint(equalTo: attributionPill.contentContainer.trailingAnchor, constant: -10),
            attributionLabel.topAnchor.constraint(equalTo: attributionPill.contentContainer.topAnchor, constant: 5),
            attributionLabel.bottomAnchor.constraint(equalTo: attributionPill.contentContainer.bottomAnchor, constant: -5),
            attributionLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 190),
        ])

        toastPill = GlassSurfaceView(cornerRadius: 16, style: .regular, interactive: false, fallbackMaterial: .hudWindow)
        toastPill.isHidden = true
        toastLabel = makeLabel("", size: 12, weight: .medium, color: .labelColor)
        toastPill.contentContainer.addSubview(toastLabel)
        NSLayoutConstraint.activate([
            toastLabel.leadingAnchor.constraint(equalTo: toastPill.contentContainer.leadingAnchor, constant: 15),
            toastLabel.trailingAnchor.constraint(equalTo: toastPill.contentContainer.trailingAnchor, constant: -15),
            toastLabel.topAnchor.constraint(equalTo: toastPill.contentContainer.topAnchor, constant: 8),
            toastLabel.bottomAnchor.constraint(equalTo: toastPill.contentContainer.bottomAnchor, constant: -8),
        ])
    }

    private func setupClickDismissMonitor() {
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, !self.resultsCard.isHidden, event.window === self.window, let root = self.window.contentView else {
                return event
            }
            let p = root.convert(event.locationInWindow, from: nil)
            if !self.searchWell.frameIn(root).contains(p) && !self.resultsCard.frame.contains(p) {
                self.hideResults()
            }
            return event
        }
    }

    // MARK: - Small UI Helpers

    private func makeLabel(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        return label
    }

    private func makeWrappingLabel(_ text: String, size: CGFloat, color: NSColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: size, weight: .regular)
        label.textColor = color
        label.lineBreakMode = .byWordWrapping
        return label
    }

    private func makeSymbolView(_ name: String, size: CGFloat, weight: NSFont.Weight, tint: NSColor) -> NSImageView {
        let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        img?.isTemplate = true
        let iv = NSImageView(image: img ?? NSImage())
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.contentTintColor = tint
        iv.setContentHuggingPriority(.required, for: .horizontal)
        return iv
    }

    private func makeCoordTextField(label: String) -> NSTextField {
        let tf = NSTextField()
        tf.translatesAutoresizingMaskIntoConstraints = false
        tf.isBordered = false
        tf.drawsBackground = false
        tf.focusRingType = .none
        tf.alignment = .right
        tf.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        tf.textColor = .labelColor
        tf.usesSingleLineMode = true
        tf.cell?.isScrollable = true
        tf.cell?.wraps = false
        tf.delegate = self
        tf.setAccessibilityLabel(label)
        return tf
    }

    private func makeCoordRow(title: String, field: NSTextField) -> NSView {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let label = makeLabel(title, size: 12.5, weight: .regular, color: .secondaryLabelColor)
        label.setContentHuggingPriority(.required, for: .horizontal)
        row.addSubview(label)
        row.addSubview(field)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 36),
            label.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            field.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 10),
            field.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            field.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    // MARK: - Map Camera, Providers & Annotations

    private func currentAppearanceIsDark() -> Bool {
        let appearance = window?.effectiveAppearance ?? NSApp.effectiveAppearance
        return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func handleAppearanceChange() {
        let dark = currentAppearanceIsDark()
        guard dark != isDarkMode else { return }
        isDarkMode = dark
        if currentMapProvider.supportsDarkTileVariant {
            applyMapProvider(currentMapProvider, preserveViewport: true, announce: false)
        }
    }

    private func toMapCoordinate(_ point: LocationPoint) -> CLLocationCoordinate2D {
        let c = currentMapProvider.toDisplayCoordinate(lat: point.lat, lon: point.lon)
        return CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon)
    }

    private func toWGS84Coordinate(_ coord: CLLocationCoordinate2D) -> (lat: Double, lon: Double) {
        currentMapProvider.toWGS84Coordinate(lat: coord.latitude, lon: coord.longitude)
    }

    private func applyMapProvider(_ newProvider: MapProvider, preserveViewport: Bool, announce: Bool) {
        let oldProvider = currentMapProvider
        let prevCamera = preserveViewport ? (mapView.camera.copy() as? MKMapCamera) : nil
        let prevWGSCenter: (lat: Double, lon: Double)? = prevCamera.map {
            oldProvider.toWGS84Coordinate(lat: $0.centerCoordinate.latitude, lon: $0.centerCoordinate.longitude)
        }

        if let oldOverlay = activeTileOverlay {
            mapView.removeOverlay(oldOverlay)
            activeTileOverlay = nil
        }

        currentMapProvider = newProvider
        offlineBanner.isHidden = true

        switch newProvider.kind {
        case .appleStandard:
            mapView.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
        case .appleHybrid:
            mapView.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .flat)
        case .tileOverlay(let spec):
            mapView.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
            let overlay = ProviderTileOverlay(
                spec: spec,
                isDark: isDarkMode,
                session: tileSession,
                userAgent: appAgent
            ) { [weak self] healthy in
                guard let self, self.activeTileOverlay != nil, self.currentMapProvider.id == newProvider.id else { return }
                if healthy {
                    self.offlineBanner.isHidden = true
                } else {
                    self.offlineLabel.stringValue = "无法加载「\(newProvider.shortName)」底图，请检查网络或切换其他地图提供商。"
                    self.offlineBanner.isHidden = false
                }
            }
            activeTileOverlay = overlay
            mapView.addOverlay(overlay, level: .aboveLabels)
        }

        activeAnnotation.coordinate = toMapCoordinate(selected)
        syncSavedAnnotationsOnMap()

        if preserveViewport,
           let cam = prevCamera,
           let wgs = prevWGSCenter,
           oldProvider.coordinateSystem != newProvider.coordinateSystem {
            let mapped = newProvider.toDisplayCoordinate(lat: wgs.lat, lon: wgs.lon)
            cam.centerCoordinate = CLLocationCoordinate2D(latitude: mapped.lat, longitude: mapped.lon)
            mapView.setCamera(cam, animated: false)
        }

        refreshProviderUI()
        if announce {
            showToast("已切换底图：\(newProvider.name)")
        }
    }

    private func refreshProviderUI() {
        providerButton?.update(title: currentMapProvider.shortName, symbol: currentMapProvider.symbolName)
        privacyLabel?.stringValue = LocationUILogic.disclosureText(
            mapProvider: currentMapProvider,
            searchEngine: currentSearchEngine
        )
        if currentMapProvider.attribution.isEmpty {
            attributionLabel?.stringValue = ""
            attributionPill?.isHidden = true
        } else {
            attributionLabel?.stringValue = currentMapProvider.attribution
            attributionPill?.isHidden = false
        }
        if let mapProviderMenu {
            populateProviderMenu(mapProviderMenu)
        }
    }

    private func addMenuSectionHeader(_ title: String, to menu: NSMenu) {
        if #available(macOS 14.0, *) {
            menu.addItem(.sectionHeader(title: title))
        } else {
            let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
        }
    }

    private func makeProviderMenuItem(provider: MapProvider, checked: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: provider.name, action: #selector(menuSelectMapProvider(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = provider.id.rawValue
        item.state = checked ? .on : .off
        if let img = NSImage(systemSymbolName: provider.symbolName, accessibilityDescription: nil) {
            img.isTemplate = true
            item.image = img
        }
        if #available(macOS 14.4, *) {
            item.subtitle = provider.subtitle
        } else {
            item.toolTip = provider.subtitle
        }
        return item
    }

    private func populateProviderMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        addMenuSectionHeader("系统地图", to: menu)
        for p in MapProviderCatalog.systemProviders {
            menu.addItem(makeProviderMenuItem(provider: p, checked: currentMapProvider.id == p.id))
        }

        menu.addItem(.separator())
        addMenuSectionHeader("第三方在线地图", to: menu)
        for p in MapProviderCatalog.thirdPartyProviders {
            menu.addItem(makeProviderMenuItem(provider: p, checked: currentMapProvider.id == p.id))
        }

        menu.addItem(.separator())
        addMenuSectionHeader("自定义", to: menu)
        if let cfg = customMapConfig {
            let customProvider = MapProviderCatalog.customProvider(from: cfg)
            menu.addItem(makeProviderMenuItem(provider: customProvider, checked: currentMapProvider.id == .custom))
            let editItem = NSMenuItem(title: "编辑自定义地图源…", action: #selector(menuConfigureCustomMapProvider), keyEquivalent: "")
            editItem.target = self
            if let img = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil) {
                img.isTemplate = true
                editItem.image = img
            }
            menu.addItem(editItem)
        } else {
            let addItem = NSMenuItem(title: "自定义瓦片地图源…", action: #selector(menuConfigureCustomMapProvider), keyEquivalent: "")
            addItem.target = self
            if let img = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil) {
                img.isTemplate = true
                addItem.image = img
            }
            if #available(macOS 14.4, *) {
                addItem.subtitle = "填写任意 XYZ / TMS 瓦片 URL 模板"
            }
            menu.addItem(addItem)
        }

        menu.addItem(.separator())
        addMenuSectionHeader("地点搜索服务", to: menu)
        for engine in MapSearchEngine.allCases {
            let item = NSMenuItem(title: engine.displayName, action: #selector(menuSelectSearchEngine(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = engine.rawValue
            item.state = (currentSearchEngine == engine) ? .on : .off
            if let img = NSImage(systemSymbolName: engine == .appleMaps ? "magnifyingglass" : "globe", accessibilityDescription: nil) {
                img.isTemplate = true
                item.image = img
            }
            if #available(macOS 14.4, *) {
                item.subtitle = engine.subtitle
            } else {
                item.toolTip = engine.subtitle
            }
            menu.addItem(item)
        }
    }

    private func showProviderPickerMenu() {
        guard !busy else { return }
        let menu = NSMenu(title: "地图提供商")
        populateProviderMenu(menu)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: providerGlass)
    }

    @objc private func menuSelectMapProvider(_ sender: NSMenuItem) {
        guard !busy, let raw = sender.representedObject as? String, let id = MapProviderID(rawValue: raw) else { return }
        if id == .custom && customMapConfig == nil {
            openCustomMapProviderSheet()
            return
        }
        let next = MapProviderCatalog.provider(for: id, customConfig: customMapConfig)
        guard next != currentMapProvider else { return }
        defaults.set(next.id.rawValue, forKey: "mapProviderID")
        applyMapProvider(next, preserveViewport: true, announce: true)
    }

    @objc private func menuSelectSearchEngine(_ sender: NSMenuItem) {
        guard !busy, let raw = sender.representedObject as? String, let engine = MapSearchEngine(rawValue: raw) else { return }
        guard engine != currentSearchEngine else { return }
        cancelSearch()
        hideResults()
        currentSearchEngine = engine
        defaults.set(engine.rawValue, forKey: "searchEngine")
        refreshProviderUI()
        showToast("已切换搜索源：\(engine.shortName)")
    }

    @objc private func menuConfigureCustomMapProvider() {
        guard !busy else { return }
        openCustomMapProviderSheet()
    }

    private func openCustomMapProviderSheet(
        draftName: String? = nil,
        draftURL: String? = nil,
        draftSubdomains: String? = nil,
        draftMaxZoom: Int? = nil,
        draftCoordSystem: MapCoordinateSystem? = nil,
        errorMessage: String? = nil
    ) {
        let existing = customMapConfig
        let alert = NSAlert()
        alert.messageText = "自定义瓦片地图源"
        alert.informativeText = errorMessage
            ?? "支持任意 XYZ 或 TMS 瓦片服务（例如天地图、腾讯地图、Mapbox 或自建瓦片）。URL 模板须包含 {z}、{x} 和 {y}（或 {-y}）。"

        let width: CGFloat = 380
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 196))

        func addFieldRow(title: String, y: CGFloat, value: String, placeholder: String) -> NSTextField {
            let lbl = NSTextField(labelWithString: title)
            lbl.font = .systemFont(ofSize: 11.5, weight: .medium)
            lbl.textColor = .secondaryLabelColor
            lbl.frame = NSRect(x: 0, y: y + 23, width: width, height: 16)
            container.addSubview(lbl)

            let tf = NSTextField(frame: NSRect(x: 0, y: y, width: width, height: 22))
            tf.stringValue = value
            tf.placeholderString = placeholder
            tf.font = .systemFont(ofSize: 12)
            tf.usesSingleLineMode = true
            tf.cell?.isScrollable = true
            container.addSubview(tf)
            return tf
        }

        let nameField = addFieldRow(
            title: "显示名称",
            y: 154,
            value: draftName ?? existing?.name ?? "",
            placeholder: "例如：自建地图 / 天地图 / Mapbox"
        )
        let urlField = addFieldRow(
            title: "瓦片 URL 模板（必填）",
            y: 104,
            value: draftURL ?? existing?.urlTemplate ?? "",
            placeholder: "https://{s}.tile.example.com/{z}/{x}/{y}.png"
        )

        let subLabel = NSTextField(labelWithString: "子域 {s}（可选，逗号分隔）")
        subLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        subLabel.textColor = .secondaryLabelColor
        subLabel.frame = NSRect(x: 0, y: 77, width: 250, height: 16)
        container.addSubview(subLabel)

        let subField = NSTextField(frame: NSRect(x: 0, y: 54, width: 250, height: 22))
        subField.stringValue = draftSubdomains ?? existing?.subdomains.joined(separator: ",") ?? ""
        subField.placeholderString = "例如：a,b,c 或 1,2,3,4"
        subField.font = .systemFont(ofSize: 12)
        container.addSubview(subField)

        let zoomLabel = NSTextField(labelWithString: "最大缩放级别")
        zoomLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        zoomLabel.textColor = .secondaryLabelColor
        zoomLabel.frame = NSRect(x: 266, y: 77, width: width - 266, height: 16)
        container.addSubview(zoomLabel)

        let zoomField = NSTextField(frame: NSRect(x: 266, y: 54, width: width - 266, height: 22))
        zoomField.stringValue = String(draftMaxZoom ?? existing?.maxZoom ?? 18)
        zoomField.placeholderString = "18"
        zoomField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        container.addSubview(zoomField)

        let coordLabel = NSTextField(labelWithString: "坐标系")
        coordLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        coordLabel.textColor = .secondaryLabelColor
        coordLabel.frame = NSRect(x: 0, y: 26, width: width, height: 16)
        container.addSubview(coordLabel)

        let coordPopup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: width, height: 24), pullsDown: false)
        coordPopup.addItems(withTitles: [
            MapCoordinateSystem.wgs84.displayName,
            MapCoordinateSystem.gcj02.displayName,
        ])
        let selectedCoord = draftCoordSystem ?? existing?.coordinateSystem ?? .wgs84
        coordPopup.selectItem(at: selectedCoord == .gcj02 ? 1 : 0)
        container.addSubview(coordPopup)

        alert.accessoryView = container
        alert.addButton(withTitle: "保存并切换")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = urlField.stringValue.isEmpty ? urlField : nameField

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let enteredName = nameField.stringValue
            let enteredURL = urlField.stringValue
            let enteredSubs = subField.stringValue
            let enteredZoom = Int(zoomField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 18
            let enteredCoord: MapCoordinateSystem = (coordPopup.indexOfSelectedItem == 1) ? .gcj02 : .wgs84

            switch CustomMapProviderConfig.validated(
                name: enteredName,
                urlTemplate: enteredURL,
                subdomainsText: enteredSubs,
                maxZoom: enteredZoom,
                coordinateSystem: enteredCoord
            ) {
            case .success(let config):
                self.customMapConfig = config
                self.defaults.set(config.toDictionary(), forKey: "customMapProvider")
                self.defaults.set(MapProviderID.custom.rawValue, forKey: "mapProviderID")
                let provider = MapProviderCatalog.customProvider(from: config)
                self.applyMapProvider(provider, preserveViewport: true, announce: true)
            case .failure(let err):
                self.openCustomMapProviderSheet(
                    draftName: enteredName,
                    draftURL: enteredURL,
                    draftSubdomains: enteredSubs,
                    draftMaxZoom: enteredZoom,
                    draftCoordSystem: enteredCoord,
                    errorMessage: "配置有误：\(err.message)"
                )
            }
        }
    }

    private func mapPadding() -> NSEdgeInsets {
        let wide = (window?.contentView?.bounds.width ?? 1120) > 560
        return NSEdgeInsets(top: 44, left: wide ? 324 : 24, bottom: 44, right: 56)
    }

    private func centerMap(on point: LocationPoint, spanMeters: CLLocationDistance? = nil, animated: Bool) {
        let coord = toMapCoordinate(point)
        let meters: CLLocationDistance
        if let spanMeters {
            meters = spanMeters
        } else {
            let currentLatMeters = mapView.region.span.latitudeDelta * 111_000
            meters = (currentLatMeters > 500 && currentLatMeters < defaultSpanMeters) ? currentLatMeters : defaultSpanMeters
        }
        let region = MKCoordinateRegion(center: coord, latitudinalMeters: meters, longitudinalMeters: meters)
        let topLeft = MKMapPoint(CLLocationCoordinate2D(
            latitude: min(85, region.center.latitude + region.span.latitudeDelta / 2),
            longitude: region.center.longitude - region.span.longitudeDelta / 2
        ))
        let bottomRight = MKMapPoint(CLLocationCoordinate2D(
            latitude: max(-85, region.center.latitude - region.span.latitudeDelta / 2),
            longitude: region.center.longitude + region.span.longitudeDelta / 2
        ))
        let rect = MKMapRect(
            x: min(topLeft.x, bottomRight.x),
            y: min(topLeft.y, bottomRight.y),
            width: abs(bottomRight.x - topLeft.x),
            height: abs(bottomRight.y - topLeft.y)
        )
        mapView.setVisibleMapRect(rect, edgePadding: mapPadding(), animated: animated)
    }

    private func syncSavedAnnotationsOnMap() {
        if !savedAnnotations.isEmpty {
            mapView.removeAnnotations(savedAnnotations)
        }
        let pinned = savedPlaces.filter { $0.showPin }
        savedAnnotations = pinned.map { place in
            SavedPlaceAnnotation(
                place: place,
                displayCoordinate: toMapCoordinate(place.point),
                overlapsActivePin: place.matchesCoordinate(selected)
            )
        }
        if !savedAnnotations.isEmpty {
            mapView.addAnnotations(savedAnnotations)
        }
    }

    // MARK: - MKMapViewDelegate & Map Gestures

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        if let tileOverlay = overlay as? MKTileOverlay {
            return MKTileOverlayRenderer(tileOverlay: tileOverlay)
        }
        return MKOverlayRenderer(overlay: overlay)
    }

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        guard !busy else { return false }
        let pt = mapView.convert(event.locationInWindow, from: nil)
        if let hit = mapView.hitTest(pt) {
            var cursor: NSView? = hit
            while let v = cursor {
                if v is MKAnnotationView { return false }
                cursor = v.superview
            }
        }
        return true
    }

    @objc private func handleMapClick(_ recognizer: NSClickGestureRecognizer) {
        guard !busy, recognizer.state == .ended else { return }
        let pt = recognizer.location(in: mapView)
        let displayCoord = mapView.convert(pt, toCoordinateFrom: mapView)
        let wgs = toWGS84Coordinate(displayCoord)
        guard LocationUILogic.isValidCoordinate(lat: wgs.lat, lon: wgs.lon) else { return }
        cancelSearch()
        hideResults()
        window.makeFirstResponder(nil)
        resetWindowCursor()
        applySelectionToUI(
            LocationPoint(lat: wgs.lat, lon: wgs.lon, name: "地图选点"),
            moveMap: false,
            fly: false,
            persist: true
        )
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        if annotation is ActiveLocationAnnotation {
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: ActivePinAnnotationView.reuseID, for: annotation) as! ActivePinAnnotationView
            view.annotation = annotation
            view.isDraggable = !busy
            return view
        }
        if let saved = annotation as? SavedPlaceAnnotation {
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: SavedPinAnnotationView.reuseID, for: annotation) as! SavedPinAnnotationView
            view.annotation = saved
            view.configure(with: saved)
            return view
        }
        return nil
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard !busy, let saved = view.annotation as? SavedPlaceAnnotation,
              let place = savedPlaces.first(where: { $0.id == saved.placeID }) else { return }
        mapView.deselectAnnotation(saved, animated: false)
        cancelSearch()
        hideResults()
        window.makeFirstResponder(nil)
        resetWindowCursor()
        applySelectionToUI(place.point, moveMap: true, fly: true, persist: true)
    }

    func mapView(_ mapView: MKMapView, annotationView view: MKAnnotationView, didChange newState: MKAnnotationView.DragState, fromOldState oldState: MKAnnotationView.DragState) {
        guard !busy, let ann = view.annotation as? ActiveLocationAnnotation else { return }
        switch newState {
        case .ending, .canceling:
            let wgs = toWGS84Coordinate(ann.coordinate)
            view.setDragState(.none, animated: false)
            if LocationUILogic.isValidCoordinate(lat: wgs.lat, lon: wgs.lon) {
                applySelectionToUI(
                    LocationPoint(lat: wgs.lat, lon: wgs.lon, name: "地图选点"),
                    moveMap: false,
                    fly: false,
                    persist: true
                )
            }
        default:
            break
        }
    }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
        compassButton?.headingDegrees = mapView.camera.heading
    }

    func mapViewDidFailLoadingMap(_ mapView: MKMapView, withError error: Error) {
        guard !currentMapProvider.usesTileOverlay else { return }
        offlineLabel.stringValue = "地图暂时无法加载。你仍可以输入坐标、粘贴分享链接或切换地图提供商。"
        offlineBanner.isHidden = false
    }

    func mapViewDidFinishLoadingMap(_ mapView: MKMapView) {
        guard !currentMapProvider.usesTileOverlay else { return }
        offlineBanner.isHidden = true
    }

    // MARK: - Selection, Status, Favorites Bar, Records & Toast

    private func applySelectionToUI(_ point: LocationPoint, moveMap: Bool, fly: Bool, persist: Bool, resetStatus: Bool = true) {
        guard point.isValid else { return }
        let changed = abs(selected.lat - point.lat) > 1e-9 || abs(selected.lon - point.lon) > 1e-9
        selected = point

        activeAnnotation.coordinate = toMapCoordinate(point)
        activeAnnotation.title = point.name
        locationTitleLabel.stringValue = point.name
        locationTitleLabel.toolTip = point.name
        latField.stringValue = point.formattedLat
        lonField.stringValue = point.formattedLon
        inputErrorLabel.isHidden = true
        applyButton.isEnabled = !busy
        updateHeaderFavoriteAppearance()
        refreshFavoriteChipSelection()
        syncSavedAnnotationsOnMap()

        if changed {
            resolvedGeocodedISO = nil
            refreshCountrySyncUI()
            scheduleCountryGeocode(for: point)
        }
        if changed && resetStatus {
            setRestartRecommended(false)
            setStatus(StatusMessage(title: "尚未应用", detail: "点击应用位置以更改系统定位。", tone: .neutral))
        }
        if persist {
            defaults.set(point.toDictionary(), forKey: "selection")
        }
        if moveMap {
            centerMap(on: point, spanMeters: fly ? nil : defaultSpanMeters, animated: fly)
        }
    }

    private func validateCoordinateInputs() -> LocationPoint? {
        let parsed = LocationUILogic.validateFields(
            latText: latField.stringValue,
            lonText: lonField.stringValue,
            currentSelection: selected
        )
        let valid = parsed != nil
        inputErrorLabel.isHidden = valid
        applyButton.isEnabled = !busy && valid
        return parsed
    }

    private func setStatus(_ status: StatusMessage) {
        statusTitleLabel.stringValue = status.title
        statusDetailLabel.stringValue = status.detail

        statusDot.layer?.removeAllAnimations()
        let showDetail: Bool
        switch status.tone {
        case .neutral:
            statusDot.layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor
            statusTitleLabel.textColor = .secondaryLabelColor
            statusDetailLabel.textColor = .secondaryLabelColor
            showDetail = false
        case .busy:
            statusDot.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            statusTitleLabel.textColor = .labelColor
            statusDetailLabel.textColor = .secondaryLabelColor
            showDetail = true
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1.0
            pulse.toValue = 0.25
            pulse.duration = 0.75
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            statusDot.layer?.add(pulse, forKey: "pulse")
        case .success:
            statusDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            statusTitleLabel.textColor = .systemGreen
            statusDetailLabel.textColor = .secondaryLabelColor
            lastErrorStatus = nil
            showDetail = true
        case .error:
            statusDot.layer?.backgroundColor = NSColor.systemRed.cgColor
            statusTitleLabel.textColor = .systemRed
            statusDetailLabel.textColor = .systemRed
            lastErrorStatus = status
            showDetail = true
        }

        if showDetail && !status.detail.isEmpty {
            statusDetailScroll.isHidden = false
            let availableWidth = max(statusDetailScroll.contentSize.width, 244)
            let attr = NSAttributedString(string: status.detail, attributes: [.font: NSFont.systemFont(ofSize: 11)])
            let measured = attr.boundingRect(with: NSSize(width: availableWidth, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading])
            statusDetailHeightConstraint.constant = min(max(ceil(measured.height) + 4, 18), 96)
        } else {
            statusDetailScroll.isHidden = true
            statusDetailHeightConstraint.constant = 0
        }

        let showAIErrorButton = (status.tone == .error)
        statusAIPromptButton.isHidden = !showAIErrorButton
    }

    private func setBusy(_ value: Bool) {
        busy = value
        let coordsValid = inputErrorLabel.isHidden
        applyButton.isEnabled = !value && coordsValid
        applyButton.title = value ? "正在处理…" : "应用位置"
        restoreButton.isEnabled = !value
        restartButton.isEnabled = !value
        latField.isEnabled = !value
        lonField.isEnabled = !value
        searchField.isEnabled = !value
        clearSearchButton.isEnabled = !value
        providerButton.isEnabled = !value
        centerButton.isEnabled = !value
        zoomInButton.isEnabled = !value
        zoomOutButton.isEnabled = !value
        compassButton.isEnabled = !value
        favoriteHeaderButton.isEnabled = !value
        clearHistoryButton.isEnabled = !value
        syncCountrySwitch.isEnabled = !value
        countryPopup.isEnabled = !value && syncCountryCodeBeta
        diagnosticsButton.isEnabled = !value
        mapView.isScrollEnabled = !value
        mapView.isZoomEnabled = !value
        mapView.isRotateEnabled = !value
        if let activeView = mapView.view(for: activeAnnotation) {
            activeView.isDraggable = !value
        }
        for case let chip as FavoriteChipButton in favoritesChipStack.arrangedSubviews {
            chip.isEnabled = !value
        }
        for case let row as InteractiveRowButton in recentListStack.arrangedSubviews {
            row.isEnabled = !value
            for sub in row.subviews {
                if let btn = sub as? NSButton { btn.isEnabled = !value }
            }
        }
    }

    private func persistSavedPlaces() {
        let serialized = savedPlaces.map { $0.toDictionary() }
        defaults.set(serialized, forKey: "savedPlaces")
        defaults.set(serialized, forKey: "recents")
    }

    private func updateHeaderFavoriteAppearance() {
        let isFav = savedPlaces.first(where: { $0.matchesCoordinate(selected) })?.isFavorite ?? false
        let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        let img = NSImage(systemSymbolName: isFav ? "star.fill" : "star", accessibilityDescription: isFav ? "取消收藏" : "收藏当前位置")?
            .withSymbolConfiguration(cfg)
        img?.isTemplate = true
        favoriteHeaderButton.image = img
        favoriteHeaderButton.contentTintColor = isFav ? .systemOrange : .secondaryLabelColor
        favoriteHeaderButton.toolTip = isFav ? "取消收藏" : "收藏并在地图上标记"
    }

    private func makePlaceContextMenu(for place: SavedPlace) -> NSMenu {
        let menu = NSMenu()
        let items: [(String, Selector)] = [
            ("定位到此位置", #selector(menuSelectPlace(_:))),
            (place.showPin ? "隐藏地图图钉" : "在地图上打图钉", #selector(menuTogglePin(_:))),
            (place.isFavorite ? "取消收藏" : "收藏此位置", #selector(menuToggleFavorite(_:))),
            ("重命名…", #selector(menuRenamePlace(_:))),
        ]
        for (title, sel) in items {
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            item.representedObject = place.id
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let del = NSMenuItem(title: "删除此记录", action: #selector(menuDeletePlace(_:)), keyEquivalent: "")
        del.representedObject = place.id
        del.target = self
        menu.addItem(del)
        return menu
    }

    private func renderFavoritesBar() {
        let favorites = savedPlaces.filter { $0.isFavorite }
        favoritesChipStack.arrangedSubviews.forEach {
            favoritesChipStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        let hasFavs = !favorites.isEmpty
        favoritesSection.isHidden = !hasFavs
        favoritesDivider.isHidden = !hasFavs

        for place in favorites {
            let chip = FavoriteChipButton(title: place.name, active: place.matchesCoordinate(selected))
            chip.identifier = NSUserInterfaceItemIdentifier(place.id)
            chip.isEnabled = !busy
            chip.menu = makePlaceContextMenu(for: place)
            chip.onClick = { [weak self] in
                guard let self, !self.busy else { return }
                self.applySelectionToUI(place.point, moveMap: true, fly: true, persist: true)
            }
            favoritesChipStack.addArrangedSubview(chip)
        }
    }

    private func refreshFavoriteChipSelection() {
        for case let chip as FavoriteChipButton in favoritesChipStack.arrangedSubviews {
            if let id = chip.identifier?.rawValue,
               let place = savedPlaces.first(where: { $0.id == id }) {
                chip.isActive = place.matchesCoordinate(selected)
            }
        }
    }

    private func renderSavedPlacesUI() {
        renderFavoritesBar()
        recentCountLabel.stringValue = "\(savedPlaces.count)"
        recentListStack.arrangedSubviews.forEach {
            recentListStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        recentListScroll.isHidden = savedPlaces.isEmpty
        recentListHeightConstraint.constant = savedPlaces.isEmpty ? 0 : min(CGFloat(savedPlaces.count) * 44, 154)
        updateHeaderFavoriteAppearance()

        for place in savedPlaces {
            let row = InteractiveRowButton(cornerRadius: 9)
            row.isEnabled = !busy
            row.menu = makePlaceContextMenu(for: place)
            row.onClick = { [weak self] in
                guard let self, !self.busy else { return }
                self.applySelectionToUI(place.point, moveMap: true, fly: true, persist: true)
            }

            let leadingIcon = makeSymbolView(
                place.isFavorite ? "star.fill" : "mappin",
                size: 12,
                weight: .semibold,
                tint: place.isFavorite ? .systemOrange : .secondaryLabelColor
            )
            let nameLabel = makeLabel(place.name, size: 11.5, weight: .medium, color: .labelColor)
            nameLabel.lineBreakMode = .byTruncatingTail
            nameLabel.toolTip = place.name
            let coordsLabel = makeLabel(place.shortPair, size: 10, weight: .regular, color: .tertiaryLabelColor)
            coordsLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)

            let pinBtn = GlassIconButton(
                symbol: place.showPin ? "mappin.circle.fill" : "mappin.circle",
                pointSize: 13,
                weight: .medium,
                tint: place.showPin ? .controlAccentColor : .tertiaryLabelColor,
                tooltip: place.showPin ? "隐藏地图图钉" : "在地图上打图钉",
                accessibilityLabel: place.showPin ? "隐藏地图图钉" : "在地图上打图钉",
                hoverRadius: 6,
                target: self,
                action: #selector(rowTogglePin(_:))
            )
            pinBtn.identifier = NSUserInterfaceItemIdentifier(place.id)
            pinBtn.isEnabled = !busy

            let favBtn = GlassIconButton(
                symbol: place.isFavorite ? "star.fill" : "star",
                pointSize: 12.5,
                weight: .medium,
                tint: place.isFavorite ? .systemOrange : .tertiaryLabelColor,
                tooltip: place.isFavorite ? "取消收藏" : "收藏",
                accessibilityLabel: place.isFavorite ? "取消收藏" : "收藏",
                hoverRadius: 6,
                target: self,
                action: #selector(rowToggleFavorite(_:))
            )
            favBtn.identifier = NSUserInterfaceItemIdentifier(place.id)
            favBtn.isEnabled = !busy

            let renameBtn = GlassIconButton(
                symbol: "pencil",
                pointSize: 12,
                weight: .medium,
                tint: .tertiaryLabelColor,
                tooltip: "重命名",
                accessibilityLabel: "重命名",
                hoverRadius: 6,
                target: self,
                action: #selector(rowRename(_:))
            )
            renameBtn.identifier = NSUserInterfaceItemIdentifier(place.id)
            renameBtn.isEnabled = !busy

            row.addSubview(leadingIcon)
            row.addSubview(nameLabel)
            row.addSubview(coordsLabel)
            row.addSubview(pinBtn)
            row.addSubview(favBtn)
            row.addSubview(renameBtn)
            NSLayoutConstraint.activate([
                row.heightAnchor.constraint(equalToConstant: 42),
                leadingIcon.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 6),
                leadingIcon.centerYAnchor.constraint(equalTo: row.centerYAnchor),

                renameBtn.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -4),
                renameBtn.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                renameBtn.widthAnchor.constraint(equalToConstant: 22),
                renameBtn.heightAnchor.constraint(equalToConstant: 22),

                favBtn.trailingAnchor.constraint(equalTo: renameBtn.leadingAnchor, constant: -2),
                favBtn.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                favBtn.widthAnchor.constraint(equalToConstant: 22),
                favBtn.heightAnchor.constraint(equalToConstant: 22),

                pinBtn.trailingAnchor.constraint(equalTo: favBtn.leadingAnchor, constant: -2),
                pinBtn.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                pinBtn.widthAnchor.constraint(equalToConstant: 22),
                pinBtn.heightAnchor.constraint(equalToConstant: 22),

                nameLabel.leadingAnchor.constraint(equalTo: leadingIcon.trailingAnchor, constant: 7),
                nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: pinBtn.leadingAnchor, constant: -4),
                nameLabel.topAnchor.constraint(equalTo: row.topAnchor, constant: 5),
                coordsLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
                coordsLabel.trailingAnchor.constraint(lessThanOrEqualTo: pinBtn.leadingAnchor, constant: -4),
                coordsLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            ])
            recentListStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: recentListStack.widthAnchor).isActive = true
        }
        syncSavedAnnotationsOnMap()
    }

    private func toggleRecents() {
        recentsExpanded.toggle()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.allowsImplicitAnimation = true
            recentDisclosureBody.isHidden = !recentsExpanded
            let sym = recentsExpanded ? "chevron.down" : "chevron.right"
            let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            let img = NSImage(systemSymbolName: sym, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
            img?.isTemplate = true
            recentChevron.image = img
            inspectorCard.layoutSubtreeIfNeeded()
        }
    }

    private func showToast(_ text: String) {
        toastTimer?.cancel()
        toastLabel.stringValue = text
        toastPill.alphaValue = 0
        toastPill.isHidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            toastPill.animator().alphaValue = 1
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                self.toastPill.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                self?.toastPill.isHidden = true
            })
        }
        toastTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    // MARK: - Search Results Popover

    private func showResultsMessage(_ text: String) {
        resultsStack.arrangedSubviews.forEach {
            resultsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        let label = makeWrappingLabel(text, size: 11.5, color: .secondaryLabelColor)
        let wrap = NSView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -10),
        ])
        resultsStack.addArrangedSubview(wrap)
        wrap.widthAnchor.constraint(equalTo: resultsStack.widthAnchor, constant: -12).isActive = true

        let attr = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 11.5)])
        let h = ceil(attr.boundingRect(with: NSSize(width: 274, height: 200), options: [.usesLineFragmentOrigin]).height)
        resultsHeightConstraint.constant = max(44, h + 32)
        resultsCard.isHidden = false
    }

    private func showSearchResults(_ items: [SearchResultItem], error: String? = nil) {
        if let error {
            showResultsMessage(error)
            return
        }
        guard !items.isEmpty else {
            showResultsMessage("没有找到地点。试试更完整的城市、地址，或直接粘贴高德分享链接。")
            return
        }
        resultsStack.arrangedSubviews.forEach {
            resultsStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        var totalHeight: CGFloat = 12
        for item in items {
            let row = InteractiveRowButton(cornerRadius: 10, highlightAccent: true)
            row.onClick = { [weak self] in
                guard let self, !self.busy else { return }
                let point = LocationPoint(lat: item.lat, lon: item.lon, name: item.name)
                self.applySelectionToUI(point, moveMap: true, fly: true, persist: true)
                self.hideResults()
                self.searchField.stringValue = item.name
                self.updateSearchAccessoryVisibility()
            }
            let nameLabel = makeLabel(item.name, size: 12.5, weight: .medium, color: .labelColor)
            nameLabel.lineBreakMode = .byTruncatingTail
            row.addSubview(nameLabel)

            if item.detail.isEmpty {
                NSLayoutConstraint.activate([
                    row.heightAnchor.constraint(equalToConstant: 36),
                    nameLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 10),
                    nameLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -10),
                    nameLabel.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                ])
                totalHeight += 38
            } else {
                let detailLabel = makeLabel(item.detail, size: 10.5, weight: .regular, color: .secondaryLabelColor)
                detailLabel.lineBreakMode = .byTruncatingTail
                row.addSubview(detailLabel)
                NSLayoutConstraint.activate([
                    row.heightAnchor.constraint(equalToConstant: 48),
                    nameLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 10),
                    nameLabel.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -10),
                    nameLabel.topAnchor.constraint(equalTo: row.topAnchor, constant: 7),
                    detailLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
                    detailLabel.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
                    detailLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
                ])
                totalHeight += 50
            }
            resultsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: resultsStack.widthAnchor, constant: -12).isActive = true
        }

        let credit = makeLabel("地点搜索由 \(currentSearchEngine.displayName) 提供", size: 9.5, weight: .regular, color: .tertiaryLabelColor)
        let creditWrap = NSView()
        creditWrap.translatesAutoresizingMaskIntoConstraints = false
        creditWrap.addSubview(credit)
        NSLayoutConstraint.activate([
            credit.leadingAnchor.constraint(equalTo: creditWrap.leadingAnchor, constant: 10),
            credit.trailingAnchor.constraint(equalTo: creditWrap.trailingAnchor, constant: -10),
            credit.topAnchor.constraint(equalTo: creditWrap.topAnchor, constant: 6),
            credit.bottomAnchor.constraint(equalTo: creditWrap.bottomAnchor, constant: -4),
        ])
        resultsStack.addArrangedSubview(creditWrap)
        creditWrap.widthAnchor.constraint(equalTo: resultsStack.widthAnchor, constant: -12).isActive = true
        totalHeight += 24

        resultsHeightConstraint.constant = min(totalHeight, 360)
        resultsCard.isHidden = false
    }

    private func hideResults() { resultsCard.isHidden = true }

    private func cancelSearch() {
        activeLocalSearch?.cancel()
        activeLocalSearch = nil
        activeSearchTask?.cancel()
        activeSearchTask = nil
        activeLinkTask?.cancel()
        activeLinkTask = nil
        searchID += 1
    }

    private func updateSearchAccessoryVisibility() {
        let hasText = !searchField.stringValue.isEmpty
        clearSearchButton.isHidden = !hasText
        searchKeyBadge.isHidden = hasText
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidBeginEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === searchField { searchWell.isFocused = true }
        if field === latField || field === lonField { coordWell.isFocused = true }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === searchField { searchWell.isFocused = false }
        if field === latField || field === lonField {
            coordWell.isFocused = false
            if !revertingCoordinates, let p = validateCoordinateInputs() {
                let coordsChanged = p.formattedLat != selected.formattedLat || p.formattedLon != selected.formattedLon
                if coordsChanged {
                    applySelectionToUI(p, moveMap: true, fly: true, persist: true)
                }
            }
        }
        resetWindowCursor()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === searchField {
            updateSearchAccessoryVisibility()
            cancelSearch()
            hideResults()
        } else if field === latField || field === lonField {
            _ = validateCoordinateInputs()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if control === searchField {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                submitSearch()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                cancelSearch()
                hideResults()
                window.makeFirstResponder(nil)
                return true
            }
        } else if control === latField || control === lonField {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if let p = validateCoordinateInputs() {
                    let coordsChanged = p.formattedLat != selected.formattedLat || p.formattedLon != selected.formattedLon
                    if coordsChanged {
                        applySelectionToUI(p, moveMap: true, fly: true, persist: true)
                    }
                    window.makeFirstResponder(nil)
                }
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                revertingCoordinates = true
                latField.stringValue = selected.formattedLat
                lonField.stringValue = selected.formattedLon
                _ = validateCoordinateInputs()
                window.makeFirstResponder(nil)
                revertingCoordinates = false
                return true
            }
        }
        return false
    }

    // MARK: - User Actions

    @objc func focusSearch() {
        guard !busy else { return }
        window.makeFirstResponder(searchField)
    }

    @objc func clearSearchClicked() {
        guard !busy else { return }
        searchField.stringValue = ""
        updateSearchAccessoryVisibility()
        cancelSearch()
        hideResults()
        window.makeFirstResponder(searchField)
    }

    @objc func centerPin() {
        guard !busy else { return }
        centerMap(on: selected, spanMeters: nil, animated: true)
    }

    @objc func zoomIn() {
        guard !busy else { return }
        let cam = mapView.camera.copy() as! MKMapCamera
        cam.centerCoordinateDistance = max(250, cam.centerCoordinateDistance * 0.5)
        mapView.setCamera(cam, animated: true)
    }

    @objc func zoomOut() {
        guard !busy else { return }
        let cam = mapView.camera.copy() as! MKMapCamera
        cam.centerCoordinateDistance = min(30_000_000, cam.centerCoordinateDistance * 2.0)
        mapView.setCamera(cam, animated: true)
    }

    @objc func compassClicked() {
        guard !busy else { return }
        if abs(mapView.camera.heading) > 0.5 {
            let cam = mapView.camera.copy() as! MKMapCamera
            cam.heading = 0
            mapView.setCamera(cam, animated: true)
            showToast("已恢复正北方向")
        } else {
            centerMap(on: selected, spanMeters: defaultSpanMeters, animated: true)
            showToast("已恢复区级默认视野")
        }
    }

    @objc func toggleHeaderFavorite() {
        guard !busy else { return }
        let existing = savedPlaces.first(where: { $0.matchesCoordinate(selected) })
        let willFavorite = !(existing?.isFavorite ?? false)
        let isGenericName = (selected.name == "地图选点" || selected.name == "坐标选点")

        if willFavorite && isGenericName && existing == nil {
            let alert = NSAlert()
            alert.messageText = "收藏这个位置"
            alert.informativeText = "给 \(selected.shortPair) 起个名字，方便在常用收藏与地图图钉上识别："
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            field.stringValue = selected.name
            field.placeholderString = "例如：公司、家、外滩"
            alert.accessoryView = field
            alert.addButton(withTitle: "收藏并打图钉")
            alert.addButton(withTitle: "取消")
            alert.window.initialFirstResponder = field
            alert.beginSheetModal(for: window) { [weak self] response in
                guard let self, response == .alertFirstButtonReturn else { return }
                let (next, item) = LocationUILogic.toggleFavorite(
                    in: self.savedPlaces,
                    for: self.selected,
                    customName: field.stringValue
                )
                self.savedPlaces = next
                self.persistSavedPlaces()
                self.applySelectionToUI(item.point, moveMap: false, fly: false, persist: true, resetStatus: false)
                self.renderSavedPlacesUI()
                self.showToast("已收藏「\(item.name)」并在地图标记")
            }
            return
        }

        let (next, item) = LocationUILogic.toggleFavorite(in: savedPlaces, for: selected)
        savedPlaces = next
        persistSavedPlaces()
        renderSavedPlacesUI()
        showToast(item.isFavorite ? "已收藏「\(item.name)」并在地图标记" : "已取消收藏")
    }

    @objc func rowTogglePin(_ sender: NSButton) {
        guard !busy, let id = sender.identifier?.rawValue else { return }
        togglePinForPlace(id: id)
    }

    @objc func rowToggleFavorite(_ sender: NSButton) {
        guard !busy, let id = sender.identifier?.rawValue else { return }
        toggleFavoriteForPlace(id: id)
    }

    @objc func rowRename(_ sender: NSButton) {
        guard !busy, let id = sender.identifier?.rawValue else { return }
        promptRenamePlace(id: id)
    }

    @objc func menuSelectPlace(_ sender: NSMenuItem) {
        guard !busy, let id = sender.representedObject as? String,
              let place = savedPlaces.first(where: { $0.id == id }) else { return }
        applySelectionToUI(place.point, moveMap: true, fly: true, persist: true)
    }

    @objc func menuTogglePin(_ sender: NSMenuItem) {
        guard !busy, let id = sender.representedObject as? String else { return }
        togglePinForPlace(id: id)
    }

    @objc func menuToggleFavorite(_ sender: NSMenuItem) {
        guard !busy, let id = sender.representedObject as? String else { return }
        toggleFavoriteForPlace(id: id)
    }

    @objc func menuRenamePlace(_ sender: NSMenuItem) {
        guard !busy, let id = sender.representedObject as? String else { return }
        promptRenamePlace(id: id)
    }

    @objc func menuDeletePlace(_ sender: NSMenuItem) {
        guard !busy, let id = sender.representedObject as? String else { return }
        savedPlaces = LocationUILogic.removePlace(in: savedPlaces, id: id)
        persistSavedPlaces()
        renderSavedPlacesUI()
        showToast("已删除该记录")
    }

    private func togglePinForPlace(id: String) {
        savedPlaces = LocationUILogic.togglePin(in: savedPlaces, id: id)
        persistSavedPlaces()
        renderSavedPlacesUI()
        if let place = savedPlaces.first(where: { $0.id == id }) {
            showToast(place.showPin ? "已在地图上打上图钉" : "已隐藏地图图钉")
        }
    }

    private func toggleFavoriteForPlace(id: String) {
        savedPlaces = LocationUILogic.toggleFavorite(in: savedPlaces, id: id)
        persistSavedPlaces()
        renderSavedPlacesUI()
        if let place = savedPlaces.first(where: { $0.id == id }) {
            showToast(place.isFavorite ? "已收藏" : "已取消收藏")
        }
    }

    private func promptRenamePlace(id: String) {
        guard let place = savedPlaces.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = "重命名位置"
        alert.informativeText = "为 \(place.shortPair) 设置便于识别的名称："
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = place.name
        field.placeholderString = "例如：公司、外滩、东京测试点"
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let (updatedList, updatedItem) = LocationUILogic.renamePlace(in: self.savedPlaces, id: id, newName: field.stringValue)
            guard let updatedItem else {
                self.showToast("名称不能为空")
                return
            }
            self.savedPlaces = updatedList
            self.persistSavedPlaces()
            if updatedItem.matchesCoordinate(self.selected) {
                self.applySelectionToUI(updatedItem.point, moveMap: false, fly: false, persist: true, resetStatus: false)
            }
            self.renderSavedPlacesUI()
            self.showToast("已重命名为「\(updatedItem.name)」")
        }
    }

    @objc func copyCoordinates() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selected.formattedPair, forType: .string)
        showToast("坐标已复制")
    }

    @objc func applyClicked() {
        guard !busy else { return }
        window.makeFirstResponder(nil)
        guard let point = validateCoordinateInputs() else { return }
        let coordsChanged = point.formattedLat != selected.formattedLat || point.formattedLon != selected.formattedLon
        applySelectionToUI(point, moveMap: coordsChanged, fly: true, persist: true, resetStatus: false)
        authorize("apply", point: point)
    }

    @objc func restoreClicked() {
        guard !busy else { return }
        authorize("restore", point: selected)
    }

    @objc func restartClicked() {
        guard !busy else { return }
        let alert = NSAlert()
        alert.messageText = "立即重启这台 Mac？"
        alert.informativeText = "新的定位设置或恢复操作需重启后才会生效。系统将以常规方式关闭各应用并重启，请先保存未保存的工作。\n\n首次使用「一键重启」时，macOS 可能会请求允许本应用控制登录窗口以发起重启。"
        alert.addButton(withTitle: "立即重启")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.setBusy(true)
            self.setStatus(StatusMessage(title: "正在请求系统重启…", detail: "如弹出系统授权提示，请点击允许。", tone: .busy))
            DispatchQueue.global(qos: .userInitiated).async {
                let status = SystemRestart.requestGracefulRestart()
                DispatchQueue.main.async {
                    self.setBusy(false)
                    switch LocationUILogic.restartOutcome(for: status) {
                    case .initiated:
                        self.setStatus(StatusMessage(title: "已发起系统重启", detail: "请在其他应用中保存未保存的工作以完成重启。", tone: .success))
                    case .cancelled:
                        self.setStatus(StatusMessage(title: "已取消重启", detail: "可稍后点击「重启 Mac」或通过左上角  →「重新启动…」重启。", tone: .neutral))
                    case .failure(let message):
                        self.setStatus(StatusMessage(title: "无法自动重启", detail: message, tone: .error))
                    }
                }
            }
        }
    }

    private func setRestartRecommended(_ value: Bool) {
        restartRecommended = value
        GlassButtonFactory.styleRestartButton(restartButton, applyButton: applyButton, emphasized: value)
    }

    @objc func clearHistoryClicked() {
        guard !busy else { return }
        confirmClearHistory()
    }

    @objc func about() {
        if activeAboutSheet != nil { return }

        let sheetWidth: CGFloat = 372
        let sheet = ClosableSheetWindow(
            contentRect: NSRect(x: 0, y: 0, width: sheetWidth, height: 476),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        sheet.isReleasedWhenClosed = false
        sheet.titleVisibility = .hidden
        sheet.titlebarAppearsTransparent = true
        sheet.onCancel = { [weak self] in self?.closeAboutSheet() }

        let root = NSVisualEffectView()
        root.translatesAutoresizingMaskIntoConstraints = false
        root.material = .popover
        root.blendingMode = .behindWindow
        root.state = .active

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 20, right: 24)

        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 56),
            iconView.heightAnchor.constraint(equalToConstant: 56),
        ])

        let titleLabel = makeLabel("MacGPS", size: 19, weight: .bold, color: .labelColor)
        let subtitleLabel = makeLabel("Mac位置修改 \(appVersionString)（测试版） · macOS 原生模拟定位工具", size: 11.5, weight: .medium, color: .secondaryLabelColor)

        let descLabel = makeWrappingLabel(
            "当前底图：\(currentMapProvider.name) · 搜索：\(currentSearchEngine.shortName)\n测试版新增：海外地区同步（智能防黑格预检）、一键系统地区切换、代理 TUN 与地图瓦片诊断。",
            size: 11.5,
            color: .secondaryLabelColor
        )
        descLabel.alignment = .center

        let starButton = GlassPillButton(
            title: "一键给项目标 Star",
            symbol: "star.fill",
            style: .primaryAccent,
            height: 36,
            fontSize: 13,
            target: self,
            action: #selector(starProjectClicked)
        )
        starButton.toolTip = projectGitHubURL.absoluteString

        let sep1 = HairlineView()

        let contactTitle = makeLabel("联系作者", size: 13, weight: .semibold, color: .labelColor)
        let contactHint = makeLabel("微信扫码联系作者，反馈问题或获取更新", size: 11, weight: .regular, color: .secondaryLabelColor)

        let qrCard = NSView()
        qrCard.translatesAutoresizingMaskIntoConstraints = false
        qrCard.wantsLayer = true
        qrCard.layer?.backgroundColor = NSColor.white.cgColor
        qrCard.layer?.cornerRadius = 14
        qrCard.layer?.cornerCurve = .continuous
        qrCard.layer?.borderWidth = 0.75
        qrCard.layer?.borderColor = NSColor.black.withAlphaComponent(0.08).cgColor
        qrCard.layer?.shadowColor = NSColor.black.cgColor
        qrCard.layer?.shadowOpacity = 0.12
        qrCard.layer?.shadowRadius = 8
        qrCard.layer?.shadowOffset = CGSize(width: 0, height: -2)

        let qrImageView = NSImageView()
        qrImageView.translatesAutoresizingMaskIntoConstraints = false
        qrImageView.imageScaling = .scaleProportionallyUpOrDown
        if let qrURL = Bundle.main.url(forResource: "AuthorQR", withExtension: "png"),
           let qrImg = NSImage(contentsOf: qrURL) {
            qrImageView.image = qrImg
        }
        qrImageView.setAccessibilityLabel("联系作者二维码")
        qrCard.addSubview(qrImageView)
        NSLayoutConstraint.activate([
            qrCard.widthAnchor.constraint(equalToConstant: 156),
            qrCard.heightAnchor.constraint(equalToConstant: 156),
            qrImageView.leadingAnchor.constraint(equalTo: qrCard.leadingAnchor, constant: 6),
            qrImageView.trailingAnchor.constraint(equalTo: qrCard.trailingAnchor, constant: -6),
            qrImageView.topAnchor.constraint(equalTo: qrCard.topAnchor, constant: 6),
            qrImageView.bottomAnchor.constraint(equalTo: qrCard.bottomAnchor, constant: -6),
        ])

        let sep2 = HairlineView()

        let creditLabel = makeWrappingLabel(
            "MIT 开源协议 · 基于 FOJGF/macos-simulated-location\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            size: 10,
            color: .tertiaryLabelColor
        )
        creditLabel.alignment = .center

        let closeButton = GlassPillButton(
            title: "知道了",
            style: .secondary,
            height: 32,
            fontSize: 12.5,
            target: self,
            action: #selector(closeAboutSheet)
        )

        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(subtitleLabel)
        stack.addArrangedSubview(descLabel)
        stack.addArrangedSubview(starButton)
        stack.addArrangedSubview(sep1)
        stack.addArrangedSubview(contactTitle)
        stack.addArrangedSubview(contactHint)
        stack.addArrangedSubview(qrCard)
        stack.addArrangedSubview(sep2)
        stack.addArrangedSubview(creditLabel)
        stack.addArrangedSubview(closeButton)

        stack.setCustomSpacing(8, after: iconView)
        stack.setCustomSpacing(2, after: titleLabel)
        stack.setCustomSpacing(10, after: subtitleLabel)
        stack.setCustomSpacing(12, after: descLabel)
        stack.setCustomSpacing(14, after: starButton)
        stack.setCustomSpacing(12, after: sep1)
        stack.setCustomSpacing(2, after: contactTitle)
        stack.setCustomSpacing(10, after: contactHint)
        stack.setCustomSpacing(14, after: qrCard)
        stack.setCustomSpacing(10, after: sep2)
        stack.setCustomSpacing(12, after: creditLabel)

        root.addSubview(stack)
        sheet.contentView = root
        let contentWidth = sheetWidth - 48
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: sheetWidth),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            descLabel.widthAnchor.constraint(equalToConstant: contentWidth),
            starButton.widthAnchor.constraint(equalToConstant: contentWidth),
            sep1.widthAnchor.constraint(equalToConstant: contentWidth),
            sep2.widthAnchor.constraint(equalToConstant: contentWidth),
            creditLabel.widthAnchor.constraint(equalToConstant: contentWidth),
            closeButton.widthAnchor.constraint(equalToConstant: 128),
        ])

        let fitted = root.fittingSize
        sheet.setContentSize(NSSize(width: sheetWidth, height: max(460, ceil(fitted.height))))
        activeAboutSheet = sheet
        window.beginSheet(sheet) { [weak self] _ in
            self?.activeAboutSheet = nil
        }
    }

    @objc private func starProjectClicked() {
        NSWorkspace.shared.open(projectGitHubURL)
        showToast("已打开 GitHub 仓库，感谢点 Star！")
    }

    @objc private func closeAboutSheet() {
        guard let sheet = activeAboutSheet else { return }
        window.endSheet(sheet)
        activeAboutSheet = nil
    }

    private func resetWindowCursor() {
        if let contentView = window?.contentView {
            window.invalidateCursorRects(for: contentView)
        }
        NSCursor.arrow.set()
    }

    private func checkOSUpgradeNotice() {
        guard let lastOp = defaults.dictionary(forKey: "lastOperation"),
              (lastOp["action"] as? String) == "applied",
              let recordedOS = lastOp["osVersion"] as? String,
              !recordedOS.isEmpty else { return }
        let currentOS = ProcessInfo.processInfo.operatingSystemVersionString
        guard recordedOS != currentOS else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let snap = RegionDiagnosticsReader.readLocalSnapshot(pepGcc: nil)
            guard snap.countrydLocked else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.setStatus(StatusMessage(
                    title: "检测到 macOS 已更新 · 建议刷新或恢复",
                    detail: "系统版本已从 \(recordedOS) 更新为 \(currentOS)，而国家码缓存仍处于锁定状态；建议重新应用一次以兼容新系统格式，或先点「恢复定位」。",
                    tone: .neutral
                ))
            }
        }
    }

    // MARK: - v1.4 Beta: Overseas Sync, Pre-Flight Guard, GeoServices Cleanup & Environment Diagnostics

    private var effectiveSyncDecision: CoordinateCountryResolver.SyncTargetDecision {
        CoordinateCountryResolver.evaluateSyncTarget(
            preference: countryCodePreference,
            geocodedISO: resolvedGeocodedISO,
            lat: selected.lat,
            lon: selected.lon
        )
    }

    private var effectiveTargetCountryCode: String? {
        if case .sync(let cc) = effectiveSyncDecision { return cc }
        return nil
    }

    private func refreshCountrySyncUI() {
        guard let syncCountrySwitch, let countryPopup, let countryPickerContainer, let countryRowDetailLabel else { return }
        syncCountrySwitch.state = syncCountryCodeBeta ? .on : .off
        countryPickerContainer.isHidden = !syncCountryCodeBeta
        countryPopup.isEnabled = !busy && syncCountryCodeBeta

        let autoISO = CoordinateCountryResolver.resolve(
            preference: CountryCodePreset.autoCode,
            geocodedISO: resolvedGeocodedISO,
            lat: selected.lat,
            lon: selected.lon
        )
        if let firstItem = countryPopup.item(at: 0) {
            if let autoISO {
                firstItem.title = autoISO == "CN" ? "自动 (中国大陆 · 仅GPS)" : "自动 (\(autoISO))"
            } else {
                firstItem.title = "自动 (待识别)"
            }
        }
        if let idx = CountryCodePreset.presets.firstIndex(where: { $0.code == countryCodePreference }) {
            countryPopup.selectItem(at: idx)
        } else {
            countryPopup.selectItem(at: 0)
        }
        switch effectiveSyncDecision {
        case .sync(let target):
            countryRowDetailLabel.stringValue = "应用前自动预检代理与国际地图；锁定 \(target) 并清理旧缓存。"
            countryRowDetailLabel.textColor = .tertiaryLabelColor
        case .skipMainlandChina:
            countryRowDetailLabel.stringValue = "所选位置为中国大陆，本次仅修改 GPS（不锁定国家码）。"
            countryRowDetailLabel.textColor = .secondaryLabelColor
        case .unknown:
            countryRowDetailLabel.stringValue = "点击应用时将自动逆地理识别国家，或可在上方手动指定。"
            countryRowDetailLabel.textColor = .secondaryLabelColor
        }
    }

    private func refreshDiagnosticsButtonBadge() {
        guard diagnosticsButton != nil else { return }
        let hasAppliedBefore = (defaults.dictionary(forKey: "lastOperation")?["action"] as? String) == "applied"
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let proxyMode = SystemNetworkInspector.detectProxyMode()
            let snap = RegionDiagnosticsReader.readLocalSnapshot(pepGcc: nil, proxyMode: proxyMode)
            let issues = RegionDiagnosticsReader.localIssueCount(for: snap)
            DispatchQueue.main.async {
                guard let self, let diagnosticsButton = self.diagnosticsButton else { return }
                if issues > 0 && (snap.countrydLocked || hasAppliedBefore || proxyMode == .systemProxyOnly) {
                    diagnosticsButton.title = "环境诊断与修复 · 发现 \(issues) 项待优化"
                    diagnosticsButton.contentTintColor = .systemOrange
                } else {
                    diagnosticsButton.title = "环境诊断与修复（高德标 / News / 代理）"
                    diagnosticsButton.contentTintColor = .controlAccentColor
                }
            }
        }
    }

    private func scheduleCountryGeocode(for point: LocationPoint) {
        geocodeWorkItem?.cancel()
        countryGeocoder.cancelGeocode()
        geocodeGeneration += 1
        let gen = geocodeGeneration
        let targetPoint = point
        let work = DispatchWorkItem { [weak self] in
            guard let self, gen == self.geocodeGeneration else { return }
            let loc = CLLocation(latitude: targetPoint.lat, longitude: targetPoint.lon)
            self.countryGeocoder.reverseGeocodeLocation(loc) { [weak self] placemarks, _ in
                DispatchQueue.main.async {
                    guard let self, gen == self.geocodeGeneration else { return }
                    if let iso = placemarks?.first?.isoCountryCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                       iso.count == 2 {
                        self.resolvedGeocodedISO = iso
                        self.refreshCountrySyncUI()
                    }
                }
            }
        }
        geocodeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    @objc private func syncCountryToggled() {
        guard !busy else { return }
        syncCountryCodeBeta = (syncCountrySwitch.state == .on)
        defaults.set(syncCountryCodeBeta, forKey: "syncCountryCodeBetaV2")
        defaults.set(syncCountryCodeBeta, forKey: "syncCountryCodeBeta")
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.allowsImplicitAnimation = true
            refreshCountrySyncUI()
            inspectorCard.layoutSubtreeIfNeeded()
        }
        if syncCountryCodeBeta {
            if let cc = effectiveTargetCountryCode {
                showToast("已开启海外地区同步（Beta）· 将同步 \(cc)")
            } else {
                showToast("已开启海外地区同步（Beta）· 选海外位置时自动生效")
            }
        } else {
            showToast("已关闭海外地区同步（下次应用时将还原国家码缓存）")
        }
    }

    @objc private func countryPresetChanged() {
        guard !busy else { return }
        let code = (countryPopup.selectedItem?.representedObject as? String) ?? CountryCodePreset.autoCode
        countryCodePreference = CountryCodePreset.normalizedPreference(code)
        defaults.set(countryCodePreference, forKey: "countryCodePreference")
        refreshCountrySyncUI()
    }

    /// Asynchronously clears region-bearing GeoServices cache files after waiting for Maps.app to exit,
    /// and gently restarts user-level com.apple.geod so SQLite WAL state stays clean.
    private func clearGeoServicesCacheAsync(
        terminateMaps: Bool = false,
        completion: @escaping (_ removed: Int, _ failed: Int, _ closedMaps: Bool) -> Void
    ) {
        let runningMaps = terminateMaps ? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Maps") : []
        var closedMaps = false
        for app in runningMaps {
            if app.terminate() { closedMaps = true }
        }
        let didRequestClose = closedMaps
        DispatchQueue.global(qos: .userInitiated).async {
            if didRequestClose {
                let deadline = Date().addingTimeInterval(2.0)
                while Date() < deadline && runningMaps.contains(where: { !$0.isTerminated }) {
                    Thread.sleep(forTimeInterval: 0.08)
                }
            }
            let fm = FileManager.default
            let cacheURL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Caches/GeoServices", isDirectory: true)
            let regionTargets = [
                "DirectReadConfigStore.plist",
                "ActiveTileGroup.pbd",
                "Experiments.pbd",
                "ResourceManifest.pbd",
                "SearchAttribution.pbd",
                "SearchAttribution",
                "RegionalResources",
                "Resources",
                "networkDefaults.plist",
            ]
            var removed = 0
            var failed = 0
            for name in regionTargets {
                let targetURL = cacheURL.appendingPathComponent(name)
                guard fm.fileExists(atPath: targetURL.path) else { continue }
                do {
                    try fm.removeItem(at: targetURL)
                    removed += 1
                } catch {
                    failed += 1
                }
            }
            // Gently restart user-level geod so in-memory country/manifest cache reloads without touching SQLite WAL mid-write.
            let kick = Process()
            kick.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            kick.arguments = ["kickstart", "-k", "gui/\(getuid())/com.apple.geod"]
            kick.standardOutput = Pipe()
            kick.standardError = Pipe()
            try? kick.run()
            kick.waitUntilExit()

            DispatchQueue.main.async {
                completion(removed, failed, didRequestClose)
            }
        }
    }

    /// Runs lightweight parallel HTTPS probes for Apple GeoIP (pep/gcc), international Apple Maps tiles, Siri AI, PCC relay, and Fake-IP detection.
    private func runNetworkProbes(
        timeout: TimeInterval,
        trackForDiagnostics: Bool = false,
        completion: @escaping (NetworkProbeResults, String?) -> Void
    ) {
        let proxyMode = SystemNetworkInspector.detectProxyMode()
        let group = DispatchGroup()
        let lock = NSLock()
        var pepCode: String?
        var pepErr: String?
        var mapsOK = false
        var siriOK = false
        var pccCloudflareOK = false
        var pccFastlyOK = false
        var chatgptOK = false
        var fakeIP = false
        var finished = false
        var tasksUnderLock: [URLSessionDataTask] = []

        func makeReq(_ urlString: String, method: String) -> URLRequest {
            var req = URLRequest(url: URL(string: urlString)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            req.httpMethod = method
            req.setValue(appAgent, forHTTPHeaderField: "User-Agent")
            return req
        }

        // 0. Check DNS for Clash/Mihomo Fake-IP range (198.18.0.0/15) on serialized background queue
        group.enter()
        SystemNetworkInspector.detectFakeIPAsync { detected in
            lock.lock()
            fakeIP = detected
            lock.unlock()
            group.leave()
        }

        // 1. pep/gcc
        group.enter()
        let pepTask = searchSession.dataTask(with: makeReq("https://gspe1-ssl.ls.apple.com/pep/gcc", method: "GET")) { data, response, error in
            lock.lock()
            if let error {
                pepErr = error.localizedDescription
            } else if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                pepErr = "HTTP \(http.statusCode)"
            } else if let data {
                let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if raw.count == 2 && raw.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) {
                    pepCode = raw
                } else {
                    pepErr = "返回异常：\(raw.prefix(24))"
                }
            }
            lock.unlock()
            group.leave()
        }

        // 2. International Apple Maps edge reachability (any HTTP response proves TLS + routing work)
        group.enter()
        let mapsTask = searchSession.dataTask(with: makeReq("https://gspe19-ssl.ls.apple.com/", method: "HEAD")) { _, response, error in
            lock.lock()
            mapsOK = (error == nil && response is HTTPURLResponse)
            lock.unlock()
            group.leave()
        }

        // 3. Siri backend reachability
        group.enter()
        let siriTask = searchSession.dataTask(with: makeReq("https://guzzoni.apple.com/", method: "HEAD")) { _, response, error in
            lock.lock()
            siriOK = (error == nil && response is HTTPURLResponse)
            lock.unlock()
            group.leave()
        }

        // 4. Apple Intelligence Private Cloud Compute (OHTTP relay) reachability
        group.enter()
        let pccCFTask = searchSession.dataTask(with: makeReq("https://apple-relay.cloudflare.com/", method: "HEAD")) { _, response, error in
            lock.lock()
            pccCloudflareOK = (error == nil && response is HTTPURLResponse)
            lock.unlock()
            group.leave()
        }

        group.enter()
        let pccFastlyTask = searchSession.dataTask(with: makeReq("https://apple-relay.fastly-edge.com/", method: "HEAD")) { _, response, error in
            lock.lock()
            pccFastlyOK = (error == nil && response is HTTPURLResponse)
            lock.unlock()
            group.leave()
        }

        // 5. Siri ChatGPT extension (OpenAI) reachability & region availability (401 = reachable in supported region; 403 = region blocked)
        group.enter()
        let chatgptTask = searchSession.dataTask(with: makeReq("https://api.openai.com/v1/models", method: "HEAD")) { _, response, error in
            lock.lock()
            if error == nil, let http = response as? HTTPURLResponse {
                chatgptOK = (http.statusCode != 403)
            }
            lock.unlock()
            group.leave()
        }

        let allTasks = [pepTask, mapsTask, siriTask, pccCFTask, pccFastlyTask, chatgptTask]
        lock.lock()
        tasksUnderLock = allTasks
        lock.unlock()

        if trackForDiagnostics {
            activeDiagTasks.forEach { $0.cancel() }
            activeDiagTasks = allTasks
        }
        allTasks.forEach { $0.resume() }

        let finishOnce: () -> Void = {
            lock.lock()
            if finished { lock.unlock(); return }
            finished = true
            let result = NetworkProbeResults(
                pepGcc: pepCode,
                mapsTileReachable: mapsOK,
                siriReachable: siriOK,
                pccRelayReachable: pccCloudflareOK || pccFastlyOK,
                chatgptReachable: chatgptOK,
                fakeIPDetected: fakeIP,
                proxyMode: proxyMode
            )
            let errCopy = pepErr
            lock.unlock()
            DispatchQueue.main.async {
                completion(result, errCopy)
            }
        }

        group.notify(queue: .global(qos: .userInitiated)) {
            finishOnce()
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout + 0.4) {
            lock.lock()
            let pending = tasksUnderLock
            lock.unlock()
            pending.forEach { $0.cancel() }
            finishOnce()
        }
    }

    @objc func openDiagnosticsClicked() {
        guard !busy else { return }
        if activeDiagnosticsSheet != nil { return }

        let sheetWidth: CGFloat = 536
        let sheet = ClosableSheetWindow(
            contentRect: NSRect(x: 0, y: 0, width: sheetWidth, height: 520),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        sheet.isReleasedWhenClosed = false
        sheet.titleVisibility = .hidden
        sheet.titlebarAppearsTransparent = true
        sheet.onCancel = { [weak self] in self?.closeDiagnosticsSheet() }

        let root = NSVisualEffectView()
        root.translatesAutoresizingMaskIntoConstraints = false
        root.material = .popover
        root.blendingMode = .behindWindow
        root.state = .active

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 22, bottom: 18, right: 22)

        let titleRow = NSStackView()
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 8
        let titleIcon = makeSymbolView("checkmark.shield.fill", size: 17, weight: .semibold, tint: .controlAccentColor)
        let titleLabel = makeLabel("环境诊断与修复（Beta）", size: 16, weight: .bold, color: .labelColor)
        titleRow.addArrangedSubview(titleIcon)
        titleRow.addArrangedSubview(titleLabel)

        let subtitleLabel = makeWrappingLabel(
            "一站式排查苹果地图高德标 / 黑格、Apple News 地区限制与 Siri AI 网络问题（全部本地检测，不上传个人位置）。",
            size: 11,
            color: .secondaryLabelColor
        )

        func makeDiagRow(title: String) -> (NSView, NSTextField, NSTextField) {
            let row = NSView()
            row.translatesAutoresizingMaskIntoConstraints = false
            let nameLbl = makeLabel(title, size: 12, weight: .semibold, color: .labelColor)
            let badgeLbl = makeLabel("检测中…", size: 11, weight: .semibold, color: .secondaryLabelColor)
            badgeLbl.alignment = .right
            badgeLbl.setContentHuggingPriority(.required, for: .horizontal)
            let valLbl = makeWrappingLabel("—", size: 11, color: .secondaryLabelColor)
            valLbl.isSelectable = false

            row.addSubview(nameLbl)
            row.addSubview(badgeLbl)
            row.addSubview(valLbl)
            NSLayoutConstraint.activate([
                nameLbl.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                nameLbl.topAnchor.constraint(equalTo: row.topAnchor, constant: 8),
                badgeLbl.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                badgeLbl.centerYAnchor.constraint(equalTo: nameLbl.centerYAnchor),
                badgeLbl.leadingAnchor.constraint(greaterThanOrEqualTo: nameLbl.trailingAnchor, constant: 8),

                valLbl.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                valLbl.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                valLbl.topAnchor.constraint(equalTo: nameLbl.bottomAnchor, constant: 2.5),
                valLbl.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -8),
            ])
            return (row, valLbl, badgeLbl)
        }

        let card = TranslucentWellView(cornerRadius: 14)
        let cardStack = NSStackView()
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.orientation = .vertical
        cardStack.alignment = .leading
        cardStack.spacing = 0

        let (localeRow, localeVal, localeBadge) = makeDiagRow(title: "1. 系统语言与地区（AppleLocale）")
        let (pepRow, pepVal, pepBadge) = makeDiagRow(title: "2. Apple 出口 IP（pep/gcc）")
        let (geoRow, geoVal, geoBadge) = makeDiagRow(title: "3. 国际地图与瓦片缓存（GeoServices）")
        let (proxyRow, proxyVal, proxyBadge) = makeDiagRow(title: "4. 代理模式、Siri 与 PCC 中继（TUN / Fake-IP）")
        let (countrydRow, countrydVal, countrydBadge) = makeDiagRow(title: "5. 底层国家码缓存（countryd）")

        diagLocaleValue = localeVal
        diagLocaleBadge = localeBadge
        diagPepValue = pepVal
        diagPepBadge = pepBadge
        diagGeoValue = geoVal
        diagGeoBadge = geoBadge
        diagProxyValue = proxyVal
        diagProxyBadge = proxyBadge
        diagCountrydValue = countrydVal
        diagCountrydBadge = countrydBadge

        let d1 = HairlineView()
        let d2 = HairlineView()
        let d3 = HairlineView()
        let d4 = HairlineView()
        for v in [localeRow, d1, pepRow, d2, geoRow, d3, proxyRow, d4, countrydRow] {
            cardStack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: cardStack.widthAnchor).isActive = true
        }
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            cardStack.topAnchor.constraint(equalTo: card.topAnchor),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])

        let adviceWell = TranslucentWellView(cornerRadius: 12)
        let adviceLabel = makeWrappingLabel("正在分析环境状态…", size: 11, color: .secondaryLabelColor)
        adviceLabel.isSelectable = false
        diagAdviceLabel = adviceLabel
        let adviceScroll = NSScrollView()
        adviceScroll.translatesAutoresizingMaskIntoConstraints = false
        adviceScroll.drawsBackground = false
        adviceScroll.hasVerticalScroller = true
        adviceScroll.autohidesScrollers = true
        adviceScroll.borderType = .noBorder
        let adviceDoc = FlippedView()
        adviceDoc.translatesAutoresizingMaskIntoConstraints = false
        adviceDoc.addSubview(adviceLabel)
        adviceScroll.documentView = adviceDoc
        adviceWell.addSubview(adviceScroll)
        NSLayoutConstraint.activate([
            adviceScroll.leadingAnchor.constraint(equalTo: adviceWell.leadingAnchor, constant: 12),
            adviceScroll.trailingAnchor.constraint(equalTo: adviceWell.trailingAnchor, constant: -12),
            adviceScroll.topAnchor.constraint(equalTo: adviceWell.topAnchor, constant: 8),
            adviceScroll.bottomAnchor.constraint(equalTo: adviceWell.bottomAnchor, constant: -8),
            adviceScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            adviceScroll.heightAnchor.constraint(lessThanOrEqualToConstant: 128),
            adviceDoc.widthAnchor.constraint(equalTo: adviceScroll.contentView.widthAnchor),
            adviceLabel.leadingAnchor.constraint(equalTo: adviceDoc.leadingAnchor),
            adviceLabel.trailingAnchor.constraint(equalTo: adviceDoc.trailingAnchor),
            adviceLabel.topAnchor.constraint(equalTo: adviceDoc.topAnchor),
            adviceLabel.bottomAnchor.constraint(equalTo: adviceDoc.bottomAnchor),
        ])

        let findMyTip = makeWrappingLabel(
            "💡 验证定位请看本机「地图」蓝点；iPhone「查找 (Find My)」显示「在你身边 (With You)」是蓝牙近场感应，不代表定位失效。",
            size: 10.5,
            color: .tertiaryLabelColor
        )

        let quickRow = NSStackView()
        quickRow.orientation = .horizontal
        quickRow.alignment = .centerY
        quickRow.distribution = .fillEqually
        quickRow.spacing = 8

        let localeBtn = GlassPillButton(
            title: "一键切美区",
            symbol: "globe",
            style: .secondary,
            height: 32,
            fontSize: 11,
            target: self,
            action: #selector(quickLocaleActionClicked)
        )
        diagLocaleActionButton = localeBtn
        let clearGeoBtn = GlassPillButton(
            title: "重置地图缓存",
            symbol: "arrow.triangle.2.circlepath",
            style: .secondary,
            height: 32,
            fontSize: 11,
            target: self,
            action: #selector(clearGeoCacheClicked)
        )
        let refreshPCCBtn = GlassPillButton(
            title: "刷新 PCC 服务",
            symbol: "network",
            style: .secondary,
            height: 32,
            fontSize: 11,
            target: self,
            action: #selector(refreshPCCDaemonsClicked)
        )
        refreshPCCBtn.toolTip = "免管理员权限重启本机用户级 Siri/PCC 中继守护进程（privatecloudcomputed / networkserviceproxy / swtransparencyd），不删除证明库"
        let copyRulesBtn = GlassPillButton(
            title: "复制代理规则",
            symbol: "doc.on.doc",
            style: .secondary,
            height: 32,
            fontSize: 11,
            target: self,
            action: #selector(copyProxyRulesClicked)
        )
        quickRow.addArrangedSubview(localeBtn)
        quickRow.addArrangedSubview(clearGeoBtn)
        quickRow.addArrangedSubview(refreshPCCBtn)
        quickRow.addArrangedSubview(copyRulesBtn)

        let footerRow = NSStackView()
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.spacing = 8

        let refreshBtn = GlassPillButton(
            title: "刷新检测",
            symbol: "arrow.clockwise",
            style: .secondary,
            height: 32,
            fontSize: 11.5,
            target: self,
            action: #selector(refreshDiagnosticsClicked)
        )
        let copyReportBtn = GlassPillButton(
            title: "复制报告",
            symbol: "square.and.arrow.up",
            style: .secondary,
            height: 32,
            fontSize: 11.5,
            target: self,
            action: #selector(copyDiagnosticsReportClicked)
        )
        let copyAIPromptBtn = GlassPillButton(
            title: "复制 AI 排障提示词",
            symbol: "sparkles",
            style: .secondary,
            height: 32,
            fontSize: 11.5,
            target: self,
            action: #selector(copyAIPromptFromDiagnosticsClicked)
        )
        copyAIPromptBtn.toolTip = "生成包含本机诊断信息的完整排障提示词（不含个人坐标），直接粘贴给电脑上的 AI Agent 自动排查并修复"
        let closeBtn = GlassPillButton(
            title: "完成",
            style: .primaryAccent,
            height: 32,
            fontSize: 12.5,
            target: self,
            action: #selector(closeDiagnosticsSheet)
        )
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footerRow.addArrangedSubview(refreshBtn)
        footerRow.addArrangedSubview(copyReportBtn)
        footerRow.addArrangedSubview(copyAIPromptBtn)
        footerRow.addArrangedSubview(spacer)
        footerRow.addArrangedSubview(closeBtn)
        NSLayoutConstraint.activate([
            refreshBtn.widthAnchor.constraint(equalToConstant: 90),
            copyReportBtn.widthAnchor.constraint(equalToConstant: 92),
            copyAIPromptBtn.widthAnchor.constraint(equalToConstant: 156),
            closeBtn.widthAnchor.constraint(equalToConstant: 76),
        ])

        stack.addArrangedSubview(titleRow)
        stack.addArrangedSubview(subtitleLabel)
        stack.addArrangedSubview(card)
        stack.addArrangedSubview(adviceWell)
        stack.addArrangedSubview(findMyTip)
        stack.addArrangedSubview(quickRow)
        stack.addArrangedSubview(footerRow)
        stack.setCustomSpacing(4, after: titleRow)
        stack.setCustomSpacing(8, after: findMyTip)
        stack.setCustomSpacing(8, after: quickRow)

        root.addSubview(stack)
        sheet.contentView = root
        let contentWidth = sheetWidth - 44
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: sheetWidth),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            subtitleLabel.widthAnchor.constraint(equalToConstant: contentWidth),
            card.widthAnchor.constraint(equalToConstant: contentWidth),
            adviceWell.widthAnchor.constraint(equalToConstant: contentWidth),
            findMyTip.widthAnchor.constraint(equalToConstant: contentWidth),
            quickRow.widthAnchor.constraint(equalToConstant: contentWidth),
            footerRow.widthAnchor.constraint(equalToConstant: contentWidth),
        ])

        activeDiagnosticsSheet = sheet
        refreshDiagnostics()

        root.layoutSubtreeIfNeeded()
        let fitted = root.fittingSize
        let maxHeight = max(520, (window.screen?.visibleFrame.height ?? 800) - 96)
        sheet.setContentSize(NSSize(width: sheetWidth, height: min(max(500, ceil(fitted.height)), maxHeight)))
        window.beginSheet(sheet) { [weak self] _ in
            self?.activeDiagTasks.forEach { $0.cancel() }
            self?.activeDiagTasks.removeAll()
            self?.activeDiagnosticsSheet = nil
            self?.diagLocaleValue = nil
            self?.diagLocaleBadge = nil
            self?.diagPepValue = nil
            self?.diagPepBadge = nil
            self?.diagGeoValue = nil
            self?.diagGeoBadge = nil
            self?.diagProxyValue = nil
            self?.diagProxyBadge = nil
            self?.diagCountrydValue = nil
            self?.diagCountrydBadge = nil
            self?.diagAdviceLabel = nil
            self?.diagLocaleActionButton = nil
            self?.refreshDiagnosticsButtonBadge()
        }
    }

    @objc private func refreshDiagnosticsClicked() {
        refreshDiagnostics()
    }

    private func refreshDiagnostics() {
        diagRefreshToken += 1
        let token = diagRefreshToken
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let proxyMode = SystemNetworkInspector.detectProxyMode()
            let initialSnap = RegionDiagnosticsReader.readLocalSnapshot(
                pepGcc: nil,
                mapsTileReachable: nil,
                siriReachable: nil,
                pccRelayReachable: nil,
                fakeIPDetected: false,
                proxyMode: proxyMode
            )
            DispatchQueue.main.async {
                guard let self, token == self.diagRefreshToken, self.activeDiagnosticsSheet != nil else { return }
                self.lastDiagnosticsSnapshot = initialSnap
                self.renderDiagnostics(initialSnap, probesLoading: true, pepError: nil)
            }
        }

        runNetworkProbes(timeout: 7.0, trackForDiagnostics: true) { [weak self] probes, pepErr in
            guard let self, token == self.diagRefreshToken, self.activeDiagnosticsSheet != nil else { return }
            self.activeDiagTasks.removeAll()
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let updated = RegionDiagnosticsReader.readLocalSnapshot(
                    pepGcc: probes.pepGcc,
                    mapsTileReachable: probes.mapsTileReachable,
                    siriReachable: probes.siriReachable,
                    pccRelayReachable: probes.pccRelayReachable,
                    chatgptReachable: probes.chatgptReachable,
                    fakeIPDetected: probes.fakeIPDetected,
                    proxyMode: probes.proxyMode
                )
                DispatchQueue.main.async {
                    guard let self, token == self.diagRefreshToken, self.activeDiagnosticsSheet != nil else { return }
                    self.lastDiagnosticsSnapshot = updated
                    self.renderDiagnostics(updated, probesLoading: false, pepError: pepErr)
                }
            }
        }
    }

    private func renderDiagnostics(_ snap: RegionDiagnosticsSnapshot, probesLoading: Bool, pepError: String?) {
        // 1. System locale
        let regionDisplay = snap.systemRegionCode.isEmpty ? "未知" : snap.systemRegionCode
        let hasLocaleBackup = SystemLocaleSwitcher.hasBackup(defaults: defaults)
        diagLocaleValue?.stringValue = "当前：\(snap.localeIdentifier)（地区：\(regionDisplay)）" + (hasLocaleBackup ? " · 可一键还原" : "")
        if RegionDiagnosticsReader.newsSupportedRegions.contains(snap.systemRegionCode) {
            diagLocaleBadge?.stringValue = "✓ 支持 News"
            diagLocaleBadge?.textColor = .systemGreen
            diagLocaleActionButton?.title = hasLocaleBackup ? "还原原地区" : "系统地区设置"
        } else if snap.systemRegionCode == "CN" {
            diagLocaleBadge?.stringValue = "⚠ 中国大陆"
            diagLocaleBadge?.textColor = .systemOrange
            diagLocaleActionButton?.title = "一键切美区(保中文)"
        } else {
            diagLocaleBadge?.stringValue = "• \(regionDisplay)"
            diagLocaleBadge?.textColor = .secondaryLabelColor
            diagLocaleActionButton?.title = hasLocaleBackup ? "还原原地区" : "一键切美区(保中文)"
        }

        // 2. Apple pep/gcc
        if probesLoading {
            diagPepValue?.stringValue = "正在请求 https://gspe1-ssl.ls.apple.com/pep/gcc …"
            diagPepBadge?.stringValue = "检测中…"
            diagPepBadge?.textColor = .secondaryLabelColor
        } else if let cc = snap.pepGcc {
            diagPepValue?.stringValue = "返回国家码：\(cc)"
            if cc == "CN" {
                diagPepBadge?.stringValue = "⚠ CN 出口"
                diagPepBadge?.textColor = .systemOrange
            } else {
                diagPepBadge?.stringValue = "✓ \(cc) 出口"
                diagPepBadge?.textColor = .systemGreen
            }
        } else {
            diagPepValue?.stringValue = "检测失败：\(pepError ?? "无法连接")"
            diagPepBadge?.stringValue = "✕ 失败"
            diagPepBadge?.textColor = .systemRed
        }

        // 3. International Maps & GeoServices cache
        let tileDesc: String
        switch snap.tileGroupStatus {
        case .international: tileDesc = "国际服瓦片已加载"
        case .chinaAutoNavi: tileDesc = "仍为高德国内服"
        case .missing: tileDesc = "瓦片配置未生成"
        case .unknown: tileDesc = "瓦片配置已生成"
        }
        let storeDesc = snap.geoServicesCountryCode.map { "缓存=\($0)" } ?? "缓存已清空"
        let mapsNetDesc: String
        if probesLoading {
            mapsNetDesc = "正在测速国际服…"
        } else if snap.mapsTileReachable == true {
            mapsNetDesc = "gspe19-ssl 连通"
        } else {
            mapsNetDesc = "gspe19-ssl 不可达"
        }
        diagGeoValue?.stringValue = "\(mapsNetDesc) · \(tileDesc) · \(storeDesc)"
        if snap.mapsTileReachable == false {
            diagGeoBadge?.stringValue = "✕ 国际服不通"
            diagGeoBadge?.textColor = .systemRed
        } else if snap.tileGroupStatus == .chinaAutoNavi || snap.geoServicesCountryCode == "CN" {
            diagGeoBadge?.stringValue = "⚠ 含 CN / 高德"
            diagGeoBadge?.textColor = .systemOrange
        } else if snap.tileGroupStatus == .international {
            diagGeoBadge?.stringValue = "✓ 国际服正常"
            diagGeoBadge?.textColor = .systemGreen
        } else if snap.tileGroupStatus == .missing && snap.countrydLocked {
            diagGeoBadge?.stringValue = "⚠ 未拉到瓦片"
            diagGeoBadge?.textColor = .systemOrange
        } else {
            diagGeoBadge?.stringValue = probesLoading ? "检测中…" : "待地图重建"
            diagGeoBadge?.textColor = .secondaryLabelColor
        }

        // 4. Proxy mode, Siri AI, PCC Relay & ChatGPT Extension
        let siriDesc: String
        let pccDesc: String
        let gptDesc: String
        if probesLoading {
            siriDesc = "正在测 Siri、PCC 与 ChatGPT…"
            pccDesc = ""
            gptDesc = ""
        } else {
            siriDesc = snap.siriReachable == true ? "Siri 连通" : "Siri 不可达"
            pccDesc = snap.pccRelayReachable == true ? " · PCC 连通" : " · PCC 不可达"
            gptDesc = snap.chatgptReachable == true ? " · ChatGPT 连通" : " · ChatGPT 不通"
        }
        let fakeIPDesc = (!probesLoading && snap.fakeIPDetected) ? " · Fake-IP" : ""
        diagProxyValue?.stringValue = "\(snap.proxyMode.label) · \(siriDesc)\(pccDesc)\(gptDesc)\(fakeIPDesc)"
        if snap.amfiBypassDetected {
            diagProxyBadge?.stringValue = "⚠ AMFI 异常"
            diagProxyBadge?.textColor = .systemRed
        } else if snap.proxyMode == .systemProxyOnly {
            diagProxyBadge?.stringValue = "⚠ 未开 TUN"
            diagProxyBadge?.textColor = .systemOrange
        } else if snap.siriReachable == false || snap.pccRelayReachable == false {
            diagProxyBadge?.stringValue = "⚠ Siri/PCC 不通"
            diagProxyBadge?.textColor = .systemOrange
        } else if snap.chatgptReachable == false {
            diagProxyBadge?.stringValue = "⚠ ChatGPT 不通"
            diagProxyBadge?.textColor = .systemOrange
        } else if probesLoading {
            diagProxyBadge?.stringValue = "检测中…"
            diagProxyBadge?.textColor = .secondaryLabelColor
        } else if snap.fakeIPDetected {
            diagProxyBadge?.stringValue = "⚠ 含 Fake-IP"
            diagProxyBadge?.textColor = .systemOrange
        } else {
            let tunOK = (snap.proxyMode == .tunActive || snap.proxyMode == .tunAndSystemProxy)
            diagProxyBadge?.stringValue = tunOK ? "✓ TUN 正常" : "✓ 连通正常"
            diagProxyBadge?.textColor = .systemGreen
        }

        // 5. countryd
        if !snap.countrydPresent {
            diagCountrydValue?.stringValue = "本机暂未找到 countryCodeCache.plist · macOS \(snap.osVersionString)"
            diagCountrydBadge?.stringValue = "未生成"
            diagCountrydBadge?.textColor = .secondaryLabelColor
        } else {
            let comb = snap.countrydCombined.isEmpty ? "无" : snap.countrydCombined.joined(separator: ",")
            let wifi = snap.countrydWiFi.isEmpty ? "无" : snap.countrydWiFi.joined(separator: ",")
            let geoip = snap.countrydGeoIP.isEmpty ? "无" : snap.countrydGeoIP.joined(separator: ",")
            let lockDesc = snap.countrydLocked ? "已锁定 (uchg)" : "未锁定"
            diagCountrydValue?.stringValue = "综合：\(comb) · Wi-Fi：\(wifi) · GeoIP：\(geoip) · \(lockDesc)"
            if snap.countrydCombined.contains("CN") {
                diagCountrydBadge?.stringValue = "⚠ 含 CN"
                diagCountrydBadge?.textColor = .systemOrange
            } else if !snap.countrydCombined.isEmpty {
                diagCountrydBadge?.stringValue = snap.countrydLocked ? "✓ 已锁定 \(comb)" : "✓ \(comb)"
                diagCountrydBadge?.textColor = .systemGreen
            } else {
                diagCountrydBadge?.stringValue = "未知"
                diagCountrydBadge?.textColor = .secondaryLabelColor
            }
        }

        diagAdviceLabel?.stringValue = RegionDiagnosticsReader.adviceText(for: snap)

        if let sheet = activeDiagnosticsSheet, let root = sheet.contentView {
            root.layoutSubtreeIfNeeded()
            let fitted = root.fittingSize
            let maxHeight = max(520, (window.screen?.visibleFrame.height ?? 800) - 96)
            let targetHeight = min(max(500, ceil(fitted.height)), maxHeight)
            if abs(sheet.frame.height - targetHeight) > 8 {
                sheet.setContentSize(NSSize(width: sheet.frame.width, height: targetHeight))
            }
        }
    }

    @objc private func quickLocaleActionClicked() {
        let current = SystemLocaleSwitcher.currentAppleLocale()
        let region = RegionDiagnosticsReader.extractRegionCode(from: current)
        if RegionDiagnosticsReader.newsSupportedRegions.contains(region) {
            if let restored = SystemLocaleSwitcher.restoreIfBackedUp(defaults: defaults) {
                refreshDiagnostics()
                showToast("已还原系统地区为 \(restored)（重启后完全生效）")
            } else if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        let targetRegion = (effectiveTargetCountryCode.flatMap { RegionDiagnosticsReader.newsSupportedRegions.contains($0) ? $0 : nil }) ?? "US"
        let res = SystemLocaleSwitcher.switchRegion(to: targetRegion, defaults: defaults)
        refreshDiagnostics()
        setRestartRecommended(true)
        showToast("已将系统地区切换为 \(res.updated)（保留中文界面，重启生效）")
    }

    @objc private func clearGeoCacheClicked() {
        showToast("正在清理地图缓存并刷新地理服务…")
        clearGeoServicesCacheAsync(terminateMaps: true) { [weak self] removed, _, closedMaps in
            guard let self else { return }
            self.refreshDiagnostics()
            let closedNote = closedMaps ? "并已关闭苹果地图，" : ""
            if removed > 0 {
                self.showToast("已清理 \(removed) 项地图缓存，\(closedNote)重开地图即可刷新")
            } else {
                self.showToast("地图缓存已清空，\(closedNote)重开地图即可刷新")
            }
        }
    }

    @objc private func refreshPCCDaemonsClicked() {
        showToast("正在刷新本机 Siri / PCC 中继服务…")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let uid = getuid()
            let services = [
                "gui/\(uid)/com.apple.privatecloudcomputed",
                "gui/\(uid)/com.apple.networkserviceproxy",
                "gui/\(uid)/com.apple.swtransparencyd",
            ]
            var restarted = 0
            for svc in services {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                proc.arguments = ["kickstart", "-k", svc]
                proc.standardOutput = Pipe()
                proc.standardError = Pipe()
                if (try? proc.run()) != nil {
                    proc.waitUntilExit()
                    if proc.terminationStatus == 0 { restarted += 1 }
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshDiagnostics()
                if restarted > 0 {
                    self.showToast("已刷新 \(restarted) 项 Siri/PCC 中继服务（如遇限流请稍等勿连点）")
                } else {
                    self.showToast("本机暂未找到可刷新的 PCC 服务（部分服务需 macOS 15/26+）")
                }
            }
        }
    }

    @objc private func copyProxyRulesClicked() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(RegionLocaleHelper.proxyRulesSnippet, forType: .string)
        showToast("已复制 Apple 地图/AI 代理规则（请记得同时开启 TUN 模式）")
    }

    @objc private func copyDiagnosticsReportClicked() {
        let snap = lastDiagnosticsSnapshot ?? RegionDiagnosticsReader.readLocalSnapshot(
            pepGcc: nil,
            proxyMode: SystemNetworkInspector.detectProxyMode()
        )
        let report = RegionDiagnosticsReader.diagnosticReportText(
            for: snap,
            appVersion: appVersionString,
            architecture: currentArchitectureName()
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        showToast("已复制诊断报告（不含个人坐标与 IP）")
    }

    private func currentArchitectureName() -> String {
        #if arch(arm64)
        return "Apple Silicon (arm64)"
        #else
        return "Intel (x86_64)"
        #endif
    }

    private func makeAITroubleshootingContext(preflightWarnings: [String] = []) -> AITroubleshootingContext {
        let lastAction = defaults.dictionary(forKey: "lastOperation")?["action"] as? String
        return AITroubleshootingContext(
            appVersion: appVersionString,
            architecture: currentArchitectureName(),
            syncCountryEnabled: syncCountryCodeBeta,
            targetCountryPreference: countryCodePreference,
            resolvedTargetCountry: effectiveTargetCountryCode,
            lastOperationAction: lastAction,
            recentErrorTitle: lastErrorStatus?.title,
            recentErrorDetail: lastErrorStatus?.detail,
            preflightWarnings: preflightWarnings
        )
    }

    private func copyAITroubleshootingPrompt(
        existingSnapshot: RegionDiagnosticsSnapshot?,
        probes: NetworkProbeResults? = nil,
        preflightWarnings: [String] = [],
        toastMessage: String = "已复制 AI 排障提示词（不含个人坐标），直接粘贴给电脑上的 AI Agent 即可",
        onCopied: (() -> Void)? = nil
    ) {
        let context = makeAITroubleshootingContext(preflightWarnings: preflightWarnings)
        if let existingSnapshot {
            let prompt = RegionDiagnosticsReader.aiAgentTroubleshootingPrompt(for: existingSnapshot, context: context)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(prompt, forType: .string)
            showToast(toastMessage)
            onCopied?()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let snap: RegionDiagnosticsSnapshot
            if let probes {
                snap = RegionDiagnosticsReader.readLocalSnapshot(
                    pepGcc: probes.pepGcc,
                    mapsTileReachable: probes.mapsTileReachable,
                    siriReachable: probes.siriReachable,
                    pccRelayReachable: probes.pccRelayReachable,
                    chatgptReachable: probes.chatgptReachable,
                    fakeIPDetected: probes.fakeIPDetected,
                    proxyMode: probes.proxyMode
                )
            } else {
                snap = RegionDiagnosticsReader.readLocalSnapshot(
                    pepGcc: nil,
                    proxyMode: SystemNetworkInspector.detectProxyMode()
                )
            }
            let prompt = RegionDiagnosticsReader.aiAgentTroubleshootingPrompt(for: snap, context: context)
            DispatchQueue.main.async {
                guard let self else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(prompt, forType: .string)
                self.showToast(toastMessage)
                onCopied?()
            }
        }
    }

    @objc private func copyAIPromptFromDiagnosticsClicked() {
        copyAITroubleshootingPrompt(
            existingSnapshot: lastDiagnosticsSnapshot,
            preflightWarnings: lastPreflightWarnings
        )
    }

    @objc private func copyAIPromptFromErrorClicked() {
        copyAITroubleshootingPrompt(
            existingSnapshot: nil,
            preflightWarnings: lastPreflightWarnings,
            toastMessage: "已复制 AI 排障提示词（含本次报错与脱敏环境信息），直接粘贴给电脑上的 AI Agent 即可"
        )
    }

    @objc private func copyAIPromptFromMenuClicked() {
        copyAITroubleshootingPrompt(
            existingSnapshot: lastDiagnosticsSnapshot,
            preflightWarnings: lastPreflightWarnings
        )
    }

    @objc private func copyPreflightAIPromptClicked(_ sender: NSButton) {
        copyAITroubleshootingPrompt(
            existingSnapshot: nil,
            probes: lastPreflightProbes,
            preflightWarnings: lastPreflightWarnings,
            toastMessage: "已复制 AI 排障提示词（含网络预检结果），粘贴给本机 AI Agent 即可自动修代理"
        ) {
            sender.title = "✓ 已复制 AI 排障提示词，可直接粘贴给 AI Agent"
            sender.sizeToFit()
        }
    }

    @objc private func closeDiagnosticsSheet() {
        guard let sheet = activeDiagnosticsSheet else { return }
        activeDiagTasks.forEach { $0.cancel() }
        activeDiagTasks.removeAll()
        window.endSheet(sheet)
        activeDiagnosticsSheet = nil
    }

    // MARK: - Search & Map Share Link Resolution

    private func submitSearch() {
        guard !busy else { return }
        switch LocationUILogic.classifySearchQuery(searchField.stringValue) {
        case .empty:
            return
        case .mapLink(let result):
            handleMapShareLink(result)
        case .localCoordinate(let lat, let lon):
            cancelSearch()
            hideResults()
            applySelectionToUI(LocationPoint(lat: lat, lon: lon, name: "坐标选点"), moveMap: true, fly: true, persist: true)
        case .outOfRangeCoordinate:
            cancelSearch()
            hideResults()
            showToast("坐标超出范围")
        case .malformedCoordinate:
            cancelSearch()
            hideResults()
            showToast("请输入一组有效的纬度和经度")
        case .placeName(let query):
            showResultsMessage("正在搜索地点…")
            performPlaceSearch(query)
        }
    }

    private func handleMapShareLink(_ result: ShareLinkParseResult) {
        cancelSearch()
        switch result {
        case .parsed(let point, let converted, let source):
            hideResults()
            applySelectionToUI(point, moveMap: true, fly: true, persist: true)
            searchField.stringValue = point.name
            updateSearchAccessoryVisibility()
            showToast(converted ? "已解析\(source)链接（已自动转为 WGS-84）" : "已解析\(source)链接")
        case .needsRedirectResolution(let url, let fallbackName):
            showResultsMessage("正在解析高德分享链接…")
            resolveAmapShortLink(url, fallbackName: fallbackName)
        case .unsupportedLink:
            showResultsMessage("暂不支持解析该链接。请粘贴高德地图、Apple 地图或 Google 地图分享链接，或直接搜索地名。")
        }
    }

    private func resolveAmapShortLink(_ url: URL, fallbackName: String?) {
        let id = searchID
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.amap.com/", forHTTPHeaderField: "Referer")

        let task = linkSession.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self, id == self.searchID else { return }
                self.activeLinkTask = nil
                guard error == nil, let finalURL = response?.url else {
                    self.showResultsMessage("暂时无法打开高德短链接，请检查网络，或直接在这里搜索地名。")
                    return
                }
                let html = data.flatMap { d -> String? in
                    let slice = d.prefix(250_000)
                    return String(data: slice, encoding: .utf8)
                }
                if case .parsed(let point, let converted, let source) = MapShareLinkParser.parseResolvedAmap(
                    finalURL: finalURL,
                    htmlBody: html,
                    fallbackName: fallbackName
                ) {
                    self.hideResults()
                    self.applySelectionToUI(point, moveMap: true, fly: true, persist: true)
                    self.searchField.stringValue = point.name
                    self.updateSearchAccessoryVisibility()
                    self.showToast(converted ? "已解析\(source)链接（已自动转为 WGS-84）" : "已解析\(source)链接")
                } else if let fallbackName, !fallbackName.isEmpty {
                    // Fallback: if the short link only carried a POI ID without coordinates, search the extracted place name automatically!
                    self.showResultsMessage("该短链接未直接包含坐标，正在自动搜索「\(fallbackName)」…")
                    self.performPlaceSearch(fallbackName)
                } else {
                    self.showResultsMessage("该高德链接未直接包含坐标。你可以直接在这里搜索该地点名称，或在高德网页版复制带坐标的链接。")
                }
            }
        }
        activeLinkTask = task
        task.resume()
    }

    private func performPlaceSearch(_ query: String) {
        switch currentSearchEngine {
        case .appleMaps:
            performAppleMapsSearch(query)
        case .nominatim:
            performNominatimSearch(query)
        }
    }

    private func performNominatimSearch(_ query: String) {
        activeLocalSearch?.cancel()
        activeLocalSearch = nil
        activeSearchTask?.cancel()
        searchID += 1
        let id = searchID
        let cacheKey = "\(MapSearchEngine.nominatim.rawValue):\(query.lowercased())"
        searchCache = searchCache.filter { Date().timeIntervalSince($0.value.date) < 86400 }
        if let hit = searchCache[cacheKey] {
            showSearchResults(hit.items)
            return
        }

        var comps = URLComponents(string: "https://nominatim.openstreetmap.org/search")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "format", value: "jsonv2"),
            URLQueryItem(name: "limit", value: "6"),
            URLQueryItem(name: "accept-language", value: "zh-CN,zh,en"),
        ]
        guard let url = comps.url else {
            showSearchResults([], error: "无法构造搜索请求，请重试。")
            return
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue(appAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let task = searchSession.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self, id == self.searchID else { return }
                self.activeSearchTask = nil
                guard error == nil,
                      let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let data else {
                    self.showSearchResults([], error: "无法连接 OpenStreetMap 搜索服务，请检查网络或切换为 Apple 地图搜索。")
                    return
                }
                let items = NominatimSearchParser.parse(data: data, fallbackQuery: query)
                if self.searchCache.count >= 50, let oldest = self.searchCache.min(by: { $0.value.date < $1.value.date }) {
                    self.searchCache.removeValue(forKey: oldest.key)
                }
                self.searchCache[cacheKey] = (Date(), items)
                self.showSearchResults(items)
            }
        }
        activeSearchTask = task
        task.resume()
    }

    private func performAppleMapsSearch(_ query: String) {
        activeLocalSearch?.cancel()
        activeSearchTask?.cancel()
        activeSearchTask = nil
        searchID += 1
        let id = searchID
        let cacheKey = "\(MapSearchEngine.appleMaps.rawValue):\(query.lowercased())"
        searchCache = searchCache.filter { Date().timeIntervalSince($0.value.date) < 86400 }
        if let hit = searchCache[cacheKey] {
            showSearchResults(hit.items)
            return
        }

        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        let search = MKLocalSearch(request: request)
        activeLocalSearch = search
        search.start { [weak self] response, error in
            DispatchQueue.main.async {
                guard let self, id == self.searchID else { return }
                self.activeLocalSearch = nil
                guard error == nil, let mapItems = response?.mapItems else {
                    self.showSearchResults([], error: "暂时无法搜索，请检查网络、直接点击地图选点或粘贴高德链接。")
                    return
                }
                let items: [SearchResultItem] = mapItems.prefix(6).compactMap { item in
                    let coord: CLLocationCoordinate2D
                    let detail: String
                    if #available(macOS 26.0, *) {
                        coord = item.location.coordinate
                        detail = item.address?.shortAddress ?? item.address?.fullAddress ?? ""
                    } else {
                        coord = item.placemark.coordinate
                        var parts: [String] = []
                        for text in [
                            item.placemark.country,
                            item.placemark.administrativeArea,
                            item.placemark.locality,
                            item.placemark.subLocality,
                            item.placemark.thoroughfare,
                        ].compactMap({ $0 }) where !text.isEmpty && !parts.contains(text) {
                            parts.append(text)
                        }
                        detail = parts.joined(separator: " · ")
                    }
                    guard LocationUILogic.isValidCoordinate(lat: coord.latitude, lon: coord.longitude) else { return nil }
                    let name = String((item.name ?? query).prefix(160))
                    return SearchResultItem(name: name, detail: detail, lat: coord.latitude, lon: coord.longitude)
                }
                if self.searchCache.count >= 50, let oldest = self.searchCache.min(by: { $0.value.date < $1.value.date }) {
                    self.searchCache.removeValue(forKey: oldest.key)
                }
                self.searchCache[cacheKey] = (Date(), items)
                self.showSearchResults(items)
            }
        }
    }

    // MARK: - History Clear & Privileged Authorization

    private func confirmClearHistory() {
        let alert = NSAlert()
        alert.messageText = "清除本机记录？"
        alert.informativeText = "这会清除选点、常用收藏与位置记录、地图图钉标记、上次操作和本次搜索缓存。系统定位和用于恢复的备份不受影响。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清除记录")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn, let self else { return }
            self.cancelSearch()
            self.searchCache.removeAll()
            self.tileURLCache.removeAllCachedResponses()
            self.savedPlaces.removeAll()
            for key in ["selection", "recents", "savedPlaces", "lastOperation", "searchCache"] {
                self.defaults.removeObject(forKey: key)
            }
            if self.recentsExpanded { self.toggleRecents() }
            self.renderSavedPlacesUI()
            self.searchField.stringValue = ""
            self.updateSearchAccessoryVisibility()
            self.hideResults()
            self.setRestartRecommended(false)
            self.applySelectionToUI(.defaultApplePark, moveMap: true, fly: false, persist: false, resetStatus: false)
            self.setStatus(StatusMessage(title: "本机记录已清除", detail: "此次没有更改系统定位。", tone: .neutral))
        }
    }

    private func resolveCountryForApply(
        point: LocationPoint,
        timeout: TimeInterval = 2.5,
        completion: @escaping (String?) -> Void
    ) {
        let lock = NSLock()
        var finished = false
        let geocoder = CLGeocoder()
        let finish: (String?) -> Void = { iso in
            lock.lock()
            if finished {
                lock.unlock()
                return
            }
            finished = true
            lock.unlock()
            DispatchQueue.main.async {
                completion(iso)
            }
        }

        let loc = CLLocation(latitude: point.lat, longitude: point.lon)
        geocoder.reverseGeocodeLocation(loc) { placemarks, _ in
            let iso = placemarks?.first?.isoCountryCode?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            finish((iso?.count == 2) ? iso : nil)
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
            geocoder.cancelGeocode()
            finish(nil)
        }
    }

    private func authorize(_ action: String, point: LocationPoint) {
        if action == "restore" {
            presentActionConfirmation(
                action: "restore",
                point: point,
                countryAction: .restore,
                countryRestoreReason: nil,
                probes: nil
            )
            return
        }

        if !syncCountryCodeBeta {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let locked = RegionDiagnosticsReader.readLocalSnapshot(pepGcc: nil).countrydLocked
                DispatchQueue.main.async {
                    guard let self else { return }
                    let reason = locked ? "已关闭海外地区同步：本次将解锁并还原先前锁定的国家码缓存" : nil
                    self.presentActionConfirmation(
                        action: "apply",
                        point: point,
                        countryAction: .restore,
                        countryRestoreReason: reason,
                        probes: nil
                    )
                }
            }
            return
        }

        if !defaults.bool(forKey: "acknowledgedCountrySyncBetaNotice") {
            let notice = NSAlert()
            notice.messageText = "首次使用「海外地区同步（Beta）」说明"
            notice.informativeText = """
            开启后，除了修改系统 GPS 定位，还会备份并锁定系统国家码缓存（/private/var/db/com.apple.countryd/countryCodeCache.plist）并清理 GeoServices 旧缓存，以解决苹果地图出现高德标、Apple News 不可用的问题。

            • 点击「恢复定位」可随时一键解锁并还原原始备份
            • 进行 macOS 大版本更新前，建议先点「恢复定位」解除锁定
            """
            notice.addButton(withTitle: "了解并继续同步")
            notice.addButton(withTitle: "改为仅修改 GPS")
            notice.addButton(withTitle: "取消")
            notice.beginSheetModal(for: window) { [weak self] response in
                guard let self else { return }
                switch response {
                case .alertFirstButtonReturn:
                    self.defaults.set(true, forKey: "acknowledgedCountrySyncBetaNotice")
                    self.authorizeApplyWithCountrySync(point: point)
                case .alertSecondButtonReturn:
                    self.syncCountryCodeBeta = false
                    self.defaults.set(false, forKey: "syncCountryCodeBetaV2")
                    self.defaults.set(false, forKey: "syncCountryCodeBeta")
                    self.refreshCountrySyncUI()
                    self.authorize("apply", point: point)
                default:
                    self.setStatus(StatusMessage(title: "已取消", detail: "此次没有更改系统定位设置。", tone: .neutral))
                }
            }
            return
        }

        authorizeApplyWithCountrySync(point: point)
    }

    private func authorizeApplyWithCountrySync(point: LocationPoint) {
        if countryCodePreference == CountryCodePreset.autoCode && resolvedGeocodedISO == nil {
            setBusy(true)
            setStatus(StatusMessage(title: "正在识别坐标所属国家…", detail: "正在通过逆地理编码确认目标国家码，最多等待 2.5 秒。", tone: .busy))
            resolveCountryForApply(point: point, timeout: 2.5) { [weak self] iso in
                guard let self else { return }
                self.setBusy(false)
                if let iso {
                    self.resolvedGeocodedISO = iso
                    self.refreshCountrySyncUI()
                }
                let decision = CoordinateCountryResolver.evaluateSyncTarget(
                    preference: self.countryCodePreference,
                    geocodedISO: self.resolvedGeocodedISO,
                    lat: point.lat,
                    lon: point.lon
                )
                self.continueApply(point: point, decision: decision)
            }
            return
        }

        let decision = CoordinateCountryResolver.evaluateSyncTarget(
            preference: countryCodePreference,
            geocodedISO: resolvedGeocodedISO,
            lat: point.lat,
            lon: point.lon
        )
        continueApply(point: point, decision: decision)
    }

    private func continueApply(point: LocationPoint, decision: CoordinateCountryResolver.SyncTargetDecision) {
        switch decision {
        case .sync(let targetCC):
            runPreflightAndConfirm(point: point, targetCC: targetCC)
        case .skipMainlandChina:
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let locked = RegionDiagnosticsReader.readLocalSnapshot(pepGcc: nil).countrydLocked
                DispatchQueue.main.async {
                    guard let self else { return }
                    let reason = locked
                        ? "目标位于中国大陆：本次仅修改 GPS，并自动解锁还原先前锁定的海外国家码缓存"
                        : "目标位于中国大陆：本次仅修改 GPS 定位，不锁定国家码"
                    self.presentActionConfirmation(
                        action: "apply",
                        point: point,
                        countryAction: .restore,
                        countryRestoreReason: reason,
                        probes: nil
                    )
                }
            }
        case .unknown:
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "无法自动识别该坐标所属国家"
            alert.informativeText = "当前网络未返回逆地理结果，且该坐标不在内置国家边界内。你可以先仅修改 GPS（保持现有国家码设置不变），或在顶部「国家码」下拉框中手动选择后再应用。"
            alert.addButton(withTitle: "仅修改 GPS（保持原国家码）")
            alert.addButton(withTitle: "按 US（美国）同步")
            alert.addButton(withTitle: "取消")
            alert.beginSheetModal(for: window) { [weak self] response in
                guard let self else { return }
                switch response {
                case .alertFirstButtonReturn:
                    self.presentActionConfirmation(
                        action: "apply",
                        point: point,
                        countryAction: .keep,
                        countryRestoreReason: nil,
                        probes: nil
                    )
                case .alertSecondButtonReturn:
                    self.runPreflightAndConfirm(point: point, targetCC: "US")
                default:
                    self.setStatus(StatusMessage(title: "已取消", detail: "可在左侧下拉框手动选择目标国家后再应用。", tone: .neutral))
                }
            }
        }
    }

    private func runPreflightAndConfirm(point: LocationPoint, targetCC: String) {
        setBusy(true)
        setStatus(StatusMessage(title: "正在预检网络与代理环境…", detail: "核对 Apple 出口、国际地图连通性与代理模式，防止地图变黑格。", tone: .busy))
        runNetworkProbes(timeout: 5.0) { [weak self] probes, _ in
            guard let self else { return }
            self.setBusy(false)
            switch RegionDiagnosticsReader.assessPreflight(targetCountry: targetCC, probes: probes) {
            case .safe:
                self.presentActionConfirmation(
                    action: "apply",
                    point: point,
                    countryAction: .apply(targetCC),
                    countryRestoreReason: nil,
                    probes: probes
                )
            case .risky(let reasons):
                self.presentPreflightWarning(point: point, targetCountry: targetCC, reasons: reasons, probes: probes)
            }
        }
    }

    private func presentPreflightWarning(
        point: LocationPoint,
        targetCountry: String,
        reasons: [String],
        probes: NetworkProbeResults
    ) {
        lastPreflightWarnings = reasons
        lastPreflightProbes = probes
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "当前网络环境可能导致苹果地图黑格或 Siri 不可用"
        let bulletText = reasons.map { "• \($0)" }.joined(separator: "\n")
        alert.informativeText = """
        \(bulletText)

        建议先在代理软件开启 TUN / 增强模式并接管 *.ls.apple.com。为避免地图加载不出，你可以先仅修改 GPS 定位（不改动现有国家码状态）、打开环境诊断，或复制 AI 排障提示词交给本机 AI Agent 帮你自动修好代理配置。
        """
        let aiBtn = NSButton(
            title: "复制 AI 排障提示词（发给本机 AI Agent 自动修代理）",
            target: self,
            action: #selector(copyPreflightAIPromptClicked(_:))
        )
        if let img = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil) {
            img.isTemplate = true
            aiBtn.image = img
            aiBtn.imagePosition = .imageLeading
        }
        aiBtn.bezelStyle = .rounded
        aiBtn.controlSize = .small
        aiBtn.font = .systemFont(ofSize: 11.5, weight: .medium)
        aiBtn.sizeToFit()
        alert.accessoryView = aiBtn
        alert.addButton(withTitle: "仅修改 GPS 定位（安全）")
        alert.addButton(withTitle: "打开环境诊断与规则")
        alert.addButton(withTitle: "仍要同步国家码（\(targetCountry)）")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                self.presentActionConfirmation(
                    action: "apply",
                    point: point,
                    countryAction: .keep,
                    countryRestoreReason: nil,
                    probes: probes
                )
            case .alertSecondButtonReturn:
                self.setStatus(StatusMessage(title: "已暂停应用", detail: "请先在「环境诊断与修复」中核对代理规则与 TUN 模式。", tone: .neutral))
                self.openDiagnosticsClicked()
            default:
                self.presentActionConfirmation(
                    action: "apply",
                    point: point,
                    countryAction: .apply(targetCountry),
                    countryRestoreReason: nil,
                    probes: probes
                )
            }
        }
    }

    private func presentActionConfirmation(
        action: String,
        point: LocationPoint,
        countryAction: PrivilegedAction.CountryAction,
        countryRestoreReason: String?,
        probes: NetworkProbeResults?
    ) {
        let alert = NSAlert()
        alert.messageText = action == "apply" ? "应用这个位置？" : "恢复原来的定位与地区设置？"
        var localeCheckbox: NSButton?
        let applyingCountryCode: String?
        if case .apply(let cc) = countryAction {
            applyingCountryCode = cc
        } else {
            applyingCountryCode = nil
        }

        if action == "apply" {
            if let cc = applyingCountryCode {
                let probeLine: String
                if let pep = probes?.pepGcc, probes?.mapsTileReachable == true {
                    probeLine = "✓ 网络预检通过（Apple 出口：\(pep) · 国际地图连通）\n"
                } else {
                    probeLine = ""
                }
                alert.informativeText = String(
                    format: "%@\n纬度 %.6f · 经度 %.6f\n海外地区同步（Beta）：%@（备份并锁定 countryd 缓存 + 清理地图缓存）\n%@\n确认后由 macOS 请求管理员授权。完成后请保存工作并重启 Mac。",
                    point.name, point.lat, point.lon, cc, probeLine
                )
                let currentLocale = SystemLocaleSwitcher.currentAppleLocale()
                let currentRegion = RegionDiagnosticsReader.extractRegionCode(from: currentLocale)
                if RegionDiagnosticsReader.newsSupportedRegions.contains(cc),
                   !RegionDiagnosticsReader.newsSupportedRegions.contains(currentRegion) {
                    let cb = NSButton(
                        checkboxWithTitle: "同时将系统地区改为 \(cc)（保留中文界面，解锁 Apple News；恢复时自动还原）",
                        target: nil,
                        action: nil
                    )
                    cb.state = .on
                    cb.font = .systemFont(ofSize: 11.5)
                    cb.sizeToFit()
                    alert.accessoryView = cb
                    localeCheckbox = cb
                }
            } else {
                let note = countryRestoreReason ?? "仅修改系统 GPS 定位，保持当前国家码状态不变"
                alert.informativeText = String(
                    format: "%@\n纬度 %.6f · 经度 %.6f\n（%@）\n\n确认后由 macOS 请求管理员授权。完成后请保存工作并重启 Mac。",
                    point.name, point.lat, point.lon, note
                )
            }
        } else {
            let localeNote = SystemLocaleSwitcher.hasBackup(defaults: defaults) ? "与系统地区（AppleLocale）" : ""
            alert.informativeText = "将还原首次应用前备份的系统定位配置、国家码缓存\(localeNote)，解除锁定并清理地图缓存。完成后请重启 Mac。"
        }

        alert.addButton(withTitle: action == "apply" ? "应用位置" : "恢复设置")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            guard response == .alertFirstButtonReturn else {
                self.setStatus(StatusMessage(title: "已取消", detail: "此次没有更改系统定位设置。", tone: .neutral))
                return
            }
            let shouldSwitchLocale = (action == "apply") && (localeCheckbox?.state == .on) && (applyingCountryCode != nil)
            self.setBusy(true)
            self.setStatus(StatusMessage(
                title: applyingCountryCode != nil ? "正在更改定位与海外地区…" : "正在更改定位…",
                detail: "请完成系统授权。",
                tone: .busy
            ))
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let (status, text) = try PrivilegedAction.run(
                        action,
                        lat: point.lat,
                        lon: point.lon,
                        countryAction: countryAction
                    )
                    DispatchQueue.main.async {
                        if status != 0 {
                            self.setBusy(false)
                            if text.contains("(-128)") {
                                self.setStatus(StatusMessage(title: "已取消", detail: "此次没有更改系统定位设置。", tone: .neutral))
                                return
                            }
                            let cleaned = LocationUILogic.cleanPrivilegedError(text)
                            var detailText = cleaned.isEmpty ? "操作失败，请重试。" : cleaned
                            if action == "restore",
                               let restoredLocale = SystemLocaleSwitcher.restoreIfBackedUp(defaults: self.defaults) {
                                detailText += "\n（已独立将系统地区还原为 \(restoredLocale)）"
                            }
                            self.setStatus(StatusMessage(
                                title: "操作未完成",
                                detail: detailText,
                                tone: .error
                            ))
                            self.refreshDiagnosticsButtonBadge()
                            return
                        }
                        guard let outcome = HelperResponseParser.parse(text) else {
                            self.setBusy(false)
                            let cleaned = LocationUILogic.cleanPrivilegedError(text)
                            var detailText = "未收到完整成功结果，请检查后重试。\n" + cleaned
                            if action == "restore",
                               let restoredLocale = SystemLocaleSwitcher.restoreIfBackedUp(defaults: self.defaults) {
                                detailText += "\n（已独立将系统地区还原为 \(restoredLocale)）"
                            }
                            self.setStatus(StatusMessage(
                                title: "操作未完成",
                                detail: detailText,
                                tone: .error
                            ))
                            self.refreshDiagnosticsButtonBadge()
                            return
                        }

                        if outcome.baseAction == "applied" {
                            self.savedPlaces = LocationUILogic.mergeSavedPlace(self.savedPlaces, inserting: point)
                            self.persistSavedPlaces()
                            self.renderSavedPlacesUI()
                        }

                        var restoredLocaleText: String?
                        if action == "restore" {
                            restoredLocaleText = SystemLocaleSwitcher.restoreIfBackedUp(defaults: self.defaults)
                        }
                        let restoredLocaleNote = restoredLocaleText.map { "，系统地区已还原为 \($0)" } ?? ""

                        if outcome.baseAction == "nothing" {
                            self.defaults.removeObject(forKey: "lastOperation")
                            switch outcome.country {
                            case .restored:
                                self.setStatus(StatusMessage(title: "正在清理地图缓存并刷新地理服务…", detail: "即将完成恢复。", tone: .busy))
                                self.clearGeoServicesCacheAsync(terminateMaps: true) { removed, _, _ in
                                    self.setBusy(false)
                                    let cacheNote = removed > 0 ? "，已清理 \(removed) 项地图缓存" : ""
                                    self.setRestartRecommended(true)
                                    self.setStatus(StatusMessage(
                                        title: "国家码已解锁还原 · 请重启",
                                        detail: "未发现定位备份，但已解锁并还原 countryd 国家码缓存\(restoredLocaleNote)\(cacheNote)。请重启 Mac 生效。",
                                        tone: .success
                                    ))
                                    self.refreshDiagnosticsButtonBadge()
                                }
                                return
                            case .error(let msg):
                                self.setBusy(false)
                                self.setRestartRecommended(restoredLocaleText != nil)
                                self.setStatus(StatusMessage(
                                    title: "国家码恢复失败",
                                    detail: "未发现定位备份，且国家码缓存还原失败：\(msg)\(restoredLocaleNote)",
                                    tone: .error
                                ))
                                self.refreshDiagnosticsButtonBadge()
                                return
                            default:
                                self.setBusy(false)
                                if let restoredLocaleText {
                                    self.setRestartRecommended(true)
                                    self.setStatus(StatusMessage(
                                        title: "系统地区已还原 · 请重启",
                                        detail: "未发现定位备份，但已将系统地区还原为 \(restoredLocaleText)。请重启 Mac 生效。",
                                        tone: .success
                                    ))
                                } else {
                                    self.setRestartRecommended(false)
                                    self.setStatus(StatusMessage(
                                        title: "没有可恢复的备份",
                                        detail: "未发现本工具的原始备份，此次未修改定位。",
                                        tone: .neutral
                                    ))
                                }
                                self.refreshDiagnosticsButtonBadge()
                                return
                            }
                        }

                        var switchedLocaleNote = ""
                        if shouldSwitchLocale,
                           outcome.baseAction == "applied",
                           case .applied(let appliedCC) = outcome.country {
                            let switched = SystemLocaleSwitcher.switchRegion(to: appliedCC, defaults: self.defaults)
                            switchedLocaleNote = "，并已将系统地区设为 \(switched.updated)（保留中文）"
                        }

                        if outcome.baseAction == "applied" || outcome.baseAction == "restored" {
                            var last = point.toDictionary()
                            last["action"] = outcome.baseAction
                            last["date"] = ISO8601DateFormatter().string(from: Date())
                            last["osVersion"] = ProcessInfo.processInfo.operatingSystemVersionString
                            self.defaults.set(last, forKey: "lastOperation")
                        }

                        let finishStatus: (String) -> Void = { cacheNote in
                            self.setBusy(false)
                            self.refreshDiagnosticsButtonBadge()

                            if outcome.baseAction == "location_error" {
                                self.setRestartRecommended(outcome.country == .restored || restoredLocaleText != nil)
                                let locMsg = outcome.locationError ?? "定位恢复失败"
                                self.setStatus(StatusMessage(
                                    title: "国家码已解锁还原 · 定位恢复失败",
                                    detail: "已成功解锁并还原 countryd 国家码缓存\(restoredLocaleNote)\(cacheNote)，但定位配置恢复失败：\(locMsg)",
                                    tone: .error
                                ))
                                return
                            }

                            self.setRestartRecommended(true)
                            switch (outcome.baseAction, outcome.country) {
                            case ("applied", .applied(let cc)):
                                self.setStatus(StatusMessage(
                                    title: "定位与海外地区（\(cc)）已写入 · 请重启",
                                    detail: "已备份并锁定 countryd 为 \(cc)\(switchedLocaleNote)\(cacheNote)。请点击下方「立即重启 Mac」，重启后打开本机地图验证（勿以 iPhone 查找 With You 为准）。",
                                    tone: .success
                                ))
                            case ("applied", .restored):
                                self.setStatus(StatusMessage(
                                    title: "定位已写入 · 国家码已还原 · 请重启",
                                    detail: "已还原原 countryd 国家码缓存并解锁\(cacheNote)。请重启 Mac 生效。",
                                    tone: .success
                                ))
                            case ("applied", .skippedMissing):
                                self.setStatus(StatusMessage(
                                    title: "定位已写入 · 跳过国家码 · 请重启",
                                    detail: "系统定位已写入；本机暂未生成 countryCodeCache.plist，已跳过国家码步骤与地区切换\(cacheNote)。请重启 Mac 生效。",
                                    tone: .success
                                ))
                            case ("applied", .error(let msg)):
                                self.setStatus(StatusMessage(
                                    title: "定位已写入 · 国家码处理失败",
                                    detail: "系统定位已写入成功（重启后生效），但国家码缓存操作未完成：\(msg)",
                                    tone: .error
                                ))
                            case ("restored", .restored):
                                self.setStatus(StatusMessage(
                                    title: "定位与地区均已恢复 · 请重启",
                                    detail: "已还原系统定位、原 countryd 缓存（已解锁）\(restoredLocaleNote)\(cacheNote)。请点击下方「立即重启 Mac」生效。",
                                    tone: .success
                                ))
                            case ("restored", .error(let msg)):
                                self.setStatus(StatusMessage(
                                    title: "定位已恢复 · 国家码解锁失败",
                                    detail: "系统定位已恢复\(restoredLocaleNote)\(cacheNote)，但国家码缓存解锁/还原失败：\(msg)",
                                    tone: .error
                                ))
                            default:
                                self.setStatus(StatusMessage(
                                    title: outcome.baseAction == "applied" ? "配置已写入 · 请重启" : "原设置已恢复 · 请重启",
                                    detail: "保存工作后，可点击下方「立即重启 Mac」\(restoredLocaleNote)\(cacheNote)，重启后在本机苹果地图验证。",
                                    tone: .success
                                ))
                            }
                        }

                        let shouldClearGeoCache: Bool
                        switch outcome.country {
                        case .applied, .restored:
                            shouldClearGeoCache = true
                        default:
                            shouldClearGeoCache = (outcome.baseAction == "restored")
                        }
                        if shouldClearGeoCache {
                            self.setStatus(StatusMessage(title: "正在清理地图缓存并刷新地理服务…", detail: "即将完成。", tone: .busy))
                            self.clearGeoServicesCacheAsync(terminateMaps: true) { removed, _, _ in
                                let cacheNote = removed > 0 ? "，已清理 \(removed) 项地图缓存" : ""
                                finishStatus(cacheNote)
                            }
                        } else {
                            finishStatus("")
                        }
                    }
                } catch {
                    DispatchQueue.main.async {
                        self.setBusy(false)
                        var detailText = LocationUILogic.cleanPrivilegedError(error.localizedDescription)
                        if action == "restore",
                           let restoredLocale = SystemLocaleSwitcher.restoreIfBackedUp(defaults: self.defaults) {
                            detailText += "\n（已独立将系统地区还原为 \(restoredLocale)）"
                        }
                        self.setStatus(StatusMessage(title: "操作未完成", detail: detailText, tone: .error))
                        self.refreshDiagnosticsButtonBadge()
                    }
                }
            }
        }
    }
}

private extension NSView {
    func frameIn(_ ancestor: NSView) -> NSRect {
        convert(bounds, to: ancestor)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()

import Foundation
func emptySnapshot() -> Snapshot {
    var data:Snapshot=[:]
    for d in domains { var values:[String:Pref?]=[:]; for k in keys { values[k] = .some(nil) }; data[d]=values }
    return data
}
final class MockPreferences: Preferences {
    var data=emptySnapshot(), failNext=false, persistFailure=false, corruptNext=false
    var writes=0
    func snapshot() throws -> Snapshot { data }
    func replace(_ value:Snapshot) throws {
        writes += 1
        if failNext || persistFailure { failNext=false; data[domains[0]] = value[domains[0]]; throw AppError("injected partial failure") }
        data=value
        if corruptNext { corruptNext=false; data[domains[0]]![keys[0]] = .some(Pref(kind:"float",value:"999")) }
    }
}
final class MockBackups: Backups {
    var files:[String:Snapshot]=[:]
    var failRemoving: String?
    func load(_ name:String) throws -> Snapshot? { if let data=files[name] { try validate(data); return data }; return nil }
    func save(_ data:Snapshot,as name:String) throws { guard files[name]==nil else { throw AppError("exists") }; files[name]=data }
    func remove(_ name:String) throws {
        if name == failRemoving { throw AppError("injected cleanup failure") }
        files.removeValue(forKey:name)
    }
}
var passed=0
func expect(_ condition:Bool,_ message:String) { if !condition { fputs("FAIL: " + message + "\n",stderr); exit(1) } }
func test(_ name:String,_ body:() throws -> Void) {
    do { try body(); passed += 1; print("PASS: " + name) }
    catch { fputs("FAIL: " + name + ": " + error.localizedDescription + "\n",stderr); exit(1) }
}
func expectFailure(_ body:()throws->Void) { do { try body(); expect(false,"expected failure") } catch {} }
func fixtures()->(MockPreferences,MockBackups,LocationEngine){let p=MockPreferences(),b=MockBackups();return(p,b,LocationEngine(p,b))}
test("Apply writes all six values and preserves an original backup") {
    let(p,b,e)=fixtures();expect(try e.apply(lat:31.2,lon:121.5)=="applied","apply result")
    expect(equivalent(p.data,simulated(31.2,121.5)),"six values")
    expect(equivalent(b.files["original.json"]!,emptySnapshot()),"backup");expect(b.files["pending.json"]==nil,"journal cleared")
}
test("Repeated moves retain the initial backup; restore removes simulated keys") {
    let(p,b,e)=fixtures();_=try e.apply(lat:1,lon:2);_=try e.apply(lat:-23.45,lon:67.89)
    expect(equivalent(p.data,simulated(-23.45,67.89)),"updated location")
    expect(equivalent(b.files["original.json"]!,emptySnapshot()),"original retained")
    expect(try e.restore()=="restored","restore result");expect(equivalent(p.data,emptySnapshot()),"restored original");expect(b.files.isEmpty,"backup cleaned")
}
test("Invalid and nonfinite coordinates do not write or back up") {
    let(p,b,e)=fixtures();for coords in [(91.0,0.0),(0.0,181.0),(Double.nan,0.0),(0.0,Double.infinity)] {expectFailure{_=try e.apply(lat:coords.0,lon:coords.1)}}
    expect(p.writes==0 && b.files.isEmpty,"no effects")
}
test("Unmanaged simulated settings are never overwritten") {
    let(p,b,e)=fixtures();p.data=simulated(4,5);expectFailure{_=try e.apply(lat:1,lon:2)};expect(p.writes==0 && b.files.isEmpty,"unknown config protected")
}
test("Partial update failure rolls back to the previous selected point") {
    let(p,b,e)=fixtures();_=try e.apply(lat:1,lon:2);p.failNext=true
    expectFailure{_=try e.apply(lat:3,lon:4)};expect(equivalent(p.data,simulated(1,2)),"rolled back previous point");expect(b.files["pending.json"]==nil,"journal cleared");expect(b.files["original.json"] != nil,"original retained")
}
test("First apply failure restores original and retains recoverable backup") {
    let(p,b,e)=fixtures();p.failNext=true;expectFailure{_=try e.apply(lat:3,lon:4)}
    expect(equivalent(p.data,emptySnapshot()),"first rollback");expect(b.files["original.json"] != nil,"backup retained")
}
test("Verification mismatch triggers rollback") {
    let(p,_,e)=fixtures();p.corruptNext=true;expectFailure{_=try e.apply(lat:3,lon:4)};expect(equivalent(p.data,emptySnapshot()),"rollback verification")
}
test("Interrupted write recovers before the next apply") {
    let(p,b,e)=fixtures();b.files["original.json"]=emptySnapshot();b.files["pending.json"]=simulated(1,2);p.data=simulated(8,9)
    _=try e.apply(lat:4,lon:5);expect(equivalent(p.data,simulated(4,5)),"recovered then applied");expect(p.writes==2,"recovery wrote first")
}
test("Legacy restore after an interrupted move never replays stale coordinates") {
    let (p,b,e)=fixtures()
    b.files["pending.json"]=simulated(1,2)
    expect(try e.restore()=="nothing","old script already restored the configuration")
    expect(p.writes==0 && b.files.isEmpty,"only the stale journal is removed")
}
test("A new move after legacy restore backs up the clean state") {
    let (p,b,e)=fixtures()
    b.files["pending.json"]=simulated(1,2)
    _=try e.apply(lat:3,lon:4)
    expect(p.writes==1 && equivalent(p.data,simulated(3,4)),"apply only the requested point")
    expect(try e.restore()=="restored" && equivalent(p.data,emptySnapshot()),"new original is clean")
}
test("An orphan journal with existing simulation settings blocks both operations") {
    let (p,b,e)=fixtures()
    b.files["pending.json"]=simulated(1,2);p.data=simulated(8,9)
    expectFailure { _=try e.restore() }; expectFailure { _=try e.apply(lat:3,lon:4) }
    expect(p.writes==0 && equivalent(p.data,simulated(8,9)),"unknown configuration unchanged")
    expect(b.files.count==1 && equivalent(b.files["pending.json"]!,simulated(1,2)),"journal retained for diagnosis")
}
test("A malformed original never authorizes replay of a pending move") {
    let (p,b,e)=fixtures()
    b.files["original.json"]=["unexpected":[:]];b.files["pending.json"]=simulated(1,2)
    expectFailure { _=try e.restore() };expectFailure { _=try e.apply(lat:3,lon:4) }
    expect(p.writes==0 && b.files.count==2,"both files preserved")
}
test("Restore writes the original directly and can retry a failed journal cleanup") {
    let (p,b,e)=fixtures()
    p.data=simulated(8,9);b.files["original.json"]=emptySnapshot();b.files["pending.json"]=simulated(1,2)
    b.failRemoving="pending.json";expectFailure { _=try e.restore() }
    expect(p.writes==1 && equivalent(p.data,emptySnapshot()),"no intermediate simulated location")
    expect(b.files.count==2,"original is not removed before journal cleanup")
    b.failRemoving=nil;expect(try e.restore()=="restored" && b.files.isEmpty,"retry succeeds")
}
test("Failed rollback retains its journal for recovery") {
    let(p,b,e)=fixtures();p.persistFailure=true;expectFailure{_=try e.apply(lat:3,lon:4)};expect(b.files["pending.json"] != nil,"journal retained")
    p.persistFailure=false;_=try e.restore();expect(equivalent(p.data,emptySnapshot()),"recovered original");expect(b.files.isEmpty,"clean")
}
test("Failed restore keeps original backup for retry") {
    let(p,b,e)=fixtures();_=try e.apply(lat:1,lon:2);p.failNext=true;expectFailure{_=try e.restore()};expect(b.files["original.json"] != nil,"original retained")
    _=try e.restore();expect(equivalent(p.data,emptySnapshot()),"retry succeeded")
}
test("Restore without a backup is a no-op") {let(p,_,e)=fixtures();expect(try e.restore()=="nothing","no backup result");expect(p.writes==0,"no writes")}
test("Python JSON null backup round-trips; malformed domain rejected") {
    let data=try JSONEncoder().encode(emptySnapshot());let parsed=try JSONDecoder().decode(Snapshot.self,from:data)
    expect(equivalent(parsed,emptySnapshot()),"null keys retained")
    let(_,b,e)=fixtures();b.files["original.json"]=["unexpected":[:]];expectFailure{_=try e.apply(lat:1,lon:2)}
}
test("Float formatting differences are accepted during restoration") {var a=simulated(1,2);a[domains[0]]![keys[0]] = .some(Pref(kind:"float",value:"1.000000"));expect(equivalent(a,simulated(1,2)),"float equality")}

final class MockRawBackups: RawBackups {
    var files: [String: Data] = [:]
    func loadRaw(_ name: String) throws -> Data? { files[name] }
    func saveRaw(_ data: Data, as name: String) throws {
        guard files[name] == nil else { throw AppError("exists") }
        files[name] = data
    }
    func removeRaw(_ name: String) throws { files.removeValue(forKey: name) }
}

final class MockCountryStore: CountryCacheStore {
    var present = true
    var locked = false
    var bytes: Data
    var writes = 0
    init(_ bytes: Data) { self.bytes = bytes }
    func exists() -> Bool { present }
    func isLocked() -> Bool { locked }
    func readBytes() throws -> Data { bytes }
    func writeBytes(_ data: Data, lock: Bool) throws {
        writes += 1
        bytes = data
        locked = lock
    }
}

final class TestEstimate: NSObject, NSCoding {
    let code: String
    let priority: Int
    let date: Date
    init(_ code: String, priority: Int, date: Date = Date(timeIntervalSinceReferenceDate: 1000)) {
        self.code = code; self.priority = priority; self.date = date
    }
    func encode(with coder: NSCoder) {
        coder.encode(code, forKey: "CountryCode")
        coder.encode(priority, forKey: "Priority")
        coder.encode(date, forKey: "Timestamp")
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class TestCountryCacheArchive: NSObject, NSCoding {
    let combined: [TestEstimate]
    let wifi: [TestEstimate]
    let geoIP: [TestEstimate]
    init(combined: [TestEstimate], wifi: [TestEstimate], geoIP: [TestEstimate]) {
        self.combined = combined; self.wifi = wifi; self.geoIP = geoIP
    }
    func encode(with coder: NSCoder) {
        coder.encode(combined, forKey: "CombinedEstimate")
        coder.encode(wifi, forKey: "LocalCountryEstimatesWiFiAPs")
        coder.encode(geoIP, forKey: "LocalCountryEstimatesGeoIP")
    }
    required init?(coder: NSCoder) { fatalError() }
}

func sampleCountryCacheData() -> Data {
    let archiver = NSKeyedArchiver(requiringSecureCoding: false)
    let root = TestCountryCacheArchive(
        combined: [TestEstimate("CN", priority: 1)],
        wifi: [TestEstimate("CN", priority: 1)],
        geoIP: [TestEstimate("US", priority: 5)]
    )
    archiver.encode(root, forKey: NSKeyedArchiveRootObjectKey)
    archiver.finishEncoding()
    return archiver.encodedData
}

test("CountryCodePatcher inspects and patches real binary NSKeyedArchiver countryd plists") {
    let original = sampleCountryCacheData()
    let inspected = CountryCodePatcher.inspect(data: original)
    expect(inspected != nil, "inspect succeeds")
    expect(inspected?.combined == ["CN"] && inspected?.wifi == ["CN"] && inspected?.geoIP == ["US"], "original breakdown accurate")

    let (patchedUS, replacedCount) = try CountryCodePatcher.patch(data: original, to: "us")
    expect(replacedCount >= 2, "replaced both CN and US UIDs")
    let afterUS = CountryCodePatcher.inspect(data: patchedUS)
    expect(afterUS?.combined == ["US"] && afterUS?.wifi == ["US"] && afterUS?.geoIP == ["US"], "all estimates patched to US")
    // Verify NSDate timestamps were refreshed to current time
    if let plist = try PropertyListSerialization.propertyList(from: patchedUS, options: [], format: nil) as? [String: Any],
       let objs = plist["$objects"] as? [Any] {
        let times = objs.compactMap { ($0 as? [String: Any])?["NS.time"] as? Double }
        expect(!times.isEmpty && times.allSatisfy { $0 > 500_000_000 }, "NSDate timestamps refreshed")
    } else {
        expect(false, "patched plist should decode")
    }

    let (patchedJP, _) = try CountryCodePatcher.patch(data: patchedUS, to: "JP")
    let afterJP = CountryCodePatcher.inspect(data: patchedJP)
    expect(afterJP?.combined == ["JP"] && afterJP?.wifi == ["JP"] && afterJP?.geoIP == ["JP"], "re-patching works cleanly")

    for bad in ["", "U", "USA", "12", "U1", "cn!"] {
        expectFailure { _ = try CountryCodePatcher.patch(data: original, to: bad) }
    }
}

test("CountryCacheEngine preserves original backup across repeated applies and restores byte-identically") {
    let original = sampleCountryCacheData()
    let store = MockCountryStore(original)
    let backups = MockRawBackups()
    let engine = CountryCacheEngine(store, backups)

    expect(try engine.apply(countryCode: "US") == "country_applied:US", "first apply US")
    expect(store.locked && backups.files[CountryCacheEngine.backupName] == original, "locked and original backed up")
    expect(CountryCodePatcher.inspect(data: store.bytes)?.combined == ["US"], "store updated to US")

    expect(try engine.apply(countryCode: "JP") == "country_applied:JP", "second apply JP")
    expect(store.locked && backups.files[CountryCacheEngine.backupName] == original, "original backup preserved across repeated moves")
    expect(CountryCodePatcher.inspect(data: store.bytes)?.combined == ["JP"], "store updated to JP")

    expect(try engine.restore() == "country_restored", "restore succeeds")
    expect(!store.locked && store.bytes == original && backups.files.isEmpty, "unlocked, byte-identical original restored, backup removed")
    expect(try engine.restore() == "country_nothing", "second restore is no-op")
}

test("CountryCacheEngine protects unmanaged locked files and skips cleanly when file is absent") {
    let original = sampleCountryCacheData()
    let lockedStore = MockCountryStore(original)
    lockedStore.locked = true
    let backups = MockRawBackups()
    let lockedEngine = CountryCacheEngine(lockedStore, backups)
    expectFailure { _ = try lockedEngine.apply(countryCode: "US") }
    expect(lockedStore.writes == 0 && backups.files.isEmpty, "unmanaged locked file untouched")

    let missingStore = MockCountryStore(original)
    missingStore.present = false
    let missingEngine = CountryCacheEngine(missingStore, MockRawBackups())
    expect(try missingEngine.apply(countryCode: "US") == "country_skipped_missing", "missing cache skipped cleanly")
    expect(missingStore.writes == 0, "no writes when missing")
}

print(String(passed) + " tests passed. No system preferences were accessed.")

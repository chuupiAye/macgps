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
test("Float32 defaults rounding tolerance and boolean equivalence work in equivalent()") {
    let a = simulated(37.335556, -122.009167)
    var b = simulated(37.33556, -122.0092)
    expect(equivalent(a, b), "defaults 7-sig-fig float32 rounding accepted")
    b[domains[0]]![keys[0]] = .some(Pref(kind: "float", value: "37.34"))
    expect(!equivalent(a, b), "real coordinate drift rejected")
    var boolA = emptySnapshot(), boolB = emptySnapshot()
    boolA[domains[0]]![keys[0]] = .some(Pref(kind: "boolean", value: "1"))
    boolB[domains[0]]![keys[0]] = .some(Pref(kind: "boolean", value: "true"))
    expect(equivalent(boolA, boolB), "boolean 1 == true")
}
test("Backup validation rejects NaN, Infinity, malformed numbers, and NUL strings") {
    for bad in [Pref(kind: "float", value: "nan"), Pref(kind: "float", value: "inf"), Pref(kind: "float", value: "abc"), Pref(kind: "integer", value: "1.5"), Pref(kind: "boolean", value: "maybe"), Pref(kind: "string", value: "a\0b")] {
        var snap = emptySnapshot()
        snap[domains[0]]![keys[0]] = .some(bad)
        expectFailure { try validate(snap) }
        expect(!equivalent(snap, snap), "invalid snapshot never equivalent: \(bad)")
    }
}
test("Negative zero is normalized and backup filenames reject traversal") {
    let z = simulated(-0.0, -0.0)
    expect(z[domains[0]]![keys[0]]??.value == "0.0" && z[domains[0]]![keys[1]]??.value == "0.0", "negative zero normalized")
    expect(isValidBackupFilename("original.json") && isValidBackupFilename("pending.json"), "valid backup names")
    for bad in ["", ".", "..", "../original.json", "a/b", "x\0y"] {
        expect(!isValidBackupFilename(bad), "traversal/invalid backup name rejected: \(bad)")
    }
}
print(String(passed) + " tests passed. No system preferences were accessed.")

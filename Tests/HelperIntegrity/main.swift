import Darwin
import Foundation

var passed = 0
func expect(_ condition: Bool, _ message: String) throws {
    if !condition { throw GUIError("FAIL: " + message) }
}
func expectThrows(_ message: String, _ body: () throws -> Void) throws {
    do {
        try body()
        throw GUIError("FAIL (expected error): " + message)
    } catch is GUIError {
        return
    }
}

// Exercise the actual staging program, parameter validation, quoting/injection resistance,
// and temp file permissions without asking for privileges or modifying system location.
func check() throws {
    // 1. Action argument validation & -0.0 normalization
    try expect(try PrivilegedAction.validatedActionArguments(action: "restore", lat: 0, lon: 0) == ["restore"], "restore args")
    try expect(try PrivilegedAction.validatedActionArguments(action: "apply", lat: -0.0, lon: -0.0) == ["apply", "0.0", "0.0"], "-0.0 normalized")
    try expect(try PrivilegedAction.validatedActionArguments(action: "apply", lat: -33.8688, lon: 151.2093) == ["apply", "-33.8688", "151.2093"], "valid apply args")
    for bad in [
        ("apply", 90.0001, 0.0),
        ("apply", -90.0001, 0.0),
        ("apply", 0.0, 180.0001),
        ("apply", Double.nan, 0.0),
        ("apply", 0.0, Double.infinity),
        ("apply; id", 10.0, 20.0),
        ("", 10.0, 20.0),
    ] {
        try expectThrows("bad action/coords \(bad)") {
            _ = try PrivilegedAction.validatedActionArguments(action: bad.0, lat: bad.1, lon: bad.2)
        }
    }
    passed += 1
    print("PASS: PrivilegedAction validates action names and coordinate bounds")

    // 2. Shell single-quote escaping & NUL rejection
    try expect(try PrivilegedAction.shellSingleQuote("a'b") == "'a'\\''b'", "single quote escaped")
    try expect(try PrivilegedAction.shellSingleQuote("$(id) `whoami` \"\\n\"") == "'$(id) `whoami` \"\\n\"'", "metachars wrapped literally")
    try expectThrows("NUL byte rejected in shellSingleQuote") {
        _ = try PrivilegedAction.shellSingleQuote("abc\0def")
    }
    passed += 1
    print("PASS: Shell single-quote helper neutralizes metacharacters and rejects NUL bytes")

    // 3. Osascript argument builder rejects hash/size/path/newline/traversal injection
    let validHash = String(repeating: "a", count: 64)
    _ = try PrivilegedAction.validatedOsascriptArguments(
        sourcePath: "/tmp/helper",
        expectedHash: validHash,
        expectedSize: 128,
        parentDir: "/private/var/db",
        actionArgs: ["restore"]
    )
    try expectThrows("short hash rejected") {
        _ = try PrivilegedAction.validatedOsascriptArguments(sourcePath: "/tmp/h", expectedHash: "abcd", expectedSize: 10, parentDir: "/tmp", actionArgs: ["restore"])
    }
    try expectThrows("uppercase/injection hash rejected") {
        _ = try PrivilegedAction.validatedOsascriptArguments(sourcePath: "/tmp/h", expectedHash: String(repeating: "A", count: 64), expectedSize: 10, parentDir: "/tmp", actionArgs: ["restore"])
    }
    try expectThrows("zero size rejected") {
        _ = try PrivilegedAction.validatedOsascriptArguments(sourcePath: "/tmp/h", expectedHash: validHash, expectedSize: 0, parentDir: "/tmp", actionArgs: ["restore"])
    }
    try expectThrows("relative source rejected") {
        _ = try PrivilegedAction.validatedOsascriptArguments(sourcePath: "-rf", expectedHash: validHash, expectedSize: 10, parentDir: "/tmp", actionArgs: ["restore"])
    }
    try expectThrows("parentDir traversal rejected") {
        _ = try PrivilegedAction.validatedOsascriptArguments(sourcePath: "/tmp/h", expectedHash: validHash, expectedSize: 10, parentDir: "/tmp/../etc", actionArgs: ["restore"])
    }
    try expectThrows("newline in actionArgs rejected") {
        _ = try PrivilegedAction.validatedOsascriptArguments(sourcePath: "/tmp/h", expectedHash: validHash, expectedSize: 10, parentDir: "/tmp", actionArgs: ["apply\nid"])
    }
    try expectThrows("NUL in sourcePath rejected") {
        _ = try PrivilegedAction.validatedOsascriptArguments(sourcePath: "/tmp/h\0x", expectedHash: validHash, expectedSize: 10, parentDir: "/tmp", actionArgs: ["restore"])
    }
    passed += 1
    print("PASS: Osascript argument validator blocks malformed hashes, traversal, newlines, and NUL")

    // 4. Private temp file uses mode 0600 and preserves bytes
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("MacLocPrivTest-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let samplePayload = Data("hello-private-helper".utf8)
    let tempFile = try PrivilegedAction.writePrivateTempFile(samplePayload, in: tempDir)
    var st = stat()
    try expect(tempFile.path.withCString { stat($0, &st) } == 0, "stat private temp file")
    try expect((st.st_mode & 0o777) == 0o600, "private temp file must be mode 0600")
    try expect(try Data(contentsOf: tempFile) == samplePayload, "private temp file bytes intact")
    passed += 1
    print("PASS: Private temporary helper file is created exclusively with mode 0600")

    // 5. Real osascript + stageAndRun tests (without admin privileges) with hostile filenames & payloads
    let marker = tempDir.appendingPathComponent("INJECTED_MARKER")
    let hostileDirName = "Mac Location's \"test\" \\ $(touch pwn) `touch pwn`"
    let root = tempDir.appendingPathComponent(hostileDirName)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let helper = root.appendingPathComponent("本地 helper's \"copy\"")
    let stage = root.appendingPathComponent("stage dir's")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
    try FileManager.default.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[1]), to: helper)

    let unprivilegedScript = PrivilegedAction.authorizationScript.replacingOccurrences(of: " with administrator privileges", with: "")
    precondition(!unprivilegedScript.contains("administrator privileges"))

    func runRaw(source: String, hash: String, sizeStr: String, parent: String, actionArgs: [String], expected: String) throws {
        let proc = Process(), output = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", unprivilegedScript, "--", PrivilegedAction.stageAndRun, "MacLocation",
                          source, hash, sizeStr, parent] + actionArgs
        proc.standardOutput = output; proc.standardError = output
        try proc.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        proc.waitUntilExit()
        guard proc.terminationStatus != 0, text.contains(expected) else {
            throw GUIError("unexpected staging result (status=\(proc.terminationStatus)): " + text)
        }
        try expect(!FileManager.default.fileExists(atPath: marker.path), "command injection executed!")
        try expect(try FileManager.default.contentsOfDirectory(atPath: stage.path).isEmpty, "staging directory was not cleaned")
    }

    // 5a. Matching signed bytes with hostile path & hostile action argument — no injection, helper rejects action
    try runRaw(
        source: helper.path,
        hash: expectedHelperSHA256,
        sizeStr: String(expectedHelperSize),
        parent: stage.path,
        actionArgs: ["--invalid-action", "$(touch \(marker.path))", "`touch \(marker.path)`", "a'b\"c\\d"],
        expected: "操作参数无效"
    )
    passed += 1
    print("PASS: Signed helper stages safely even with quotes/backslashes/spaces/$() in paths & args")

    // 5b. stageAndRun rejects arithmetic injection in length, bad hash, parent traversal, and symlink source
    try runRaw(
        source: helper.path,
        hash: expectedHelperSHA256,
        sizeStr: "1+$(touch \(marker.path))",
        parent: stage.path,
        actionArgs: ["--invalid-action"],
        expected: "定位组件大小参数无效"
    )
    try runRaw(
        source: helper.path,
        hash: "not-a-valid-sha256",
        sizeStr: String(expectedHelperSize),
        parent: stage.path,
        actionArgs: ["--invalid-action"],
        expected: "定位组件摘要参数无效"
    )
    try runRaw(
        source: helper.path,
        hash: expectedHelperSHA256,
        sizeStr: String(expectedHelperSize),
        parent: stage.path + "/..",
        actionArgs: ["--invalid-action"],
        expected: "定位组件暂存目录无效"
    )
    let symlinkHelper = root.appendingPathComponent("helper-symlink")
    try FileManager.default.createSymbolicLink(at: symlinkHelper, withDestinationURL: helper)
    try runRaw(
        source: symlinkHelper.path,
        hash: expectedHelperSHA256,
        sizeStr: String(expectedHelperSize),
        parent: stage.path,
        actionArgs: ["--invalid-action"],
        expected: "定位组件来源无效"
    )
    passed += 1
    print("PASS: stageAndRun rejects arithmetic length injection, bad hash, traversal, and symlink sources")

    // 5c. Tampered binary bytes rejected before execution
    let fd = try FileHandle(forWritingTo: helper)
    try fd.seek(toOffset: 1)
    try fd.write(contentsOf: Data([0]))
    try fd.close()
    try runRaw(
        source: helper.path,
        hash: expectedHelperSHA256,
        sizeStr: String(expectedHelperSize),
        parent: stage.path,
        actionArgs: ["--invalid-action"],
        expected: "定位组件完整性校验失败"
    )
    passed += 1
    print("PASS: Modified helper binary bytes rejected before codesign/execution")

    print("\(passed) helper integrity & privilege-security checks passed. No administrator privileges or system location operations.")
}

do { try check() } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }

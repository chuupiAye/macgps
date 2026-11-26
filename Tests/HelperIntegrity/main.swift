import Foundation

// Exercise the actual staging program and AppleScript argument quoting without asking
// for privileges. The only command offered to the real helper has an invalid action.
func check() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("Mac Location's test " + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let helper = root.appendingPathComponent("本地 helper's copy")
    let stage = root.appendingPathComponent("stage")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
    try FileManager.default.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[1]), to: helper)
    func run(expected: String) throws {
        let script = PrivilegedAction.authorizationScript.replacingOccurrences(of: " with administrator privileges", with: "")
        precondition(!script.contains("administrator privileges"))
        let proc = Process(), output = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script, "--", PrivilegedAction.stageAndRun, "MacLocation",
                          helper.path, expectedHelperSHA256, String(expectedHelperSize), stage.path, "--invalid-action"]
        proc.standardOutput = output; proc.standardError = output
        try proc.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        proc.waitUntilExit()
        guard proc.terminationStatus != 0, text.contains(expected) else { throw GUIError("unexpected staging result: " + text) }
        guard try FileManager.default.contentsOfDirectory(atPath: stage.path).isEmpty else { throw GUIError("staging directory was not cleaned") }
    }
    try run(expected: "操作参数无效")
    let fd = try FileHandle(forWritingTo: helper)
    try fd.seek(toOffset: 1)
    try fd.write(contentsOf: Data([0]))
    try fd.close()
    try run(expected: "定位组件完整性校验失败")
    print("2 helper checks passed: matching signed bytes accepted, modified bytes rejected. No administrator privileges or system location operations.")
}

do { try check() } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }

import Foundation
import CoreGraphics
import Darwin

// An owned child, outside XCTest and without its DYLD library overrides.
let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    fputs("Usage: standalone-launch.sh <app> [--require-window]\n", stderr)
    exit(2)
}
func runProbe() throws -> Bool {
let app = URL(fileURLWithPath: arguments[1]).standardizedFileURL
let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-Standalone-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
let child = Process()
child.executableURL = app.appendingPathComponent("Contents/MacOS/Meridian")
child.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DYLD_") && !$0.key.hasPrefix("XCTest") }
child.environment?["MERIDIAN_PROBE_WORKSPACE"] = workspace.path
child.standardOutput = FileHandle.nullDevice
child.standardError = FileHandle.nullDevice
defer {
    if child.isRunning {
        child.terminate()
        let deadline = Date().addingTimeInterval(3)
        while child.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        child.waitUntilExit()
    }
    try? FileManager.default.removeItem(at: workspace)
}
try child.run()
var sawWindow = false
let deadline = Date().addingTimeInterval(5)
while child.isRunning && Date() < deadline {
    if let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
        sawWindow = sawWindow || windows.contains {
            ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == child.processIdentifier
                && ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
        }
    }
    Thread.sleep(forTimeInterval: 0.05)
}
let success = child.isRunning && (!arguments.contains("--require-window") || sawWindow)
let report: [String: Any] = ["standalone_process_alive_after_5s": child.isRunning,
                           "own_window_visible": sawWindow,
                           "dyld_test_overrides_removed": true,
                           "passed": success]
let json = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
FileHandle.standardOutput.write(json)
FileHandle.standardOutput.write(Data([10]))
return success
}
exit(try runProbe() ? 0 : 1)

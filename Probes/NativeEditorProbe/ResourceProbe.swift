import AppKit
import CoreGraphics
import Darwin

// Measure only an owned standalone child. No XCTest host or real draft library.
func measure() throws {
    guard CommandLine.arguments.count == 3 else {
        throw NSError(domain: "ResourceProbe", code: 2, userInfo: [NSLocalizedDescriptionKey: "Usage: resources.sh <Release app> <output.json>"])
    }
    let app = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
    let output = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
    let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("Meridian-Resources-\(UUID())")
    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    let child = Process()
    child.executableURL = app.appendingPathComponent("Contents/MacOS/Meridian")
    child.environment = ProcessInfo.processInfo.environment.filter {
        !$0.key.hasPrefix("DYLD_") && !$0.key.hasPrefix("XCTest") && !$0.key.hasPrefix("XCInject") && !$0.key.hasPrefix("TEST_RUNNER_")
    }
    child.environment?["MERIDIAN_WORKSPACE"] = workspace.path
    child.environment?["MERIDIAN_PROBE_WORKSPACE"] = workspace.path
    child.standardOutput = FileHandle.nullDevice; child.standardError = FileHandle.nullDevice
    defer {
        if child.isRunning {
            _ = NSRunningApplication(processIdentifier: child.processIdentifier)?.terminate()
            let deadline = Date().addingTimeInterval(5)
            while child.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            if child.isRunning { child.terminate() }
            let stopDeadline = Date().addingTimeInterval(2)
            while child.isRunning && Date() < stopDeadline { Thread.sleep(forTimeInterval: 0.05) }
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
            child.waitUntilExit()
        }
        try? FileManager.default.removeItem(at: workspace)
    }
    try child.run()
    func usage() throws -> rusage_info_v2 {
        guard child.isRunning else { throw NSError(domain: "ResourceProbe", code: 3, userInfo: [NSLocalizedDescriptionKey: "Owned application exited before measurements completed"]) }
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(child.processIdentifier, RUSAGE_INFO_V2, $0)
            }
        }
        guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return info
    }
    var ownWindow = false
    let readyDeadline = Date().addingTimeInterval(15)
    while child.isRunning && Date() < readyDeadline {
        if let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            ownWindow = windows.contains { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == child.processIdentifier && ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 }
        }
        if ownWindow && FileManager.default.fileExists(atPath: workspace.appendingPathComponent("workspace.sqlite").path) { break }
        Thread.sleep(forTimeInterval: 0.1)
    }
    guard FileManager.default.fileExists(atPath: workspace.appendingPathComponent("workspace.sqlite").path) else {
        throw NSError(domain: "ResourceProbe", code: 4, userInfo: [NSLocalizedDescriptionKey: "Isolated workspace did not open; child_alive=\(child.isRunning)"])
    }
    Thread.sleep(forTimeInterval: 10) // Allow startup/first backup work to settle.
    var timebase = mach_timebase_info_data_t()
    guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom != 0 else { throw NSError(domain: "ResourceProbe", code: 5) }
    let first = try usage(), start = ProcessInfo.processInfo.systemUptime
    var samples: [[String: Any]] = []
    repeat {
        let info = try usage()
        samples.append(["elapsed_seconds": ProcessInfo.processInfo.systemUptime - start, "physical_footprint_bytes": info.ri_phys_footprint,
                        "resident_bytes": info.ri_resident_size, "user_time_mach": info.ri_user_time, "system_time_mach": info.ri_system_time])
        Thread.sleep(forTimeInterval: 1)
    } while ProcessInfo.processInfo.systemUptime - start < 60
    let last = try usage(), elapsed = ProcessInfo.processInfo.systemUptime - start
    let cpuTicks = (last.ri_user_time - first.ri_user_time) + (last.ri_system_time - first.ri_system_time)
    let cpuSeconds = Double(cpuTicks) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    let maxFootprint = max(last.ri_phys_footprint, samples.compactMap { $0["physical_footprint_bytes"] as? UInt64 }.max() ?? 0)
    let report: [String: Any] = [
        "complete": true, "scope": "Owned standalone Release app, one empty tab, no preview; main process only. Excludes 100-tab and WebKit helper budgets; visible window is not editable-frame latency.",
        "system": ProcessInfo.processInfo.operatingSystemVersionString, "own_window_visible": ownWindow,
        "warmup_seconds": 10, "idle_elapsed_seconds": elapsed, "cpu_seconds": cpuSeconds,
        "idle_cpu_percent_of_one_core": cpuSeconds / elapsed * 100, "maximum_main_physical_footprint_bytes": maxFootprint,
        "cpu_timebase_numerator": timebase.numer, "cpu_timebase_denominator": timebase.denom,
        "empty_main_below_100mib": maxFootprint <= 100 * 1024 * 1024, "idle_cpu_below_one_percent": cpuSeconds / elapsed < 0.01,
        "dyld_test_overrides_removed": true, "samples": samples
    ]
    try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: output, options: .atomic)
    print("Standalone resource measurements completed (\(samples.count) samples).")
}
do { try measure() } catch { fputs("Resource measurements failed: \(error)\n", stderr); exit(1) }

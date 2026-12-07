// Compile: xcrun swiftc -module-cache-path /private/tmp/maccy-metrics-modules
//   script/measure_preferences_startup.swift -o /private/tmp/maccy-startup-metrics
// Run: /private/tmp/maccy-startup-metrics /path/to/Maccy.app [trials]
// Always launches an isolated empty-data DEBUG instance using enable-testing.
import AppKit
import Darwin
import Foundation

struct Sample: Codable {
  let seconds: Double
  let residentMiB: Double
  let physicalFootprintMiB: Double
  let focusChanged: Bool
  let benchmarkAppIsActive: Bool
}

struct Trial: Codable {
  let launchReadyMilliseconds: Double?
  let samples: [Sample]
}

func memory(_ pid: pid_t) -> (resident: Double, footprint: Double)? {
  var usage = rusage_info_v2()
  let result = withUnsafeMutablePointer(to: &usage) { pointer in
    pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
      proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
    }
  }
  guard result == 0 else { return nil }
  let mib = 1024.0 * 1024.0
  return (Double(usage.ri_resident_size) / mib, Double(usage.ri_phys_footprint) / mib)
}

guard CommandLine.arguments.count >= 2 else {
  fatalError("Usage: maccy-startup-metrics /path/to/Maccy.app [trials]")
}
let bundle = URL(fileURLWithPath: CommandLine.arguments[1])
let executable = bundle.appendingPathComponent("Contents/MacOS/Maccy")
// This repository compiles the isolation switch out of Release. Refuse a
// non-Debug product or an executable missing that switch before launching it.
guard bundle.deletingLastPathComponent().lastPathComponent == "Debug",
      let binary = try? Data(contentsOf: executable, options: .mappedIfSafe),
      binary.range(of: Data("enable-testing".utf8)) != nil else {
  fatalError("Use a repository Debug build containing the enable-testing isolation switch")
}
let trials = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2]) ?? 3 : 3
guard trials > 0, trials <= 10 else { fatalError("Trials must be between 1 and 10") }
var results: [Trial] = []
for _ in 0..<trials {
  let child = Process()
  child.executableURL = executable
  child.arguments = ["enable-testing", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
  var environment = ProcessInfo.processInfo.environment
  environment["LLVM_PROFILE_FILE"] = "/private/tmp/maccy-startup-profile-%p.profraw"
  child.environment = environment
  child.standardOutput = FileHandle.nullDevice
  child.standardError = FileHandle.nullDevice
  let focus = NSWorkspace.shared.frontmostApplication?.processIdentifier
  let start = ProcessInfo.processInfo.systemUptime
  try child.run()
  var ready: Double?
  var samples: [Sample] = []
  for deadline in [0.25, 1.0, 3.0, 5.0] {
    while ProcessInfo.processInfo.systemUptime - start < deadline, child.isRunning {
      if ready == nil, NSRunningApplication(processIdentifier: child.processIdentifier)?.isFinishedLaunching == true {
        ready = (ProcessInfo.processInfo.systemUptime - start) * 1000
      }
      RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    guard child.isRunning, let usage = memory(child.processIdentifier) else {
      fatalError("Isolated benchmark app exited or process metrics were unavailable")
    }
    samples.append(Sample(seconds: ProcessInfo.processInfo.systemUptime - start,
      residentMiB: usage.resident, physicalFootprintMiB: usage.footprint,
      focusChanged: NSWorkspace.shared.frontmostApplication?.processIdentifier != focus,
      benchmarkAppIsActive: NSRunningApplication(processIdentifier: child.processIdentifier)?.isActive == true))
  }
  child.terminate()
  child.waitUntilExit()
  results.append(Trial(launchReadyMilliseconds: ready, samples: samples))
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
print(String(decoding: try encoder.encode(results), as: UTF8.self))

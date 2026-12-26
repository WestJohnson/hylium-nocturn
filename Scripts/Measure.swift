// swift Scripts/Measure.swift 'dist/Agent Dashboard.app' [rounds]
import AppKit
import Darwin

let target = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let rounds = Int(CommandLine.arguments.dropFirst(2).first ?? "3") ?? 3
let bundle = Bundle(url: target)!
let identifier = bundle.bundleIdentifier!
let workspace = NSWorkspace.shared
var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
func sample(_ pid: pid_t) -> rusage_info_v4 {
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    precondition(result == 0, "Could not measure QA process")
    return info
}
func delay(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
func median(_ values: [Double]) -> Double { values.sorted()[values.count/2] }
func stats(_ label: String, _ values: [Double]) {
    print(String(format: "%@ median=%.3f min=%.3f max=%.3f",label,median(values),values.min()!,values.max()!))
}
var footprints = [Double](), cpus = [Double](), wakeups = [Double](), resident = [Double]()
for round in 1...rounds {
    guard NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty else { print("App is already running; no measurements taken"); exit(2) }
    let config = NSWorkspace.OpenConfiguration()
    if identifier == "io.hylium.nocturn" || identifier.hasPrefix("io.hylium.nocturn.Nocturne") { config.arguments = ["--local-only"] }
    config.activates = false; config.hides = true; config.createsNewApplicationInstance = true
    var qa: NSRunningApplication?
    workspace.openApplication(at: target, configuration: config) { application, _ in qa = application }
    let deadline = Date().addingTimeInterval(10)
    while qa == nil && Date() < deadline { delay(0.05) }
    guard let app = qa, app.bundleURL?.standardizedFileURL.path == target.path else { exit(3) }
    defer { if !app.isTerminated { app.terminate() }; delay(0.5) }
    delay(2.0)
    guard app.isFinishedLaunching, app.isHidden, !app.isTerminated else { print("Not hidden or failed launch"); exit(4) }
    let start = sample(app.processIdentifier)
    let before = ProcessInfo.processInfo.systemUptime
    var samples = [Double](), rss = [Double]()
    for _ in 0..<11 {
        delay(1)
        let observed = sample(app.processIdentifier)
        samples.append(Double(observed.ri_phys_footprint)/1048576)
        rss.append(Double(observed.ri_resident_size)/1048576)
    }
    let end = sample(app.processIdentifier)
    let elapsed = ProcessInfo.processInfo.systemUptime - before
    let cpuMs = Double(end.ri_user_time + end.ri_system_time - start.ri_user_time - start.ri_system_time) * Double(timebase.numer) / Double(timebase.denom) / 1e6
    footprints.append(median(samples)); resident.append(median(rss)); cpus.append(cpuMs/elapsed)
    wakeups.append(Double(end.ri_interrupt_wkups - start.ri_interrupt_wkups) / elapsed)
    print(String(format: "run=%d elapsed=%.2fs footprintMiB=%.2f rssMiB=%.2f cpu_ms_per_sec=%.3f interrupts_per_sec=%.3f",round,elapsed,footprints.last!,resident.last!,cpus.last!,wakeups.last!))
}
stats("physicalMiB",footprints); stats("residentMiB",resident); stats("cpu_ms_per_sec",cpus); stats("interrupt_wakeups_per_sec",wakeups)
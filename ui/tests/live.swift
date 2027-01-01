// Per-window timing only. Samples are discarded without accessing the pixel buffer.
import AppKit
import ApplicationServices
import ScreenCaptureKit

struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
func attribute(_ target: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(target, key as CFString, &value) == .success ? value : nil
}
func resize(_ target: AXUIElement, _ width: CGFloat) throws {
    var size = CGSize(width: width, height: 600)
    let value = AXValueCreate(.cgSize, &size)!
    guard AXUIElementSetAttributeValue(target, kAXSizeAttribute as CFString, value) == .success else {
        throw ProbeError("Window rejected resize")
    }
}
func now() -> Double { ProcessInfo.processInfo.systemUptime }
func waitUntil(_ deadline: Double) {
    let delay = deadline - now()
    if delay > 0 { Thread.sleep(forTimeInterval: delay) }
}

final class Timing: NSObject, SCStreamOutput {
    var times: [Double] = []
    var rects: [CGRect] = []
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let status = info[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
        let stamp = sampleBuffer.presentationTimeStamp.seconds
        guard stamp.isFinite, stamp > (times.last ?? 0) else { return }
        times.append(stamp)
        if let rect = info[.contentRect] as? CGRect { rects.append(rect) }
        else if let dict = info[.contentRect] as? NSDictionary,
                let rect = CGRect(dictionaryRepresentation: dict) { rects.append(rect) }
    }
}

@main struct Live {
    static func main() async {
        do { try await run() } catch {
            FileHandle.standardError.write(Data(("Live capture failed: \(error)\n").utf8))
            exit(1)
        }
    }
    @MainActor static func run() async throws {
        _ = NSApplication.shared
        let args = CommandLine.arguments
        guard args.count == 4, CGPreflightScreenCaptureAccess() else {
            throw ProbeError("Expected live APP TARGET OUTPUT.json with macOS Screen Recording access")
        }
        let app = args[1], observe = app == "Rex"
        let pid: pid_t
        var owned: NSRunningApplication?
        defer { if let owned, !owned.isTerminated { owned.terminate() } }
        if app == "Squid UI" {
            let launch = NSWorkspace.OpenConfiguration()
            launch.createsNewApplicationInstance = true
            let url = URL(fileURLWithPath: args[2])
            guard Bundle(url: url)?.bundleIdentifier == "io.kcirtap.squid.ui.gallery" else { throw ProbeError("Expected Squid UI.app") }
            let existing = NSRunningApplication.runningApplications(withBundleIdentifier: "io.kcirtap.squid.ui.gallery")
            let instance = try await NSWorkspace.shared.openApplication(at: url, configuration: launch)
            guard !existing.contains(instance) else { throw ProbeError("Could not create an isolated gallery instance") }
            owned = instance
            pid = instance.processIdentifier
        } else if app == "Ghostty" {
            let launch = NSWorkspace.OpenConfiguration()
            launch.createsNewApplicationInstance = true
            launch.arguments = ["--initial-window=true", "--config-default-files=false", "--auto-update=off",
                                "--window-save-state=never", "--quit-after-last-window-closed=true",
                                "--title=Squid UI Timing", "-e", "/bin/sleep", "18"]
            let url = URL(fileURLWithPath: "/Applications/Ghostty.app")
            let existing = NSWorkspace.shared.runningApplications
            let instance = try await NSWorkspace.shared.openApplication(at: url, configuration: launch)
            guard !existing.contains(instance) else { throw ProbeError("Could not create an isolated Ghostty instance") }
            pid = instance.processIdentifier
        } else {
            guard let supplied = Int32(args[2]) else { throw ProbeError("Missing process ID") }
            pid = supplied
        }
        guard ["Rex", "Squid UI", "Ghostty"].contains(app),
              let running = NSRunningApplication(processIdentifier: pid),
              let executable = running.executableURL?.lastPathComponent,
              executable == ["Rex":"Rex", "Squid UI":"gallery", "Ghostty":"ghostty"][app]
        else { throw ProbeError("Unexpected target") }
        var window: SCWindow?
        for _ in 0..<40 {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            let candidates = content.windows.filter {
                $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.height > 250
            }
            if let w = candidates.first(where: { $0.isOnScreen }) {
                window = w
                break
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        guard let window else { throw ProbeError("No window available for \(app)") }
        var target: AXUIElement?
        if !observe {
            let ax = AXUIElementCreateApplication(pid)
            guard AXIsProcessTrusted() else { throw ProbeError("Accessibility access is required to resize test windows") }
            for _ in 0..<30 {
                if let windows = attribute(ax, kAXWindowsAttribute) as? [AXUIElement],
                   windows.count == 1, let w = windows.first,
                   let title = attribute(w, kAXTitleAttribute) as? String,
                   title == (app == "Ghostty" ? "Squid UI Timing" : "Squid UI") {
                    target = w
                    break
                }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let target else { throw ProbeError("Expected exactly one dedicated \(app) test window") }
            try resize(target, 780)
        }
        let config = SCStreamConfiguration()
        config.width = 640
        config.height = 400
        config.showsCursor = false
        config.capturesAudio = false
        config.ignoreShadowsSingleWindow = true
        config.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        config.queueDepth = 5
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: config, delegate: nil)
        let timing = Timing()
        let queue = DispatchQueue(label: "ui.samples")
        try stream.addStreamOutput(timing, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        try await Task.sleep(nanoseconds: 550_000_000)
        queue.sync { timing.times.removeAll(); timing.rects.removeAll() }
        let start = now()
        var requests = 0
        if let w = target {
            // Triangle wave, 780 to 1020 points. Skip missed ticks instead of queuing bursts.
            var tick = 1
            while tick <= 240 {
                waitUntil(start + Double(tick) / 60)
                try resize(w, 780 + 8 * CGFloat(30 - abs(30 - tick % 60)))
                requests += 1
                tick = max(tick + 1, Int((now() - start) * 60) + 1)
            }
        } else {
            try await Task.sleep(nanoseconds: 12_000_000_000)
        }
        let elapsed = now() - start
        try await stream.stopCapture()
        let (times, rects) = queue.sync { (timing.times, timing.rects) }
        let gaps = zip(times, times.dropFirst()).map { ($1 - $0) * 1000 }
        let sorted = gaps.sorted()
        func percentile(_ p: Double) -> Any {
            if sorted.isEmpty { return NSNull() }
            return (sorted[Int(ceil(p * Double(sorted.count))) - 1] * 100).rounded() / 100
        }
        let changes = zip(rects, rects.dropFirst()).filter { $0 != $1 }.count
        if times.count < 3 || (!observe && (requests < 30 || changes < 20)) {
            throw ProbeError("Insufficient frame or window geometry changes for \(app)")
        }
        let version = running.bundleURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String } ?? ""
        let result: [String: Any] = ["app": app, "version": version, "captured": ISO8601DateFormatter().string(from: Date()), "workload": observe ? "Passive" : "Resize",
            "visibleAtStart": window.isOnScreen, "seconds": elapsed, "requests": requests,
            "frames": times.count, "p50": percentile(0.50), "p95": percentile(0.95),
            "gapsMs": gaps, "geometryChanges": changes]
        try JSONSerialization.data(withJSONObject: result, options: .sortedKeys).write(to: URL(fileURLWithPath: args[3]), options: .atomic)
        print("\(app) \(requests) resizes, \(times.count) complete frames, p50 \(percentile(0.5)) ms, p95 \(percentile(0.95)) ms, \(changes) geometry changes")
    }
}

// Build the same kinds of controls independently of the Squid bridge.
// AppKit measures the controls in the allocation supplied by the layout engine.
import AppKit

_ = NSApplication.shared
let width: CGFloat = CommandLine.arguments.contains("--narrow") ? 510 : CommandLine.arguments.contains("--wide") ? 900 : 640
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 520),
                      styleMask: [.titled, .closable, .miniaturizable, .resizable],
                      backing: .buffered, defer: false)
window.appearance = NSAppearance(named: CommandLine.arguments.contains("--dark") ? .darkAqua : .aqua)
let library = CommandLine.arguments.contains("--library")
let profile = NSTextField()
profile.bezelStyle = .roundedBezel
let icon = NSButton()
icon.isBordered = false
icon.imagePosition = .imageOnly
icon.image = NSImage(systemSymbolName: "list.bullet", accessibilityDescription: "Show list")
let controls: [(String, NSControl)] = [
    ("pages", NSSegmentedControl(labels: ["Library", "Settings"], trackingMode: .selectOne, target: nil, action: nil)),
    ("search", NSSearchField())
] + (library ? [
    ("filter", NSPopUpButton(frame: .zero, pullsDown: false)),
    ("order", NSPopUpButton(frame: .zero, pullsDown: false)),
    ("compact", icon),
    ("mark", NSButton(title: "Mark as read", target: nil, action: nil))
] : [
    ("profile", profile),
    ("style", NSSegmentedControl(labels: ["Compact", "Standard", "Roomy"], trackingMode: .selectOne, target: nil, action: nil)),
    ("home", NSPopUpButton(frame: .zero, pullsDown: false)),
    ("zoom", NSSlider(value: 60, minValue: 0, maxValue: 100, target: nil, action: nil)),
    ("adjust", NSStepper()),
    ("restore", NSSwitch()),
    ("tabs", NSButton(checkboxWithTitle: "Show the tab bar in full screen", target: nil, action: nil)),
    ("reset", NSButton(title: "Reset", target: nil, action: nil)),
    ("apply", NSButton(title: "Apply", target: nil, action: nil))
])
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
struct Measurement {
    let frame: NSRect
    let role: String
    let height: CGFloat
    let baseline: CGFloat
}
var rows = [String: Measurement]()
while let line = readLine() {
    if line.hasPrefix("PASS ") { continue }
    let fields = line.split(separator: " ")
    guard fields.count == 8, let x = Double(fields[1]), let y = Double(fields[2]),
          let width = Double(fields[3]), let height = Double(fields[4]),
          let intrinsic = Double(fields[6]), let baseline = Double(fields[7]) else {
        fail("Malformed control measurement: \(line)")
    }
    let id = String(fields[0])
    let frame = NSRect(x: x, y: y, width: width, height: height)
    guard width > 0, height > 0, window.contentView!.bounds.contains(frame) else { fail("Out of bounds: \(id)") }
    for (other, row) in rows where frame.intersects(row.frame) { fail("Overlap: \(id), \(other)") }
    rows[id] = Measurement(frame: frame, role: String(fields[5]), height: intrinsic, baseline: baseline)
}
var maxHeight = 0.0, maxBaseline = 0.0, maxAlignment = 0.0
for (id, view) in controls {
    guard let row = rows[id] else { fail("Missing \(id)") }
    window.contentView!.addSubview(view)
    view.frame = row.frame
    let native = view.intrinsicContentSize.height
    let delta = abs(native - row.height)
    guard delta <= 0.5, row.frame.height >= native else { fail("Height mismatch for \(id): Swift \(native), Squid \(row.height)") }
    maxHeight = max(maxHeight, delta)
    let offset = abs(view.firstBaselineOffsetFromTop - row.baseline)
    guard offset <= 0.5 else { fail("Baseline mismatch for \(id): Swift \(view.firstBaselineOffsetFromTop), Squid \(row.baseline)") }
    maxBaseline = max(maxBaseline, offset)
    var role = view.accessibilityRole()
    if role == .unknown { role = view.cell?.accessibilityRole() }
    guard role?.rawValue == row.role else { fail("Role mismatch for \(id): Swift \(String(describing: role)), Squid \(row.role)") }
}
let pairs = library ? [("summary", "mark")] : [
    ("profile-label", "profile"), ("style-label", "style"), ("home-label", "home"),
    ("zoom-label", "adjust"), ("percent", "adjust"), ("restore-label", "restore"), ("status", "apply")
]
for (label, target) in pairs {
    guard let a = rows[label], let b = rows[target] else { fail("Missing alignment pair \(label), \(target)") }
    let delta = abs((a.frame.maxY - a.baseline) - (b.frame.maxY - b.baseline))
    guard delta <= 0.5 else { fail("Baseline drift between \(label) and \(target) is \(delta) pt") }
    maxAlignment = max(maxAlignment, delta)
}
if library {
    guard rows["articles"]?.role == NSTableView().accessibilityRole()?.rawValue else { fail("Expected a native table") }
}
print("PASS Swift AppKit roles and metrics for \(controls.count) controls, maximum delta \(maxHeight) pt height, \(maxBaseline) pt baseline, \(maxAlignment) pt label alignment")

// Machine-readable measurements for the local report. The screenshot includes
// a title bar, so its overlay uses bottom-left content coordinates.
if let index = CommandLine.arguments.firstIndex(of: "--record") {
    let frames = rows.mapValues { row in
        [row.frame.minX, row.frame.minY, row.frame.width, row.frame.height, row.baseline]
    }
    let record: [String: Any] = [
        "screen": library ? "Library" : "Settings",
        "mode": CommandLine.arguments.contains("--dark") ? "Dark" : "Light",
        "width": width, "count": controls.count, "frames": frames,
        "heightDelta": maxHeight, "baselineDelta": maxBaseline, "alignmentDelta": maxAlignment
    ]
    let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
    try data.write(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]), options: .atomic)
}

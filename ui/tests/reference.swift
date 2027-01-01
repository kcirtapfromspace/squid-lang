// A stock AppKit baseline, built independently of Squid's Objective-C bridge.
import AppKit

_ = NSApplication.shared
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 590, height: 476),
                      styleMask: [.titled, .closable, .miniaturizable, .resizable],
                      backing: .buffered, defer: false)
window.appearance = NSAppearance(named: CommandLine.arguments.contains("--dark") ? .darkAqua : .aqua)
let profile = NSTextField()
profile.bezelStyle = .roundedBezel
let controls: [(String, NSControl)] = [
    ("search", NSSearchField()),
    ("profile", profile),
    ("style", NSSegmentedControl(labels: ["Compact", "Standard", "Roomy"], trackingMode: .selectOne, target: nil, action: nil)),
    ("home", NSPopUpButton(frame: .zero, pullsDown: false)),
    ("zoom", NSSlider(value: 60, minValue: 0, maxValue: 100, target: nil, action: nil)),
    ("adjust", NSStepper()),
    ("restore", NSSwitch()),
    ("tabs", NSButton(checkboxWithTitle: "Show the tab bar in full screen", target: nil, action: nil)),
    ("reset", NSButton(title: "Reset", target: nil, action: nil)),
    ("apply", NSButton(title: "Apply", target: nil, action: nil))
]
var rows = [String: [Substring]]()
while let line = readLine() {
    let fields = line.split(separator: " ")
    if fields.count == 7 { rows[String(fields[0])] = fields }
}
for (id, view) in controls {
    window.contentView!.addSubview(view)
    let native = view.intrinsicContentSize.height
    guard let row = rows[id], let height = Double(row[6]), abs(native - height) <= 0.5,
          let allocated = Double(row[4]), allocated >= native else {
        fatalError("Height mismatch for \(id). Swift \(native), Squid \(rows[id] ?? [])")
    }
    var role = view.accessibilityRole()
    if role == .unknown { role = view.cell?.accessibilityRole() }
    guard role?.rawValue == String(row[5]) else {
        fatalError("Accessibility role mismatch for \(id). Swift \(String(describing: role)), Squid \(row[5])")
    }
}
print("PASS Swift AppKit intrinsic heights and accessibility roles for \(controls.count) controls")

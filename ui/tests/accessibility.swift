// Exercise the gallery through the same cross-process AX API as assistive clients.
import AppKit
import ApplicationServices

func fail(_ why: String) -> Never {
    FileHandle.standardError.write(Data(("Accessibility check failed: " + why + "\n").utf8))
    exit(1)
}
guard AXIsProcessTrusted() else { fail("macOS Accessibility permission is required") }
guard CommandLine.arguments.count == 2, let pid = Int32(CommandLine.arguments[1]),
      let process = NSRunningApplication(processIdentifier: pid), process.executableURL?.lastPathComponent == "gallery"
else { fail("expected a dedicated gallery process") }
let app = AXUIElementCreateApplication(pid)
typealias Element = AXUIElement

func get(_ e: Element, _ key: String) -> CFTypeRef? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success else { return nil }
    return v
}
func text(_ e: Element, _ key: String) -> String { get(e, key) as? String ?? "" }
func elements(_ e: Element, _ key: String = "AXChildren") -> [Element] { get(e, key) as? [Element] ?? [] }
func wait(_ why: String, _ check: () -> Bool) {
    let until = ProcessInfo.processInfo.systemUptime + 4
    repeat {
        if check() { return }
        Thread.sleep(forTimeInterval: 0.04)
    } while ProcessInfo.processInfo.systemUptime < until
    fail(why)
}
func press(_ e: Element) {
    guard AXUIElementPerformAction(e, kAXPressAction as CFString) == .success else {
        fail("cannot press " + text(e, "AXIdentifier"))
    }
}
func set(_ e: Element, _ key: String, _ value: CFTypeRef) {
    let status = AXUIElementSetAttributeValue(e, key as CFString, value)
    guard status == .success else { fail("cannot set \(key) on \(text(e, "AXIdentifier")) (\(status.rawValue))") }
}
func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    guard !process.isTerminated else { fail("gallery exited") }
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { fail("key event") }
        event.flags = flags
        event.postToPid(pid)
    }
}
wait("missing window") { elements(app, "AXWindows").count == 1 }
guard let window = elements(app, "AXWindows").first else { fail("window disappeared") }
guard text(window, "AXTitle") == "Squid UI" else { fail("unexpected window") }
func find(_ id: String) -> Element? {
    for child in elements(window) {
        if text(child, "AXIdentifier") == id { return child }
        if text(child, "AXRole") == "AXScrollArea" {
            if let match = elements(child).first(where: { text($0, "AXIdentifier") == id }) { return match }
        }
    }
    return nil
}
func control(_ id: String) -> Element {
    guard let e = find(id) else { fail("missing \(id)") }
    return e
}
func enabled(_ e: Element) -> Bool? { get(e, "AXEnabled") as? Bool }
func values(_ row: Element) -> [String] { elements(row).map { text($0, "AXValue") } }
let table = control("articles")
let rows = elements(table, "AXRows")
guard text(table, "AXRole") == "AXTable", text(table, "AXDescription") == "Saved articles",
      rows.count == 18, elements(table, "AXColumns").count == 3,
      values(rows[0]) == ["A field guide to tide pools", "Shoreline", "Unread"],
      elements(table, "AXSelectedRows").count == 1 else { fail("table, columns, selection or cell contents") }
print("PASS accessible name, role, 18 rows, three columns and text values")
func size(_ e: Element) -> CGSize {
    guard let value = get(e, "AXSize"), CFGetTypeID(value) == AXValueGetTypeID() else { fail("missing AXSize") }
    var size = CGSize.zero
    guard AXValueGetValue(value as! AXValue, .cgSize, &size) else { fail("invalid AXSize") }
    return size
}
guard let scroll = elements(window).first(where: { text($0, "AXRole") == "AXScrollArea" }) else { fail("missing scroll area") }
for width in [900, 510, 640] {
    var frame = CGSize(width: CGFloat(width), height: size(window).height)
    set(window, "AXSize", AXValueCreate(.cgSize, &frame)!)
    wait("table width after live resize to \(width)") { size(scroll).width == CGFloat(width - 48) }
}
print("PASS live window resizes and table insets at three widths")
set(table, "AXFocused", kCFBooleanTrue)
wait("table keyboard focus") { get(table, "AXFocused") as? Bool == true }
key(125)
wait("Down selects the next article") {
    elements(table, "AXSelectedRows").first.map { values($0).first == "Night trains of the Alps" } == true
}
key(0, .maskCommand)
wait("Select All") { elements(table, "AXSelectedRows").count == 18 }
print("PASS keyboard focus, Down and Command-A")
set(table, "AXSelectedRows", [rows[0], rows[2]] as CFArray)
wait("selection summary") { text(control("summary"), "AXValue").contains("2 selected") }
let mark = control("mark")
guard enabled(mark) == true, text(mark, "AXDescription") == "Mark as read" else { fail("wrong action label") }
press(mark)
wait("bulk accessibility action") { text(mark, "AXDescription") == "Mark as unread" }
guard elements(table, "AXSelectedRows").count == 2,
      elements(table, "AXSelectedRows").allSatisfy({ values($0).last == "Read" }) else { fail("incorrect row state") }
print("PASS AX multi-selection, press, updated label and selected cell states")
key(3, .maskCommand)
let search = control("search")
wait("Command-F focus") { get(search, "AXFocused") as? Bool == true }
set(search, "AXValue", "unlikely-match" as CFString)
wait("empty search and disabled action") { elements(table, "AXRows").isEmpty && enabled(mark) == false }
set(search, "AXValue", "" as CFString)
wait("restored rows") { elements(table, "AXRows").count == 18 && elements(table, "AXSelectedRows").count == 2 }
print("PASS Command-F, AX edit, empty results, disabled action and restored selection")
let pages = elements(control("pages"))
guard pages.count == 2 && text(pages[1], "AXDescription") == "Settings" else { fail("page names") }
press(pages[1])
wait("settings navigation") { find("articles") == nil && find("profile") != nil }
let profile = control("profile")
set(profile, "AXValue", "東京 🦑" as CFString)
press(control("apply"))
wait("Unicode Apply") { text(control("status"), "AXValue") == "Applied to 東京 🦑" }
press(control("reset"))
wait("profile reset") { text(profile, "AXValue") == "Personal" }
print("PASS page transition, removed table, Unicode input, Apply and Reset")

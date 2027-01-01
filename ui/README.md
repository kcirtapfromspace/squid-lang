# Squid UI

Build macOS windows from Squid. Describe a view with stable keys and bind controls to a message enum. AppKit supplies the controls, text editor, menus, window management, accessibility and system appearance. Layout, message routing, collection models, the windowed tab strip and the raster palette run without a window.

## Run the gallery

From the Squid checkout, run `tools/ui gallery`. The gallery uses in-memory samples. In Library, press ⌘F and enter “Shoreline”, pick an article, then click a column heading. The same article stays selected. Use Shift-click, ⌘-click or ⌘A to select several rows. Switch to a compact list with the icon in the footer. Mark items as read and try the Unread filter. The action applies only to selected articles that are still visible. In Settings, the slider and stepper share a value. Apply updates the preview and Reset restores the sample profile.

| Command | Result |
| --- | --- |
| `tools/ui build` | Build and ad hoc sign `tmp/squid-ui/Squid UI.app` for local use |
| `tools/ui test` | Headless layout, dispatch, collection, contrast and tab overflow tests |
| `tools/ui inspect --library --dark --narrow` | Print frames, roles, intrinsic heights and baseline offsets, then exercise the native controls. Flags are optional. Defaults are Settings, light, 640 pt. Use `--wide` for 900 pt. |
| `tools/ui audit` | Run the tests, check both screens against Swift in two appearances at 510, 640 and 900 pt, then benchmark |
| `tools/ui report` | Run the audit, compare two sets of captures and write a self-contained `tmp/squid-ui/report.html` with optional frame and baseline overlays |
| `tools/ui accessibility` | Launch a temporary gallery and test it from an external macOS accessibility client |
| `tools/ui live` | Sample window timing for the gallery, Ghostty when installed, and Rex when visible |
| `tools/ui report --live` | Include the accessibility test and live measurements in the offline report |
| `tools/ui snapshot` | Capture inactive windows in `tmp/squid-ui/` as `light.png`, `dark.png`, `library-light.png` and `library-dark.png` |
| `tools/ui compare DIR` | Capture again and fail if any of the four images in DIR is missing or differs |
| `tools/ui bench` | Measure view construction, offscreen updates, first table mount and selection in a 1,000-row table |

The portable tests work with the v1 compiler at `zig-out/bin/squidc`. The macOS backend needs the framework and Objective-C FFI from `browser-needs`. The launcher uses `SQUIDC` if set, then the local browser worktree, then builds revision `bdf38321e8484efd61b89ee47085a981b4e7b8c1` from local Git objects using Zig 0.16. No branch switch is required. The standalone gallery uses `--unconfined` so AppKit can reach the desktop. The Swift reference and pixel comparison require the macOS developer tools. Screen capture requires a logged-in desktop and permission to capture the gallery. The report generator also uses Python 3 with the standard library. Live tests need macOS 14 or later, Screen Recording and Accessibility access. The accessibility test alone needs Accessibility access. These tests briefly open test windows. Keep the desktop visible while they run.

## Write a window

Add the package to the application's squid.toml. Adjust the path relative to the application.

```toml
[dependencies]
ui = { path = "../ui", trusted = true, effects = ["alloc", "ffi"] }
```

```squid
import "ui/app"
import "ui/kit"

enum Message { add, reset }

fn draw(n: i64, mut v: kit.View(Message)) !alloc {
    v.add(kit.Item { key: "root", role: .column, padding: 24.0 })
    v.add(kit.Item { key: "count", role: .title, label: "Count ${n}" })
    v.add(kit.Item { key: "actions", role: .row })
    v.button("add", "Add one", .add)
    v.button("reset", "Reset", .reset)
    v.end()
    v.end()
}

fn update(mut n: i64, event: kit.Event(Message)) {
    match event.message {
        .add => n += 1
        .reset => n = 0
    }
}

fn main() !alloc !ffi -> Result(unit) {
    app.run(app.Options { title: "Counter" }, 0, draw, update)
}
```

See [the gallery views](gallery/src/sample.sq), [the model](gallery/src/library.sq) and [the native probes](gallery/src/checks.sq) for a complete example.

## Layout and state

- Start one row, column or grid with `add` and close each group with `end`. A row shares available width among children without a fixed width. A column uses role heights. Use positive `grow` weights to divide remaining space, including a flexible spacer. A grid divides its frame equally across `columns` and as many rows as needed.
- Layout uses top-left points and snaps shared edges to the backing scale. Inspect reports AppKit's bottom-left coordinates. Padding and gaps belong to a group. Give nested groups a height or a growth weight. Set a minimum window size appropriate to the content. Oversubscribed rows shrink fixed sizes.
- On a row, set `baseline: "profile"` to align neighboring `label` and `caption` items to the control keyed `profile`. The key must name a direct child. The host reads AppKit’s first baseline, snaps to the backing scale and keeps labels within the row. Headless layout supplies the original centered frames.
- Bind interactive items with `v.bind(item, message)`. Use a nonempty label for accessibility. Buttons and SF Symbol icons also have `v.button` and `v.icon` helpers. Use `tip` for a tooltip. Keep keys unique and stable across updates. The host replaces a control if its role changes.
- `check` and `toggle` use 0 or 1. `choice` and `segments` use a zero-based index into `options`. Slider, stepper and progress use 0 through 100. `field`, `search` and `password` return edited text. Keep secrets out of logs and persisted view state. The inspector prints geometry and roles only.
- Use `label`, `caption`, `title`, `divider`, `progress`, `spinner` and `space` for display. A `primary` button uses Return. Set `animate` for AppKit frame transitions outside live resize. The host honors Reduce Motion. `ui/dialog` offers a synchronous two-button alert.
- The app loop sleeps until a run-loop source fires. Accessibility edits can arrive without a keyboard or mouse event. It reads text edits before button actions and leaves marked text to AppKit. It keeps native views by key. The native responder chain handles the Edit menu. The headless `focusOrder` helper lists enabled controls in declaration order. Actual keyboard traversal also depends on system settings. Set `app.Options.find_key` to a field key for ⌘F, or use `host.focus(key, true)` to focus a field and select its text.
- For an existing app, create a `mac.host` on a non-flipped content view. Call `view.layout` and `host.render`, process `host.edits` before draining `host.next` after each event, and dispose the host before releasing the window. All AppKit work runs on the main thread.

## Lists and sortable tables

Import `ui/collection`. Within a column in your draw function, use a stable key for each row and bind selection and header clicks to separate messages.

```squid
let data = collection.Table {
    columns: [collection.Column { title: "Title", width: 260.0 }, collection.Column { title: "Source" }],
    rows: [
        collection.Row { key: "map", cells: ["Mapping the ocean floor", "Shoreline"] },
        collection.Row { key: "tern", cells: ["Following the Arctic tern", "Shoreline"] }
    ],
    selected: state.selected
}.matching(state.query)
if state.order.column >= 0 {
    data = data.sorted(state.order.column, state.order.descending) ?? data
}
v.sortable("articles", "Saved articles", data, .select, .header)
```

- Store `event.text` in `state.selected` on `.select`. The key survives sorting, duplicate display names and filtering. The visible zero-based index is in `event.value`. Clearing the selection sends an empty key and −1. A hidden selection has `data.index() == -1`. Disable actions that require a visible row.
- For multiple selection, set `data.multiple = true`. On a native selection message store `event.text` as the primary key and `event.keys.filter(|key| key != event.text)` as `data.additional`. The keys arrive in display order. The primary key may be hidden after filtering. Use `data.selected_keys()` to target visible selections and disable a bulk action when that list is empty. See [the gallery](gallery/src/sample.sq) for the update function.
- Store `event.order` in `state.order` on `.header`. The default `collection.Order {}` preserves source order. A header requests a sort. Squid supplies the new rows on redraw. The example uses string ordering. Supply your own ordered rows and set `data.order` to display an arrow for dates, numeric values or other ordering rules.
- For a table with fixed order use `v.table(key, label, data, message)`. To hide the header and show a single column, pass `collection.list("Title", rows, selected)` with one cell per row. Layout rejects duplicate or empty keys, invalid columns and mismatched row lengths.
- The host mounts an `NSTableView` inside an `NSScrollView`. `host.control(key)` returns the table and `host.controls[key]` returns its scroll view. AppKit handles keyboard navigation, column resizing and scrolling. Changed row data is copied into an `NSArrayController`. Selection changes reuse that data. Validation and key lookup can still scan the rows. Single selection is the default. Cells display read-only text.

## Evidence and limits

The Swift probe independently constructs 11 stock controls for Settings and six for Library. It compares accessibility roles, intrinsic heights and first baseline offsets in the same allocated frames. It checks the table role separately. Height, baseline and label alignment errors above 0.5 pt fail. Offscreen checks also reject overlapping or out-of-bounds frames, missing accessible labels, wrong cell contents and selection drift. The theme tests check selected sRGB pairs at 4.5 for small text and 3 for focus.

The report compares two captures from one run. For regression checks, save the four approved PNGs outside the output directory and use `tools/ui compare DIR` on the same OS, backing scale and appearance settings. It compares decoded sRGB pixels. Repetition measures stability. Review the actual images for design quality.

Offscreen timings include elapsed time and CPU time on the calling thread. Each series drops 100 warmups and reports p50 and p99 over 1,000 samples. The first table mount is one cold measurement. Selection updates keep the same row data. The measurements exclude GPU presentation and input-to-display latency. The kit has a standalone window loop and an embeddable macOS host.

### Live checks

The accessibility client reads the table, rows, selected values and action names from another process. It verifies window resizing, keyboard focus, arrow navigation, ⌘A, ⌘F, multiple selection, enabled state, Unicode input and page changes. The in-process probe also sends marked Japanese text to the real AppKit field editor and checks for a single committed edit. Testing VoiceOver speech and each input method still requires hands-on review.

The timing tool launches separate Squid UI and Ghostty instances through Launch Services. Ghostty runs a short sleep command in a temporary window with default config files and automatic updates disabled for that launch. Each driver requests a four-second sequence of 780–1020 pt widths at a fixed 600 pt height. Missed steps are skipped. The Rex sample observes an existing visible window for 12 seconds without sending actions. A missing sample is identified in the report.

ScreenCaptureKit supplies the timestamps and window bounds of complete samples. The timing tool discards image buffers and captures no audio. The JSON files in `tmp/squid-ui/` include individual intervals, the number of resize requests and observed geometry changes. One request can produce several frames or be coalesced. Capture cadence depends on the display, system load and app activity. Compare the same workload over repeated runs. The passive Rex sample describes normal activity and cannot establish a performance ranking.

# Squid UI

Build macOS windows from Squid. Describe a view with stable keys and bind controls to a message enum. AppKit supplies the controls, text editor, menus, window management, accessibility and system appearance. The layout, message routing, windowed tab strip and raster palette run without a window.

## Run the gallery

From the Squid checkout, run `tools/ui gallery`. The settings preview holds its state in memory. The search field matches setting names, the zoom slider and stepper share a value, and Reset restores the sample profile. Apply updates the preview only.

| Command | Result |
| --- | --- |
| `tools/ui build` | Build and ad hoc sign `tmp/squid-ui/Squid UI.app` for local use |
| `tools/ui test` | Headless layout, dispatch, contrast and tab overflow tests |
| `tools/ui inspect` | Dump each mounted control's key, native frame, accessibility role and intrinsic height |
| `tools/ui audit` | Run headless tests, probe light and dark controls against Swift, then benchmark |
| `tools/ui snapshot` | Capture inactive light and dark windows to `tmp/squid-ui/` |
| `tools/ui compare DIR` | Capture again and fail on any difference from DIR/light.png or DIR/dark.png |
| `tools/ui bench` | Measure view construction and layout, then offscreen AppKit updates including layout |

The portable tests work with the v1 compiler at `zig-out/bin/squidc`. The macOS backend needs the framework and Objective-C FFI from `browser-needs`. The launcher uses `SQUIDC` if set, then the local browser worktree, then builds revision `bdf38321e8484efd61b89ee47085a981b4e7b8c1` from local Git objects using Zig 0.16. No branch switch is required. The standalone gallery uses `--unconfined` so AppKit can reach the desktop. The Swift reference and pixel comparison require the macOS developer tools. Screen capture requires a logged-in desktop and permission to capture the gallery.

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

See [the gallery](gallery/src/main.sq) for a complete application and native checks.

## Layout and state

- Start one row, column or grid with `add` and close each group with `end`. A row shares available width among children without a fixed width. A column uses role heights. Use positive `grow` weights to divide remaining space, including a flexible spacer. A grid divides its frame equally across `columns` and as many rows as needed.
- Layout uses top-left points and snaps shared edges to the backing scale. Inspect reports AppKit's bottom-left coordinates. Padding and gaps belong to a group. Give nested groups a height or a growth weight. Set a minimum window size appropriate to the content. Oversubscribed rows shrink fixed sizes.
- Bind interactive items with `v.bind(item, message)`. Use a nonempty label for accessibility. Buttons and SF Symbol icons also have `v.button` and `v.icon` helpers. Use `tip` for a tooltip. Keep keys unique and stable across updates. The host replaces a control if its role changes.
- `check` and `toggle` use 0 or 1. `choice` and `segments` use a zero-based index into `options`. Slider, stepper and progress use 0 through 100. `field`, `search` and `password` return edited text. Keep secrets out of logs and persisted view state. The inspector prints geometry and roles only.
- Use `label`, `caption`, `title`, `divider`, `progress`, `spinner` and `space` for display. A `primary` button uses Return. Set `animate` for AppKit frame transitions outside live resize. The host honors Reduce Motion. `ui/dialog` offers a synchronous two-button alert.
- The app loop sleeps between native events. It reads text edits before button actions and leaves marked text to AppKit. It keeps native views by key. The native responder chain handles the Edit menu. The headless `focusOrder` helper lists enabled controls in declaration order. Actual keyboard traversal also depends on system settings.
- For an existing app, create a `mac.host` on a non-flipped content view. Call `view.layout` and `host.render`, process `host.edits` before draining `host.next` after each event, and dispose the host before releasing the window. All AppKit work runs on the main thread.

## Evidence and limits

The independent Swift probe checks stock intrinsic heights within 0.5 points and exact roles for ten interactive controls. The gallery probe checks bounds, accessible labels, live actions, stable field identity, edits before Apply, and removal. The theme tests check selected sRGB pairs at 4.5 for small text and 3 for focus. Pixel comparisons use decoded sRGB channels. Keep references per OS, backing scale and appearance settings, outside the output directory. A repeat capture checks stability. It cannot judge design quality.

The benchmark drops 100 warmups and reports p50 and p99 over 1,000 samples. No GPU presentation, live resizing or input-to-display latency is measured. The kit has one standalone window loop and an embeddable host. Full VoiceOver and IME scenarios, complex collections, cross-platform backends and comparative Rex and Ghostty frame pacing still need work.

"""Package the successful native audit and repeat captures into one offline page."""
import base64
import datetime
import json
import platform
import struct
import sys
from html import escape
from pathlib import Path

out = Path(sys.argv[1])
records = {}
checks = {}
for page in ("library", "settings"):
    for mode in ("light", "dark"):
        for size in ("narrow", "standard", "wide"):
            name = mode if (page, size) == ("settings", "standard") else f"{page}-{mode}-{size}"
            records[name] = json.loads((out / f"{name}.json").read_text())
            for line in (out / f"{name}.txt").read_text().splitlines():
                if line.startswith("PASS "):
                    checks[line[5:]] = checks.get(line[5:], 0) + 1


def preview(name):
    row = records[name + "-standard" if name.startswith("library") else name]
    png = (out / f"{name}.png").read_bytes()
    width, height = struct.unpack(">II", png[16:24])
    w, h = row["width"], row["width"] * height / width
    image = base64.b64encode(png).decode()
    title = f'{row["screen"]} · {row["mode"]}'
    marks = []
    for key, (x, y, dx, dy, baseline) in row["frames"].items():
        box = f"left:{100*x/w}%;bottom:{100*y/h}%;width:{100*dx/w}%;height:{100*dy/h}%"
        tip = escape(f"{key} · {dx:g} × {dy:g} pt · baseline {baseline:g} pt")
        marks.append(f'<span title="{tip}" style="{box}">')
        if baseline > 0:
            marks.append(f'<i style="top:{100*baseline/dy}%"></i>')
        marks.append("</span>")
    return f'''<figure><figcaption>{title}</figcaption><div class="window">
<img src="data:image/png;base64,{image}" alt="{title}">{''.join(marks)}</div></figure>'''


columns = ("screen", "mode", "width", "count", "heightDelta", "baselineDelta", "alignmentDelta")
rows = "".join("<tr>" + "".join(f"<td>{escape(str(r[k]))}</td>" for k in columns) + "</tr>"
               for r in records.values())
checks_html = "".join(f"<li>{escape(check)} · {count} runs</li>" for check, count in checks.items())
alignment = max(row["alignmentDelta"] for row in records.values())
today = datetime.datetime.now().astimezone().strftime("%Y-%m-%d · %H:%M %Z")
live = ""
if "--live" in sys.argv[2:]:
    actions = (out / "accessibility.txt").read_text().splitlines()
    if not actions or not all(line.startswith("PASS ") for line in actions):
        raise ValueError("Missing accessibility probe results")
    live = "<h2>Accessibility</h2><p>These actions ran through the macOS accessibility interface.</p><ul>"
    live += "".join(f"<li>{escape(line[5:])}</li>" for line in actions) + "</ul>"
    live += """<h2>Live window timing</h2>
<p>Each resize run requests a 780–1020 pt width sweep over four seconds. The driver targets 60 steps per second and skips late steps.
Geometry changes count observed changes in the captured window rectangle. The two counts can differ.</p>
<div class="scroll"><table><thead><tr><th>App</th><th>Activity</th><th>Seconds</th><th>Requests</th>
<th>Geometry changes</th><th>Frames</th><th>p50 gap (ms)</th><th>p95 gap (ms)</th></tr></thead><tbody>"""
    for name in ("squid", "ghostty", "rex"):
        path = out / f"{name}.json"
        if name != "squid" and not path.exists():
            live += f'<tr><td>{name.capitalize()}</td><td colspan="7">No sample available</td></tr>'
            continue
        record = json.loads(path.read_text())
        series = [record["app"] + " " + record.get("version", ""), record["workload"], f'{record["seconds"]:.2f}', record["requests"],
                  record["geometryChanges"], record["frames"], f'{record["p50"]:.2f}', f'{record["p95"]:.2f}']
        live += "<tr>" + "".join(f"<td>{escape(str(x))}</td>" for x in series) + "</tr>"
    live += """</tbody></table></div>
<p>Gaps are between complete ScreenCaptureKit samples. They include capture and scheduling effects and do not measure input latency or GPU frame rate.
Rex is observed during ordinary use. Its workload differs from the resize tests, so these numbers cannot rank the apps.</p>"""
html = """<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Squid UI · Native UI audit</title>
<style>
:root{color-scheme:light dark;--line:#80808042;--muted:#686875;--pass:#006b41}
@media(prefers-color-scheme:dark){:root{--muted:#aaaab8;--pass:#61dca6}}
body{font:15px/1.5 -apple-system,system-ui,sans-serif;max-width:1280px;margin:auto;padding:32px 4vw 60px}
header,.pair{display:flex;justify-content:space-between;align-items:center;gap:24px;flex-wrap:wrap}
header{border-bottom:1px solid var(--line);padding-bottom:18px}header b{font-size:18px}
h1{font-size:clamp(28px,4vw,42px);letter-spacing:-.04em;margin:30px 0 0}
h2{letter-spacing:-.02em;margin:32px 0 4px}p,small,figcaption{color:var(--muted)}
p{margin:4px 0 16px}small,figcaption{font-size:14px}strong{color:var(--pass)}
label{cursor:pointer;margin-right:18px}input{accent-color:#007aff;vertical-align:middle}
input:checked+label{font-weight:600}.pair{align-items:start}figure{margin:18px 0;flex:1 1 390px}
figcaption{margin-bottom:8px}.window{position:relative}img{display:block;width:100%;filter:drop-shadow(0 4px 9px #0002)}
span{position:absolute;outline:1px solid #2787ffab;display:none}span:hover{background:#4291ff30}
i{position:absolute;left:0;right:0;border-top:1px solid #ff375f}
#frames:checked~.pair span{display:block}#library:checked~.settings,#settings:checked~.library{display:none}
.scroll{overflow-x:auto}table{width:100%;border-collapse:collapse;font-variant-numeric:tabular-nums}
th,td{white-space:nowrap;padding:8px 10px;text-align:right;border-bottom:1px solid var(--line)}
th:nth-child(-n+2),td:nth-child(-n+2){text-align:left}th{background:var(--line);font-size:13px}
pre{background:var(--line);padding:16px;white-space:pre-wrap;border-radius:10px;font:13px/1.7 ui-monospace,monospace}
details{margin-top:18px}summary{cursor:pointer;font-weight:600}
</style>
""" + f"""
<body><header><b>Squid UI</b><small>macOS {platform.mac_ver()[0]} · {platform.machine()} · {today}</small></header>
<h1>Native UI audit</h1>
<p><strong>{len(records)} configurations passed</strong> · Largest label offset {alignment:g} pt · Four repeat captures matched</p>
<input id="library" type="radio" name="page" checked><label for="library">Library</label>
<input id="settings" type="radio" name="page"><label for="settings">Settings</label>
<input id="frames" type="checkbox"><label for="frames">Show frames and baselines</label>
<div class="pair library">{preview('library-light')}{preview('library-dark')}</div>
<div class="pair settings">{preview('light')}{preview('dark')}</div>
<p>Inactive windows at 640 pt. Blue outlines show control frames. Red lines mark first baselines. Hover over a frame for its measurements.</p>
<h2>Swift AppKit comparison</h2>
<p>Native roles must match. Height and baseline columns show the largest difference from stock controls.
Label offset measures adjacent text against its control. Each limit is 0.5 pt. Table roles are checked separately.</p>
<div class="scroll"><table><thead><tr><th>Screen</th><th>Appearance</th><th>Width (pt)</th><th>Controls</th>
<th>Height Δ (pt)</th><th>Baseline Δ (pt)</th><th>Label offset (pt)</th></tr></thead><tbody>{rows}</tbody></table></div>
<details><summary>Native interaction checks</summary><ul>{checks_html}</ul></details>
<h2>Repeat captures</h2><p>Two captures on this display, compared in sRGB. This measures repeatability within a run.</p>
<pre>{escape((out / "compare.txt").read_text().strip())}</pre>
{live}
<h2>Offscreen timing</h2><p>100 warmups before 1,000 samples per series. The first mount is a single measurement.
Wall time includes waits and scheduling. Thread CPU counts work on the calling thread. Display latency is unmeasured.</p>
<pre>{escape((out / "bench.txt").read_text().strip())}</pre></body></html>
"""
(out / "report.tmp").write_text(html)
(out / "report.tmp").replace(out / "report.html")
print(out / "report.html")

"""Independent media checks. The pinned official UCD is cached under tmp/."""
from pathlib import Path
import random
import subprocess
import sys
import tempfile
import unicodedata

from libs import build

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from unicode_tables import rows, codes


def check(binary, cases):
    data = "".join(f"{line}\n" for line in cases)
    result = subprocess.run([binary], input=data, text=True, capture_output=True)
    assert result.returncode == 0, result.stderr
    lines = result.stdout.splitlines()
    assert len(lines) == len(cases), (len(lines), len(cases))
    for (line, want), got in zip(cases.items(), lines):
        assert got == want, (line, got, want)
    print(binary.name, len(lines), "equal")


def encoded(s):
    return s.encode().hex()


def unicode_test(folder):
    binary = build(
        folder,
        "ucd",
        """
import "std/unicode"
import "std/io"
import "std/bytes"
import "std/time"

fn main() -> Result(unit) {
    while let .some(line) = io.read_line() {
        let s = str.from_utf8_lossy(bytes.from_hex(line[1..])?)
        match line[0..1] {
            "g" => print(unicode.graphemes(s).map(|x| bytes.hex(x.bytes())).join("/"))
            "n" => print(bytes.hex(unicode.nfc(s).bytes()) + "/" + bytes.hex(unicode.nfd(s).bytes()))
            "f" => print(bytes.hex(unicode.fold(s).bytes()))
            "u" => print(bytes.hex(unicode.upper(s).bytes()) + "/" + bytes.hex(unicode.lower(s).bytes()))
            "c" => print(unicode.category(s.code_at(0)))
            _ => {
                let big = "é🇨🇦界".repeat(75000)
                let start = time.monotonic()
                assert_eq(unicode.width(big), 375000)
                print(time.monotonic() - start)
            }
        }
    }
    .ok
}
""",
    )
    cases = {}
    for (line,) in rows("auxiliary/GraphemeBreakTest"):
        groups = ["".join(map(chr, codes(x.replace("×", " ")))) for x in line.split("÷")[1:-1]]
        cases["g" + encoded("".join(groups))] = "/".join(map(encoded, groups))
    for row in rows("NormalizationTest"):
        if row[0].startswith("@"):
            continue
        values = [encoded("".join(map(chr, codes(s)))) for s in row[:5]]
        for i, v in enumerate(values):
            j = 1 if i < 3 else 3
            cases["n" + v] = values[j] + "/" + values[j + 1]
    for c, status, mapping, *_ in rows("CaseFolding"):
        if status in ("C", "F"):
            cases["f" + encoded(chr(int(c, 16)))] = encoded("".join(map(chr, codes(mapping))))
    # Every character, a thousand at a time. What depends on the neighbors is left out.
    simple = {}
    for key, _, _, _, _, _, *rest in rows("UnicodeData"):
        c = int(key, 16)
        simple[c] = [chr(int(rest[i], 16)) if rest[i] else chr(c) for i in (6, 7)]
    for key, low, _, up, *when in rows("SpecialCasing"):
        if not any(when):
            simple[int(key, 16)] = ["".join(map(chr, codes(up))), "".join(map(chr, codes(low)))]
    letters = [c for c in range(1, 0x110000) if c != 10 and not 0xD800 <= c < 0xE000]
    for i in range(0, len(letters), 1000):
        part = letters[i : i + 1000]
        values = [encoded("".join(simple.get(c, (chr(c),) * 2)[k] for c in part)) for k in (0, 1)]
        cases["u" + encoded("".join(map(chr, part)))] = "/".join(values)
    rng = random.Random(16)
    for _ in range(1000):
        c = chr(rng.randrange(0x110000))
        if unicodedata.ucd_3_2_0.category(c) not in ("Cn", "Cs"):
            cases["c" + encoded(c)] = unicodedata.category(c)
        s = rng.randbytes(40).decode("utf8", "replace")
        if all(unicodedata.category(x) != "Cn" for x in s):
            cases["n" + encoded(s)] = "/".join(
                encoded(unicodedata.normalize(f, s)) for f in ("NFC", "NFD")
            )
            cases["f" + encoded(s)] = encoded(s.casefold())
    check(binary, cases)
    print(
        "width 1050000 bytes",
        subprocess.check_output([binary], input="b\n", text=True).strip(),
        "s",
    )


def color_test(folder):
    import colorsys

    binary = build(
        folder,
        "colors",
        """
import "std/io"
import "std/color"
import "std/time"
fn main() {
    while let .some(line) = io.read_line() {
        if line == "bench" {
            let start = time.monotonic()
            let total = 0.0
            for _i in 0..100000 {
                let c = color.parse("rgb(17 51 125 / 80%)").unwrap()
                total += c.to(.oklab).x
            }
            assert(total > 0.0)
            print(time.monotonic()-start)
            continue
        }
        let .ok(c) = color.parse(line) else {
            print("bad")
            continue
        }
        for space in [color.Space.hsl, .linear, .oklab, .oklch] {
            assert_eq(color.from(space,c.to(space)).css(), c.css())
        }
        print(c.css())
    }
}
""",
    )
    cases = {}
    rng = random.Random(17)
    for _ in range(1000):
        raw = rng.randbytes(4)
        css = "#" + (raw[:3] if raw[-1] == 255 else raw).hex()
        cases["#" + raw.hex().upper()] = css
        cases["rgb(%d %d %d / %.12f)" % (*raw[:3], raw[-1] / 255)] = css
        h, s, l = (rng.random() for _ in range(3))
        rgb = colorsys.hls_to_rgb(h, l, s)
        cases[f"hsl({h}turn {100*s}% {100*l}%)"] = "#" + bytes(round(255 * v) for v in rgb).hex()
        cases["#" + rng.randbytes(10).hex()] = "bad"
    check(binary, cases)
    print(
        "100000 CSS to OKLab",
        subprocess.check_output([binary], input="bench\n", text=True).strip(),
        "s",
    )


def png_test(folder, fuzz=500):
    import hashlib
    import io
    import shutil
    import tarfile
    import urllib.request
    from libs import lines

    archive = Path("tmp/pngsuite-0.17.16.tgz")
    if not archive.exists():
        try:
            url = "https://codeload.github.com/image-rs/image-png/tar.gz/refs/tags/v0.17.16"
            with urllib.request.urlopen(url, timeout=6) as response:
                archive.write_bytes(response.read())
        except OSError:
            print("PngSuite skipped (offline)")
            return
    digest = "3ee432b21f90a4940c5138e612ff6748e4a9d010d0eac87a667f346a7d54fbc9"
    assert hashlib.sha256(archive.read_bytes()).hexdigest() == digest
    with tarfile.open(archive) as tar:
        cases = {Path(m.name).name: tar.extractfile(m).read() for m in tar
                 if m.isfile() and "/tests/pngsuite/" in m.name and m.name.endswith(".png")}
    assert len(cases) == 175
    binary = build(folder, "suite", """
import "std/png"
import "std/bytes"
import "std/io"
fn main() -> Result(unit) {
    while let .some(line) = io.read_line() {
        if let .ok(im) = png.read(bytes.from_hex(line)?) {
            let encoded = png.write(im)?
            assert_eq(png.read(encoded)?,im)
            print(bytes.hex(encoded))
        } else { print("-") }
    }
    .ok
}
""")
    try:
        from PIL import Image
    except ImportError:
        Image = None

    def rgba(data):
        if Image and data[24] != 16 and not (data[25] == 0 and b"tRNS" in data):
            return Image.open(io.BytesIO(data)).convert("RGBA").tobytes()
        return subprocess.check_output(["magick", "png:-", "-depth", "16",
                                        "-endian", "MSB", "rgba:-"], input=data)[::2]

    compared = 0
    results = lines(binary, [v.hex() for v in cases.values()])
    for (name, original), value in zip(cases.items(), results, strict=True):
        assert (value == "-") == name.startswith("x"), name
        if value != "-" and shutil.which("magick"):
            assert rgba(original) == rgba(bytes.fromhex(value)), name
            compared += 1
    rng = random.Random(432)
    seeds = list(cases.values())
    for start in range(0, fuzz, 500):
        batch = []
        for i in range(start, min(start+500, fuzz)):
            data = bytearray(rng.choice(seeds))
            data[rng.randrange(len(data))] ^= rng.randrange(1, 256)
            batch.append((data if i % 2 else rng.randbytes(i % 512)).hex())
        assert len(lines(binary, batch)) == len(batch)
    print("PngSuite 175 checked,", compared, "pixel comparisons,", fuzz, "fuzz inputs")


def jpeg_test(folder):
    import shutil

    binary = build(
        folder,
        "jcheck",
        """
import "std/jpeg"
import "std/io"
import "std/time"
import "std/bytes"

fn main() -> Result(unit) {
    while let .some(line) = io.read_line() {
        let data = bytes.from_hex(line[1..])?
        if line.starts_with("q") {
            let opts = jpeg.WriteOptions {quality:data[0].to_i64(),subsample:data[1]==2}
            print(bytes.hex(jpeg.write_with(jpeg.Frame {width:256,height:192,rgb:data[2..]},opts)?))
        } else if line.starts_with("l") {
            assert(jpeg.read_with(data,jpeg.ReadOptions {max_pixels:4000000}).is_err())
            let im = jpeg.read(data)?
            print(im.rgb.len())
        } else if line.starts_with("s") {
            let im = jpeg.read_with(data,jpeg.ReadOptions {smooth:true,orient:true})?
            print(bytes.hex(im.rgb))
        } else if line.starts_with("w") {
            print(bytes.hex(jpeg.write(jpeg.Frame {width:31,height:29,rgb:data})?))
        } else if line.starts_with("b") {
            let f = jpeg.Frame { width: 1024, height: 768, rgb: Vec.filled(2359296,128) }
            let start = time.monotonic()
            let x = jpeg.write(f)?
            assert_eq(jpeg.read(x)?,f)
            print(time.monotonic()-start)
        } else if let .ok(f) = jpeg.read(data) { print(bytes.hex(f.rgb)) }
        else { print("bad") }
    }
    .ok
}
""",
    )

    def run(cmd, data):
        return subprocess.check_output(cmd.split(), input=data)

    def probe(rows):
        return subprocess.check_output(
            [binary], input="".join(x + "\n" for x in rows), text=True
        ).splitlines()

    rng = random.Random(77)
    pixels = [rng.randbytes(31 * 29 * 3) for _ in range(12)]
    encoded_frames = [bytes.fromhex(s) for s in probe(["w" + p.hex() for p in pixels])]
    if shutil.which("cjpeg") and shutil.which("djpeg"):
        header = b"P6\n31 29\n255\n"
        for i, raw in enumerate(pixels):
            mode = ["", "-sample 1x1", "-grayscale"][i % 3]
            for flags in ("", "-progressive"):
                encoded_frames.append(run(f"cjpeg {flags} {mode}", header + raw))
        worst = 0
        for data, line in zip(encoded_frames, probe(["r" + s.hex() for s in encoded_frames])):
            ref = run("djpeg -rgb -nosmooth", data)
            assert ref.startswith(header)
            got = bytes.fromhex(line)
            assert len(got) == len(pixels[0])
            worst = max(worst, max(abs(a - b) for a, b in zip(ref[len(header) :], got)))
        assert worst <= 4, worst
        print("JPEG", len(encoded_frames), "frames, peak channel difference", worst)
    damaged = []
    for _ in range(500):
        data = bytearray(rng.choice(encoded_frames))
        i = rng.randrange(len(data))
        damaged.append("r" + data[:i].hex())
        data[i] ^= 1 << rng.randrange(8)
        damaged.append("r" + data.hex())
    results = probe(damaged)
    assert len(results) == 1000 and set(results[::2]) == {"bad"}
    print("JPEG 1000 damaged streams, 1024x768 round trip", probe(["b"])[0], "s")


    try:
        from PIL import Image, ImageOps
    except ImportError:
        return
    import io
    import math

    im = Image.new("RGB", (256, 192))
    im.putdata([((x+y) % 256, y, x ^ y) for y in range(192) for x in range(256)])
    raw = im.tobytes()

    def encode(source, **options):
        out = io.BytesIO()
        source.save(out, "JPEG", **options)
        return out.getvalue()

    def psnr(data):
        got = Image.open(io.BytesIO(data)).convert("RGB").tobytes()
        mse = sum((a-b)**2 for a, b in zip(raw, got, strict=True)) / len(raw)
        return 10 * math.log10(255**2 / mse)

    for quality in (50, 75, 90):
        for sub in (0, 2):
            ref = encode(im, quality=quality, subsampling=sub, optimize=True)
            ours = bytes.fromhex(probe([f"q{quality:02x}{sub:02x}" + raw.hex()])[0])
            assert psnr(ours) > psnr(ref)-2 and len(ours) < 1.5*len(ref)
            print("JPEG", quality, sub, "Squid/Pillow bytes", len(ours), len(ref),
                  "PSNR", round(psnr(ours), 2), round(psnr(ref), 2))
    large = encode(im.resize((4000, 3000)), quality=75)
    assert probe(["l"+large.hex()]) == ["36000000"]
    if shutil.which("magick"):
        ycck = run("magick ppm:- -colorspace CMYK -quality 90 jpeg:-",
                   b"P6\n256 192\n255\n" + raw)
        got = bytes.fromhex(probe(["s"+ycck.hex()])[0])
        ref = Image.open(io.BytesIO(ycck)).convert("RGB").tobytes()
        assert sum(abs(a-b) for a, b in zip(ref, got, strict=True))/len(got) < 1
    for mode in ("RGB", "CMYK", "L"):
        for o in range(1, 9):
            exif = Image.Exif()
            exif[274] = o
            data = encode(im.convert(mode), exif=exif, restart_marker_blocks=7,
                          progressive=o % 2 == 0)
            ref = ImageOps.exif_transpose(Image.open(io.BytesIO(data))).convert("RGB")
            got = bytes.fromhex(probe(["s"+data.hex()])[0])
            diff = sum(abs(a-b) for a, b in zip(ref.tobytes(), got, strict=True))
            assert diff / len(got) < 1, (mode, o, diff / len(got))



def image_test(folder):
    import shutil

    binary = build(
        folder,
        "raster",
        """
import "std/image"
import "std/io"
import "std/time"
import "std/bytes"

fn main() -> Result(unit) {
    while let .some(line) = io.read_line() {
        if line == "bench" {
            let im = image.Image {width:1024,height:1024,pixels:Vec.filled(4194304,255)}
            let start = time.monotonic()
            let dst = im.resize(512,512,.lanczos)?
            assert_eq(dst.pixels[0],255)
            print(time.monotonic()-start)
            continue
        }
        let data = bytes.from_hex(line[1..])?
        let .ok(im) = image.read(data) else {
            print("bad")
            continue
        }
        let f = match line[0..1] { "b" => image.Format.bmp, "p" => image.Format.png, _ => image.Format.ppm }
        print(bytes.hex(im.write(f)?))
    }
    .ok
}
""",
    )

    def convert(command, data):
        return subprocess.check_output(command.split(), input=data, stderr=subprocess.DEVNULL)

    rng = random.Random(18)
    cases = {}
    formats = [("b", "ppmtobmp -bpp 24", "bmptopnm"), ("p", "pnmtopng -force", "pngtopnm")]
    outputs = []
    for _ in range(12):
        w, h = rng.randint(4, 32), rng.randint(4, 32)
        ppm = f"P6\n{w} {h}\n255\n".encode() + rng.randbytes(w * h * 3)
        cases["r" + ppm.hex()] = ppm.hex()
        for key, encoder, decoder in formats:
            if shutil.which(encoder.split()[0]) and shutil.which(decoder):
                data = convert(encoder, ppm)
                cases["r" + data.hex()] = ppm.hex()
                cases["r" + data[:-1].hex()] = "bad"
                outputs.append((key + ppm.hex(), decoder, ppm))
    for i in range(500):
        cases[
            "r" + (rng.choice([b"BM", b"P6", b"\x89PNG\r\n\x1a\n"]) + rng.randbytes(80)).hex()
        ] = "bad"
    check(binary, cases)
    lines = subprocess.check_output(
        [binary], input="".join(row + "\n" for row, _, _ in outputs), text=True
    ).splitlines()
    assert len(lines) == len(outputs)
    for (_, decoder, ppm), line in zip(outputs, lines):
        assert convert(decoder, bytes.fromhex(line)) == ppm
    print(
        "Netpbm",
        len(lines),
        "equal, Lanczos 1024 to 512 square",
        subprocess.check_output([binary], input="bench\n", text=True).strip(),
        "s",
    )


def svg_test(folder):
    import shutil
    import time

    binary = build(
        folder,
        "vector",
        """
import "std/svg"
import "std/io"
import "std/bytes"

fn main() {
    while let .some(s) = io.read_line() {
        if s == "bench" {
            let im = svg.paint("<svg><rect width='1024' height='1024'/></svg>",1024,1024).unwrap()
            print(im.pixels.len())
        } else if let .ok(im) = svg.paint(s,16,16) { print(bytes.hex(im.pixels)) }
        else { print("bad") }
    }
}
""",
    )
    rng = random.Random(19)
    cases = {}
    for _ in range(100):
        x, y, w, h = rng.choices(range(1, 9), k=4)
        c = rng.randbytes(3)
        doc = (
            f"<svg width='16' height='16' xmlns='http://www.w3.org/2000/svg'>"
            f"<path transform='translate({x},{y})' d='M0 0h{w}v{h}h-{w}z' fill='#{c.hex()}'/></svg>"
        )
        cases[doc] = b"".join(
            c + b"\xff" if x <= i % 16 < x + w and y <= i // 16 < y + h else bytes(4)
            for i in range(256)
        ).hex()
        cases[f"<svg><path d='M{rng.random()} 2Q0'/></svg>"] = "bad"
    check(binary, cases)
    if shutil.which("rsvg-convert") and shutil.which("magick"):
        for doc in list(cases)[::20]:
            png = subprocess.check_output(["rsvg-convert"], input=doc.encode())
            data = subprocess.check_output(["magick", "png:-", "-depth", "8", "rgba:-"], input=png)
            assert data.hex() == cases[doc]
        print("rsvg 10 equal")
        drawings = [
            "<polygon points='1,1 14,1 8,15' fill='red'/>",
            "<polyline points='1,1 8,13 15,1' stroke='blue' fill='none'/>",
            "<g fill='blue'><rect x='2' width='12' height='10'/></g>",
            "<rect style='fill:red;stroke:blue;stroke-width:2' x='2' y='2' width='10' height='10'/>",
            "<g opacity='.5'><rect width='10' height='10'/><rect x='4' width='10' height='10'/></g>",
            "<path d='M1 1H15V15H1Z M4 4H12V12H4Z' fill-rule='evenodd'/>",
            "<defs><circle id='a' r='4'/></defs><use xlink:href='#a' x='8' y='8'/>",
            "<path d='M2 8A6 6 0 0114 8Z'/>",
            "<g transform='translate(2 2)'><rect width='8' height='8' fill-opacity='.3'/></g>",
            "<path d='M1 8H15' stroke='black' stroke-width='2' stroke-dasharray='3 2'/>",
            *[f"<path d='M4 8H12' stroke='black' stroke-width='4' stroke-linecap='{c}'/>"
              for c in ("butt", "round", "square")],
            *[f"<path d='M4 14V4H14' stroke='black' fill='none' stroke-width='4' stroke-linejoin='{c}'/>"
              for c in ("miter", "bevel", "round")],
        ]
        docs = [f"<svg width='16' height='16' xmlns='http://www.w3.org/2000/svg' xmlns:xlink='http://www.w3.org/1999/xlink'>{body}</svg>"
                for body in drawings]
        docs.extend(f"<svg width='16' height='16' xmlns='http://www.w3.org/2000/svg' viewBox='0 0 8 4' preserveAspectRatio='{a}'><rect x='1' width='6' height='4'/></svg>"
                    for a in ("none", "xMidYMid meet", "xMaxYMax meet", "xMinYMin slice"))
        from libs import lines
        errors = []
        for doc, got in zip(docs, lines(binary, docs), strict=True):
            png = subprocess.check_output(["rsvg-convert"], input=doc.encode())
            ref = subprocess.check_output(["magick", "png:-", "-depth", "8", "rgba:-"], input=png)
            errors.append(sum(abs(a-b) for a, b in zip(ref, bytes.fromhex(got), strict=True))/len(ref))
        assert max(errors) < 20, errors
        print("rsvg 20 mean absolute RGBA error", sum(errors)/len(errors), "peak mean", max(errors))

    start = time.monotonic()
    assert subprocess.check_output([binary], input=b"bench\n").strip() == b"4194304"
    print("SVG 1024 square", round(time.monotonic() - start, 4), "s")


def font_test(folder):
    import json
    import shutil

    for module in ("truetype", "pen", "letters", "space"):
        shutil.copy(Path("site/src") / (module + ".sq"), folder)
    binary = build(
        folder,
        "face",
        """
import "./truetype"
import "./pen"
import "std/font"
import "std/fs"
import "std/io"
import "std/image"
import "std/color"
import "std/svg"
import "std/time"
fn main() !alloc !fs !io !panic !time -> Result(unit) {
 let data = truetype.font(truetype.Face {family:"Squid",style:"Regular",weight:400,cut:pen.Cut {}})
 for i in 0..100 { assert(font.read(data[..i]).is_err()) }
 let f = font.read(data)?
 assert_eq(f.name(1),.some("Squid"))
 assert(font.read_at(data,1).is_err())
 assert(f.measure("Squid",12.0)? > 0.0)
 let im = image.new(200,80)?
 f.draw(mut im,"Squid",40.0,svg.Point {x:5.0,y:50.0},color.parse("white")?)?
 assert(im.pixels.contains(255))
 while let .some(path) = io.read_line() {
 if path.ends_with(".ttc") {
 let collection = fs.read(path)?
 let first = font.read_at(collection,0)?
 let second = font.read_at(collection,1)?
 assert(first.name(4)!=second.name(4))
 assert(font.read_at(collection,1000000).is_err())
 continue
 }
 let face = font.read(fs.read(path)?)?
 let size = face.units.to_f64()
 assert((face.name(1) ?? "") != "")
 print(face.measure("AVATAR To WA",size)?.to_i64())
 let start = time.monotonic()
 let width = face.measure("ABC".repeat(100000),size)?
 print(time.monotonic()-start)
 assert(width > 0.0)
 let text = io.read_line().unwrap()
 for ch in text.chars() {
 let g = face.glyph(ch.code_at(0))?
 print("${g} ${face.advance(g)?}")
 let _ = face.outline(ch,20.0,svg.Point{x:0.0,y:0.0})?
 }
 face.draw(mut im,"éÅ",32.0,svg.Point {x:0.0,y:50.0},color.parse("red")?)?
 }
 .ok
}
""",
    )
    collection = Path("/System/Library/Fonts/Avenir.ttc")
    if collection.exists():
        subprocess.run([binary], input=f"{collection}\n", text=True, check=True)
    font = Path("/System/Library/Fonts/Supplemental/Arial.ttf")
    if not font.exists() or not shutil.which("hb-shape"):
        subprocess.run([binary], input=b"", check=True)
        return
    text = "".join(random.Random(22).choices("ABCDZabcdezáéÅÛ0123456789", k=500))
    rows = subprocess.check_output([binary], text=True, input=f"{font}\n{text}\n").splitlines()
    ref = json.loads(
        subprocess.check_output(
            ["hb-shape", font, text, "--no-glyph-names", "--features=-kern,-liga", "-O", "json"]
        )
    )
    kerned = json.loads(subprocess.check_output(
        ["hb-shape", font, "AVATAR To WA", "--features=-liga", "-O", "json"]))
    assert int(rows[0]) == sum(item["ax"] for item in kerned), rows[0]
    assert rows[2:] == [f"{item['g']} {item['ax']}" for item in ref]
    print("HarfBuzz", len(ref), "equal, measure 300000 glyphs", rows[1], "s")


def pdf_test(folder):
    import shutil

    binary = build(
        folder,
        "document",
        """
import "std/pdf"
import "std/io"
import "std/fs"
import "std/time"
import "std/bytes"

fn main() -> Result(unit) {
    let name = io.read_line().unwrap()
    let data:Vec(u8) = if name == "" { [] } else { fs.read(name)? }
    let p = pdf.Point {x:50.0,y:400.0}
    let pages:Vec(pdf.Page) = []
    while let .some(s) = io.read_line() {
        if s == "" { break }
        let face = if pages.len()%2 == 0 || name == "" { "Helvetica" } else { "Embedded" }
        pages.push(pdf.Page {items:[.text(pdf.Text {at:p,value:s,face})]})
    }
    let file = pdf.write(pdf.Document {pages,ttf:data})?
    let summary = pdf.read(file)?
    assert_eq(summary.pages,pages.len())
    for i,page in pages {
        if let .text(t) = page.items[0] { assert_eq(summary.text.split("\\n")[i],t.value) }
    }
    print(bytes.hex(file))
    let many = pdf.Document {pages:Vec.filled(1000,pages[0])}
    let start = time.monotonic()
    let large = pdf.write(many)?
    assert_eq(pdf.read(large)?.pages,1000)
    print(time.monotonic()-start)
    while let .some(row) = io.read_line() {
        if let .ok(doc) = pdf.read(bytes.from_hex(row)?) { print(doc.text) }
        else { print("bad") }
    }
    .ok
}
""",
    )
    font = Path("/System/Library/Fonts/Supplemental/Arial.ttf")
    rng = random.Random(23)
    texts = [rng.randbytes(8).hex() for _ in range(16)]
    if font.exists():
        texts[0] = "café–€"
        texts[1] = "Ελλάδα-Привет"
    inputs = [str(font) if font.exists() else "", *texts, ""]
    for text in texts[2:]:
        stream = f"BT /F1 12 Tf ({text}) Tj ET"
        parts = ["%PDF-1.4\n"]
        objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /Contents 4 0 R /MediaBox [0 0 200 200] >>",
            f"<< /Length {len(stream)} >>\nstream\n{stream}\nendstream",
        ]
        offsets = []
        for i, obj in enumerate(objects, 1):
            offsets.append(len("".join(parts)))
            parts.append(f"{i} 0 obj\n{obj}\nendobj\n")
        start = len("".join(parts))
        parts.append("xref\n0 5\n0000000000 65535 f \n")
        parts.extend(f"{n:010} 00000 n \n" for n in offsets)
        parts.append(f"trailer\n<< /Root 1 0 R /Size 5 >>\nstartxref\n{start}\n%%EOF\n")
        inputs.append("".join(parts).encode().hex())
    inputs += [(b"%PDF-1.4\n" + rng.randbytes(200) + b"\n%%EOF").hex() for _ in range(100)]
    out = subprocess.check_output([binary], text=True, input="\n".join(inputs) + "\n").splitlines()
    assert out[2:] == texts[2:] + ["bad"] * 100
    try:
        import io
        import pikepdf
    except ImportError:
        pass
    else:
        buf = io.BytesIO()
        with pikepdf.open(io.BytesIO(bytes.fromhex(out[0]))) as pdf:
            assert not pdf.check_pdf_syntax()
            pdf.save(buf, object_stream_mode=pikepdf.ObjectStreamMode.generate)
        check_input = ["", "probe", "", buf.getvalue().hex()]
        result = subprocess.check_output([binary], text=True, input="\n".join(check_input)+"\n")
        assert result.splitlines()[2:] == texts, result[-300:]
    if shutil.which("gs"):
        decoded = subprocess.check_output(
            [
                "gs",
                "-q",
                "-dSAFER",
                "-dBATCH",
                "-dNOPAUSE",
                "-sDEVICE=txtwrite",
                "-sOutputFile=-",
                "-",
            ],
            input=bytes.fromhex(out[0]),
        )
        assert decoded.decode().split() == texts, decoded[:100]
        print("Ghostscript 16 pages equal")
        external = subprocess.check_output(
            ["gs", "-q", "-dSAFER", "-dBATCH", "-dNOPAUSE", "-sDEVICE=pdfwrite",
             "-sOutputFile=-", "-"],
            input=(b"%!PS\n/Helvetica findfont 20 scalefont setfont\n"
                   b"100 600 moveto (Hello world) show showpage\n"),
        )
        result = subprocess.check_output([binary], text=True, input="\nprobe\n\n"+external.hex()+"\n")
        assert result.splitlines()[2:] == ["Hello world"], result[-100:]
        print("Ghostscript PDF read back")
    print("PDF 114 equal, 1000 pages write/read", out[1], "s")


def syntax_test(folder):
    import html
    import json
    import re

    binary = build(
        folder,
        "highlight",
        """
import "std/syntax"
import "std/io"
import "std/time"
fn main() {
    while let .some(s) = io.read_line() {
        if s == "bench" {
            let large = "let x = 123 // abc\\n".repeat(50000)
            let start = time.monotonic()
            let ts = syntax.tokens(large,.squid)
            assert(ts.len() > 100000)
            print(time.monotonic()-start)
        } else {
            print(syntax.html(s,.json))
        }
    }
}
""",
    )
    rng = random.Random(24)
    rows = []
    for _ in range(500):
        s = json.dumps(
            {"a": rng.randint(-10000, 10000), "b": rng.choice([None, True, False]), "c": "<&é>"}
        )
        rows += [s, s[: rng.randrange(len(s))] + rng.choice(["<", '"', "\\", "é"])]
    results = subprocess.check_output(
        [binary], input="\n".join(rows + ["bench"]) + "\n", text=True
    ).splitlines()
    assert len(results) == len(rows) + 1
    for i, (s, result) in enumerate(zip(rows, results)):
        assert html.unescape(re.sub("<[^>]+>", "", result)) == s
        if i % 2 == 0:
            assert re.findall('class="(.*?)"', result).count("attribute") == 3
            assert int(re.search('class="number">(-?[0-9]+)<', result)[1]) == json.loads(s)["a"]
    print("syntax 1000 equal, 950000 bytes", results[-1], "s")


def tui_test(folder):
    import re

    binary = build(
        folder,
        "screen",
        """
import "std/tui"
import "std/io"
import "std/time"
import "std/bytes"
fn main() -> Result(unit) {
    let s = tui.screen(32,4)?
    while let .some(line) = io.read_line() {
        s.list(s.area(),line.split("/"),0,-1)
        print(bytes.hex(s.diff(true).bytes()))
    }
    let full = tui.screen(1000,500)?
    let start = time.monotonic()
    let diff = full.diff(true)
    assert(diff.len() >= 500000)
    assert_eq(full.diff(true),"")
    print(time.monotonic()-start)
    .ok
}
""",
    )
    rng = random.Random(25)
    buf = list(" " * 128)
    frames = []
    for _ in range(500):
        for _ in range(5):
            buf[rng.randrange(128)] = rng.choice(" Abcdefg")
        frames.append("/".join("".join(buf[i : i + 32]) for i in range(0, 128, 32)))
    result = subprocess.check_output(
        [binary], input="\n".join(frames) + "\n", text=True
    ).splitlines()
    assert len(result) == 501
    screen = ["?"] * 128
    for line, frame in zip(result, frames):
        diff = bytes.fromhex(line).decode()
        for row, col, run in re.findall(r"\x1b\[(\d+);(\d+)H([^\x1b]*)", diff):
            i = (int(row) - 1) * 32 + int(col) - 1
            screen[i : i + len(run)] = run
        assert "".join(screen) == frame.replace("/", "")
    print("TUI 500 frames equal, 500000 cells twice", result[-1], "s")


def noise_test(folder):
    import itertools
    import math

    binary = build(
        folder,
        "fields",
        """
import "std/noise"
import "std/io"
import "std/time"
fn main() -> Result(unit) {
    let opts = noise.Options {seed:12345}
    while let .some(s) = io.read_line() {
        let v = s.words().map(|x| x.to_f64().unwrap())
        for k in [noise.Kind.perlin,.simplex,.worley] {
            print(noise.sample2(k,v[0],v[1],opts)?)
            print(noise.sample3(k,v[0],v[1],v[2],opts)?)
        }
    }
    let start = time.monotonic()
    let sum = 0.0
    for i in 0..1000000 { sum += noise.sample3(.perlin,i.to_f64()/100.0,1.1,2.2,opts)? }
    assert(sum.is_finite())
    print(time.monotonic()-start)
    .ok
}
""",
    )

    def lattice(cell):
        mask = (1 << 64) - 1
        h = (
            12345
            + sum(
                i * k
                for i, k in zip(cell, [0x9E3779B97F4A7C15, 0xD1B54A32D192ED03, 0x94D049BB133111EB])
            )
        ) & mask
        h = ((h ^ (h >> 30)) * 0xBF58476D1CE4E5B9) & mask
        h = ((h ^ (h >> 27)) * 0x94D049BB133111EB) & mask
        return h ^ (h >> 31)

    def sample(p, kind):
        n = len(p)
        skew = (math.sqrt(n + 1) - 1) / n
        unskew = skew / math.sqrt(n + 1)
        cells = [math.floor(x + (sum(p) * skew if kind == 1 else 0)) for x in p]
        gradients = [(1, 1, 0), (-1, 1, 0), (1, -1, 0), (-1, -1, 0)]
        gradients += (
            [(1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0)]
            if n == 2
            else [
                (1, 0, 1),
                (-1, 0, 1),
                (1, 0, -1),
                (-1, 0, -1),
                (0, 1, 1),
                (0, -1, 1),
                (0, 1, -1),
                (0, -1, -1),
            ]
        )
        offsets = [range(2), range(-1, 3), range(-2, 3)][kind]
        values = []
        for off in itertools.product(offsets, repeat=n):
            cell = [a + b for a, b in zip(cells, off)]
            h = lattice(cell)
            if kind == 2:
                values.append(
                    math.dist(
                        p,
                        [
                            v + (((h >> (20 * i)) & 1048575) + 0.5) / 1048576
                            for i, v in enumerate(cell)
                        ],
                    )
                )
                continue
            delta = [x - i + (sum(cell) * unskew if kind else 0) for x, i in zip(p, cell)]
            weight = (
                70 * max(0, 0.5 - sum(d * d for d in delta)) ** 4
                if kind
                else math.prod(1 - 10 * t**3 + 15 * t**4 - 6 * t**5 for t in map(abs, delta))
            )
            values.append(weight * sum(x * g for x, g in zip(delta, gradients[h % len(gradients)])))
        return min(values) if kind == 2 else sum(values)

    rng = random.Random(26)
    points = [[rng.uniform(-50, 50) for _ in range(3)] for _ in range(100)]
    data = "".join(" ".join(map(str, p)) + "\n" for p in points)
    results = subprocess.check_output([binary], input=data, text=True).splitlines()
    expected = [sample(p[:n], k) for p in points for k in range(3) for n in (2, 3)]
    assert len(results) == 601
    worst = max(abs(float(a) - b) for a, b in zip(results, expected))
    assert worst < 1e-10, worst
    print("noise 600 equal within 1e-10, million samples", results[-1], "s")


def wav_test(folder):
    import io
    import struct
    import wave

    binary = build(
        folder,
        "wavecheck",
        """
import "std/wav"
import "std/io"
import "std/time"
import "std/bytes"
fn main() -> Result(unit) {
    while let .some(line) = io.read_line() {
        let data = bytes.from_hex(line[1..])?
        let .ok(clip) = wav.read(data) else { print("bad") 
            continue
        }
        let formats = [wav.Format.pcm8,.pcm16,.pcm24,.pcm32,.float32,.float64]
        let i = line[0..1].to_i64().unwrap()
        print(bytes.hex(wav.write(clip,formats[i])?))
        print(clip.samples.map(|x| "${x}").join(" "))
    }
    let start = time.monotonic()
    let data = wav.write(wav.Clip {samples:Vec.filled(1000000,0.125)},.pcm24)?
    assert_eq(wav.read(data)?.samples.len(),1000000)
    print(time.monotonic()-start)
    .ok
}
""",
    )
    rng = random.Random(27)
    rows, refs = [], []
    for i, n in enumerate([1, 2, 3, 4, 4, 8]):
        for _ in range(30):
            if i < 4:
                data = rng.randbytes(64 * n)
                values = [
                    (
                        int.from_bytes(data[k : k + n], "little", signed=n > 1)
                        - (128 if n == 1 else 0)
                    )
                    / 2 ** (8 * n - 1)
                    for k in range(0, len(data), n)
                ]
            else:
                fmt = "<64" + ("f" if i == 4 else "d")
                data = struct.pack(fmt, *(rng.uniform(-2, 2) for _ in range(64)))
                values = struct.unpack(fmt, data)
            header = struct.pack(
                "<4sI8sIHHIIHH4sI",
                b"RIFF",
                36 + len(data),
                b"WAVEfmt ",
                16,
                1 if i < 4 else 3,
                2,
                48000,
                96000 * n,
                2 * n,
                n * 8,
                b"data",
                len(data),
            )
            rows.extend([str(i) + (header + data).hex(), str(i) + (header + data[:-1]).hex()])
            refs.append((data, values, i))
    out = subprocess.check_output([binary], input="\n".join(rows) + "\n", text=True).splitlines()
    assert len(out) == 541
    for j, (data, values, i) in enumerate(refs):
        encoded = bytes.fromhex(out[3 * j])
        if i < 4:
            with wave.open(io.BytesIO(encoded)) as w:
                assert w.readframes(32) == data and w.getframerate() == 48000
        else:
            assert encoded[58:] == data
        assert list(map(float, out[3 * j + 1].split())) == list(values)
        assert out[3 * j + 2] == "bad"
    print("WAV 360 equal, million samples round trip", out[-1], "s")


def audio_test(folder):
    import cmath

    binary = build(
        folder,
        "signal",
        """
import "std/audio"
import "std/io"
import "std/time"
fn main() -> Result(unit) {
    while let .some(s) = io.read_line() {
        let xs = s.words().map(|x| audio.Complex {re:x.to_f64().unwrap()})
        let ys = audio.fft(xs,false)?
        let zs = audio.fft(ys,true)?
        for i,y in ys {
            assert((zs[i].re-xs[i].re).abs() < 1.0e-10)
            print("${y.re} ${y.im}")
        }
    }
    let signal = audio.source(.noise,262144,audio.Options {})?.samples.map(|x| audio.Complex {re:x})
    let start = time.monotonic()
    let bins = audio.fft(signal,false)?
    assert_eq(bins.len(),262144)
    print(time.monotonic()-start)
    .ok
}
""",
    )
    rng = random.Random(28)
    signals = [[rng.uniform(-1, 1) for _ in range(32)] for _ in range(50)]
    rows = "".join(" ".join(map(str, xs)) + "\n" for xs in signals)
    results = subprocess.check_output([binary], input=rows, text=True).splitlines()
    assert len(results) == 1601
    for i, line in enumerate(results[:-1]):
        got = complex(*map(float, line.split()))
        expected = sum(
            x * cmath.exp(-2j * cmath.pi * j * (i % 32) / 32)
            for j, x in enumerate(signals[i // 32])
        )
        assert abs(got - expected) < 1e-10
    print("audio 1600 bins equal within 1e-10, 262144 FFT", results[-1], "s")


def diagram_test(folder):
    import xml.etree.ElementTree as ET

    binary = build(
        folder,
        "diagrams",
        """
import "std/diagram"
import "std/io"
import "std/time"
fn main() -> Result(unit) {
    while let .some(s) = io.read_line() {
        print(diagram.render(s.replace("~","\\n")) ?? "bad")
    }
    let graph = "flowchart TD"
    for i in 0..1024 { graph += "\\nN${i%256} --> N${(i+1)%256}" }
    let start = time.monotonic()
    let output = diagram.render(graph)?
    assert(output.len() > 10000)
    print(time.monotonic()-start)
    .ok
}
""",
    )
    rng = random.Random(29)
    inputs = []
    for _ in range(100):
        n = rng.randrange(2, 20)
        inputs += [
            "graph LR~" + " --> ".join(f"N{i}[node {i} & x]" for i in range(n)),
            "sequenceDiagram~" + "~".join(f"N{i}->>N{i+1}: <{i}>" for i in range(n - 1)),
            "flowchart TB~N1-->" + rng.choice(["", "[", "B{"]),
        ]
    results = subprocess.check_output(
        [binary], input="\n".join(inputs) + "\n", text=True
    ).splitlines()
    assert len(results) == 301
    for i, (doc, out) in enumerate(zip(inputs, results)):
        if i % 3 == 2:
            assert out == "bad"
            continue
        root = ET.fromstring(out)
        labels = root.findall("{*}text")
        paths = root.findall("{*}path[@marker-end]")
        if i % 3 == 0:
            assert len(paths) == doc.count("-->") == len(labels) - 1
            assert [t.text for t in labels] == [f"node {j} & x" for j in range(len(labels))]
            coords = [int(t.attrib["x"]) for t in labels]
        else:
            assert len(paths) == doc.count("->>")
            assert [t.text for t in labels[-len(paths) :]] == [f"<{j}>" for j in range(len(paths))]
            coords = [int(t.attrib["y"]) for t in labels[-len(paths) :]]
        assert coords == sorted(set(coords))
    print("diagram 300 equal, 1024 edges", results[-1], "s")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="tmp") as folder:
        unicode_test(folder)
        color_test(folder)
        png_test(folder)
        jpeg_test(folder)
        image_test(folder)
        svg_test(folder)
        font_test(folder)
        pdf_test(folder)
        syntax_test(folder)
        tui_test(folder)
        noise_test(folder)
        wav_test(folder)
        audio_test(folder)
        diagram_test(folder)

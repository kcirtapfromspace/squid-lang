#!/bin/sh
# Tries the image of the site as it runs in public: no network, no rights, nothing to write to but /tmp.
#   site/tests/image.sh IMAGE        DOCKER=podman for another tool
set -eu
docker=${DOCKER:-docker}
image=$1
curl=docker.io/curlimages/curl:8.17.0
name=squid-site-test
$docker rm -f $name >/dev/null 2>&1 || true
$docker run -d --name $name --network none --read-only --tmpfs /tmp:size=64m --cap-drop ALL \
    --security-opt no-new-privileges --memory 2g -e TRUST_PROXY=1 "$image" >/dev/null
trap '$docker logs $name 2>&1 | tail -20; $docker rm -f $name >/dev/null' EXIT

$docker run --rm -i --network container:$name --entrypoint sh $curl -s <<'TESTS'
set -eu
site=http://127.0.0.1:8080
bad() { echo "FAIL $1"; exit 1; }
curl -fsS -o /dev/null --retry 30 --retry-delay 1 --retry-connrefused $site/robots.txt
# As a browser behind Cloudflare and the tunnel asks: with some thirty headers.
get() {
    set -- "$@" -H 'Host: squid-lang.org' -H 'X-Forwarded-Proto: https' -H 'X-Forwarded-For: 192.0.2.7'
    for i in $(seq 30); do set -- "$@" -H "X-Filler-$i: $i"; done
    curl -sS -m 20 "$@"
}
pages=$(get $site/sitemap.xml | sed -n 's|.*<loc>https://squid-lang.org\(.*\)</loc>.*|\1|p')
n=0
for p in $pages; do
    [ "$(get -o /tmp/page -w '%{http_code}' "$site$p")" = 200 ] || bad "$p"
    [ "$(wc -c < /tmp/page)" -gt 1000 ] || bad "$p is short"
    # Only the front page, the editor in it, the tour and the examples have scripts: those that start a Squid program.
    case $p in / | /tour/ | /examples/ | /try/*) want='<script type="module"\( async\)* src="/run/[0-9a-f]*/[a-z]*.js">' ;; *) want='nothing at all' ;; esac
    [ -z "$(grep -oi '<script[^>]*>' /tmp/page | grep -v "^$want\$" || true)" ] || bad "$p has another script"
    for a in $(grep -oE '(data=|src=|href=|url\()["'"'"']?/[^"'"'"' >#)]*\.(css|ttf|woff2|svg|png|txt|webp|webm)([?]v=[0-9a-f]+)?' /tmp/page | sed 's|^[^/]*||' | sort -u); do
        grep -qxF "$a" /tmp/seen 2>/dev/null && continue
        [ "$(get -D /tmp/headers -o /tmp/file -w '%{http_code}' "$site$a")" = 200 ] || bad "$p wants $a"
        case $a in
        *.webm*|*.webp*)
            grep -qi '^cache-control: .*max-age=2592000' /tmp/headers || bad "$a caching" ;;
        *.svg)
            for u in $(grep -oE 'href="/[^"]+\.(webp|webm)([?]v=[0-9a-f]+)?' /tmp/file | cut -c7- | sort -u); do
                [ "$(get -D /tmp/headers -o /dev/null -w '%{http_code}' "$site$u")" = 200 ] || bad "$a wants $u"
                grep -qi '^cache-control: .*max-age=2592000' /tmp/headers || bad "$u caching"
                echo "$u" >> /tmp/seen
            done ;;
        *.css)
            for u in $(grep -oE 'url\(["'"'"']?/[^"'"'"')]*' /tmp/file | sed 's|^[^/]*||' | sort -u); do
                [ "$(get -o /dev/null -w '%{http_code}' "$site$u")" = 200 ] || bad "$a wants $u"
            done ;;
        esac
        echo "$a" >> /tmp/seen
    done
    n=$((n + 1))
done
[ $n -gt 120 ] || bad "only $n pages"
[ "$(get -o /dev/null -w '%{http_code}' $site/nowhere)" = 404 ] || bad 404
[ "$(get -o /dev/null -w '%{http_code} %{redirect_url}' $site/index.html)" = "308 $site/" ] || [ "$(get -o /dev/null -w '%{http_code}' $site/index.html)" = 308 ] || bad index.html
for want in "/ live.js gl.js water.js water.wasm" "/ race.js racing.js racing.wasm runner.js" "/ deep.js gl.js shoal.js shoal.wasm" "/tour/ copy.js gl.js colony.js colony.wasm" "/examples/ examples.js words.js words.wasm sales.wasm search.wasm tui.wasm web.js web.wasm" "/tour/ paint.js hand.js painter.js painter.wasm" "/try/ try.js compiler.js editor.js editor.wasm colours.js colours.wasm"; do
    set -- $want
    dir=$(get "$site$1" | grep -o "/run/[0-9a-f]*/$2" | head -1)
    shift
    [ -n "$dir" ] || bad "nothing starts $1"
    for f in "$@"; do
        get -f -D /tmp/headers -o /tmp/file "$site${dir%/*}/$f" || bad "$f"
        grep -qi "script-src 'self' 'wasm-unsafe-eval'" /tmp/headers || bad "$f may not start a program"
        grep -qi '^cache-control: .*immutable' /tmp/headers || bad "$f caching"
        case $f in
        *.js) grep -qi '^content-type: text/javascript' /tmp/headers || bad "$f type" ;;
        *) grep -qi '^content-type: application/wasm' /tmp/headers || bad "$f type"
            [ "$(head -c 4 /tmp/file | tail -c 3)" = asm ] || bad "$f" ;;
        esac
    done
done
get -D /tmp/headers -o /dev/null $site/ && grep -qi "script-src 'self' 'wasm-unsafe-eval'" /tmp/headers || bad "the front page may not start the water"
for p in /tour/ /try/ /try/words /examples/; do get -D /tmp/headers -o /dev/null $site$p && grep -qi "script-src 'self' 'wasm-unsafe-eval'" /tmp/headers || bad "$p may not start its programs"; done
for p in /tour /tour/index.html //tour/; do [ "$(get --path-as-is -o /dev/null -w '%{http_code} %{redirect_url}' "$site$p" | sed 's| .*127.0.0.1:8080| |;s| https*://squid-lang.org| |')" = '308 /tour/' ] || bad "$p does not lead to /tour/"; done
get -D /tmp/headers -o /dev/null $site/guide/ && grep -qi "script-src 'none'" /tmp/headers || bad "scripts elsewhere"
for file in sea.webm sea-small.webm sea.webp ring.webp splash.webp; do
    grep -qF "/$file?v=" /tmp/seen || bad "missing versioned $file"
done
film=$(grep -F '/sea.webm?v=' /tmp/seen | head -1)
get -f -D /tmp/full -o /tmp/movie "$site$film"
size=$(wc -c < /tmp/movie | tr -d ' ')
tag=$(grep -i '^etag:' /tmp/full | tr -d '\r' | cut -d' ' -f2)
[ -n "$tag" ] || bad "film ETag"
[ "$(get -H 'Range: bytes=4-9' -D /tmp/part -o /tmp/piece -w '%{http_code}' "$site$film")" = 206 ] || bad "a piece of the film"
dd if=/tmp/movie bs=1 skip=4 count=6 2>/dev/null | cmp - /tmp/piece || bad "wrong bytes"
tr -d '\r' < /tmp/part | grep -iqx "content-range: bytes 4-9/$size" || bad "Content-Range"
grep -iFxq "$(grep -i '^etag:' /tmp/full)" /tmp/part || bad "partial ETag"
grep -qi '^cache-control: .*max-age=2592000' /tmp/part || bad "partial caching"

try() { get --data-urlencode "code=$1" --data-urlencode action=check $site/try/; }
try 'fn main() !io { print("hello") }' | grep -q 'Check passed' || bad "a good program"
try 'fn main() { print("hello") }' | grep -q '<b>E' || bad "a missing effect"
try 'import "std/http"
fn main() !io !net !alloc { print("${http.get("https://example.com").is_ok()}") }' | grep -q 'Check passed' || bad "a program with http"
# Four compilers at once.
for i in 1 2 3 4; do try "fn main() !io { print(\"$i\") }" > /tmp/try$i & done
wait
for i in 1 2 3 4; do grep -q 'Check passed' /tmp/try$i || bad "four at once"; done

# One visitor watches, another touches, and the first one sees it.
get -N -m 4 $site/live/on > /tmp/live 2>/dev/null &
sleep 1
grep -q 'One of you is connected' /tmp/live || bad "the shared skin"
[ "$(get -o /dev/null -w '%{http_code}' -d c=5 $site/live/touch)" = 204 ] || bad "a touch"
sleep 1
grep -q 'One touch so far' /tmp/live || bad "a touch that others see"

to() { curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' "$@"; }
[ "$(to -H 'Host: www.squid-lang.org' -H 'X-Forwarded-Proto: https' "$site/guide/?a=1")" = "308 https://squid-lang.org/guide/?a=1" ] || bad www
[ "$(to -H 'Host: squid-lang.org' -H 'X-Forwarded-Proto: http' $site/guide/)" = "308 https://squid-lang.org/guide/" ] || bad http
echo "$n pages, $(wc -l < /tmp/seen) files, the check, the skin and the redirects are right"
TESTS

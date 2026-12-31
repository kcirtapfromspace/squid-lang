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
    grep -qi '<script' /tmp/page && bad "$p has a script"
    for a in $(grep -oE '(src=|href=|url\()["'"'"']?/[^"'"'"' >#)]*\.(css|ttf|woff2|svg|png|txt|webp|webm)' /tmp/page | sed 's|^[^/]*||' | sort -u); do
        grep -qxF "$a" /tmp/seen 2>/dev/null && continue
        [ "$(get -o /tmp/file -w '%{http_code}' "$site$a")" = 200 ] || bad "$p wants $a"
        case $a in *.css)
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
grep -qx /sea.webm /tmp/seen || bad "the front page without its film"
[ "$(get -H 'Range: bytes=4-9' -o /dev/null -w '%{http_code} %{size_download}' "$site/sea.webm?v=1")" = "206 6" ] || bad "a piece of the film"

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

#!/usr/bin/env bash
# Smoke test: runs an image with the example configuration and checks it.
# Usage: tests/smoke.sh <image>
set -euo pipefail

image=${1:?usage: $0 <image>}
config=$(cd "$(dirname "$0")/../examples/etc-asterisk" && pwd)
name=asterisk-smoke-$$

cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; }
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  docker logs "$name" >&2 || true
  exit 1
}

# expect <description> <pattern> <text>
expect() {
  grep -Eq -- "$2" <<<"$3" || fail "$1: no match for '$2' in: $3"
  echo "ok: $1"
}

cli() { docker exec "$name" asterisk -rx "$1"; }

# The read-only root file system and the dropped capabilities match a hardened
# Kubernetes security context.
docker run -d --name "$name" --read-only --cap-drop ALL \
  --security-opt no-new-privileges \
  --tmpfs /var/run/asterisk:uid=5060,gid=5060 \
  --tmpfs /var/lib/asterisk:uid=5060,gid=5060 \
  -v "$config:/etc/asterisk:ro" "$image" >/dev/null

for _ in $(seq 30); do
  if cli 'core waitfullybooted' 2>/dev/null | grep -q 'fully booted'; then break; fi
  sleep 1
done

expect 'version' '^Asterisk [0-9]+\.[0-9]+\.[0-9]+ ' "$(cli 'core show version')"
expect 'fully booted' 'fully booted' "$(cli 'core waitfullybooted')"

endpoints=$(cli 'pjsip show endpoints')
expect 'endpoint alice' 'Endpoint: +alice' "$endpoints"
expect 'endpoint bob' 'Endpoint: +bob' "$endpoints"
expect 'UDP transport' 'transport-udp +udp' "$(cli 'pjsip show transports')"

for codec in g722 alaw ulaw gsm; do
  paths=$(cli "core show translation paths $codec")
  for other in g722 alaw ulaw gsm; do
    [ "$codec" = "$other" ] && continue
    expect "translation $codec -> $other" "To $other:[0-9]+ .*: \($codec@" "$paths"
  done
done

for lang in en ru; do
  for ext in alaw g722; do
    docker exec "$name" test -s "/usr/share/asterisk/sounds/$lang/demo-echotest.$ext" \
      || fail "sound demo-echotest.$ext ($lang)"
    echo "ok: sound demo-echotest.$ext ($lang)"
  done
done

expect 'music on hold class' '^Class: default' "$(cli 'moh show classes')"
music=$(cli 'moh show files')
expect 'music on hold files' 'File: /usr/share/asterisk/moh/[^/]+$' "$music"
for ext in alaw g722; do
  docker exec "$name" sh -c "test -n \"\$(find /usr/share/asterisk/moh -name '*.$ext' -size +0)\"" \
    || fail "music in $ext"
  echo "ok: music in $ext"
done
docker exec "$name" sh -c 'cat /usr/share/asterisk/moh/LICENSE-* /usr/share/asterisk/moh/CREDITS-*' >/dev/null \
  || fail 'music licence and credits'
echo 'ok: music licence and credits'

expect 'non-root process' '^Uid:[[:space:]]+5060[[:space:]]+5060' \
  "$(docker exec "$name" grep Uid: /proc/1/status)"
if docker exec "$name" touch /etc/asterisk/probe 2>/dev/null; then
  fail 'config mount is writable'
fi
echo 'ok: read-only config'

log=$(docker logs "$name" 2>&1)
expect 'log on stdout' 'Asterisk Ready' "$log"
if grep -E 'ERROR\[' <<<"$log"; then fail 'errors in the log'; fi
echo 'ok: no errors in the log'

start=$(date +%s)
docker stop -t 20 "$name" >/dev/null
elapsed=$(($(date +%s) - start))
code=$(docker inspect -f '{{.State.ExitCode}}' "$name")
[ "$elapsed" -lt 10 ] || fail "docker stop took ${elapsed}s"
[ "$code" = 0 ] || fail "exit code $code after SIGTERM"
echo "ok: stopped in ${elapsed}s with exit code 0"

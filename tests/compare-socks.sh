#!/opt/bin/sh
# Optional Keenetic smoke test. Both paths use the same local Hysteria client.
set -eu
umask 077
bin=${1:?pass a verified sing-box binary}
netstat -lnt | grep -q '127.0.0.1:11888 ' || exit 1
netstat -lnt | grep -q '127.0.0.1:10812 ' || exit 1
if netstat -lnt | grep -q ':15081 '; then exit 1; fi
dir=$(mktemp -d /opt/tmp/kox-ab.XXXXXX)
pid=''
cleanup() {
  if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; fi
  rm -rf "$dir"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
cat > "$dir/test.json" <<'JSON'
{"log":{"disabled":true},"inbounds":[{"type":"socks","listen":"127.0.0.1","listen_port":15081}],"outbounds":[{"type":"socks","server":"127.0.0.1","server_port":11888,"version":"5"}]}
JSON
export GOMEMLIMIT=40MiB GOMAXPROCS=2
"$bin" check -c "$dir/test.json"
"$bin" run -c "$dir/test.json" > "$dir/runtime.log" 2>&1 &
pid=$!
sleep 2
kill -0 "$pid"
for port in 10812 15081 15081 10812 10812 15081 15081 10812; do
  /opt/bin/curl -q --noproxy '' --proxy "socks5h://127.0.0.1:$port" --cacert /opt/etc/ssl/cert.pem -fsSI --max-time 7 -o /dev/null -w "$port %{http_code} %{time_total}\n" https://github.com/
done
for p in "$(pgrep -x xray | head -1)" "$pid"; do
  grep -E '^Name:|^VmRSS:' "/proc/$p/status"
done

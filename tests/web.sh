#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
. ./kox-lib.sh
KOX_FULL_TUNNEL_FILE="$tmpdir/full"
KOX_BYPASS_LAN_FILE="$tmpdir/bypass"
kox_bypass_flush_lan_conntrack(){ :; }
kox_full_tunnel_apply(){ :; }
pc=192.168.1.23
echo "$pc" > "$KOX_BYPASS_LAN_FILE"
kox_full_tunnel_add "$pc"
[ ! -s "$KOX_BYPASS_LAN_FILE" ]
[ "$(cat "$KOX_FULL_TUNNEL_FILE")" = "$pc" ]
kox_full_tunnel_del "$pc"
[ ! -s "$KOX_FULL_TUNNEL_FILE" ]
printf '%s\n' "$pc" 192.168.1.230 "$pc" > "$KOX_FULL_TUNNEL_FILE"
kox_full_tunnel_del "$pc"
[ "$(cat "$KOX_FULL_TUNNEL_FILE")" = 192.168.1.230 ]
sed -n '/^web_attach() {/,/^}/p' kox-dns.sh > "$tmpdir/attach"
. "$tmpdir/attach"
nat(){
 case "$1" in
 -C) [ -f "$tmpdir/linked" ] ;;
 -nL) printf '%s\n' '1 RETURN' '2 REDIRECT tcp dpt:443 redir ports 10808' ;;
 -I) echo "$*" >> "$tmpdir/linked" ;;
 esac
}
web_attach
web_attach
[ "$(cat "$tmpdir/linked")" = "-I XRAY_REDIRECT 2 -j KOX_WEB" ]
echo "Web routing and last entry OK"
# Exercise the real CLI flow without touching the host firewall or DNS.
export LAB="$tmpdir"
mkdir -p "$LAB/etc/kox-dns" "$LAB/etc/xray" "$LAB/sbin"
echo auto > "$LAB/etc/kox-dns/mode"
cat > "$LAB/sbin/kox-dnsd" <<'STUB'
#!/bin/sh
if [ "$1" = health ]; then echo cloudflare > "$LAB/tmp/kox-dns/resolver"; fi
exit 0
STUB
chmod +x "$LAB/sbin/kox-dnsd"
cat > "$LAB/stubs" <<'STUB'
running(){ p=99999999; return 0; }
kill(){ :; }
sleep(){ :; }
jq(){ return 1; }
ndmc(){ echo 'dns_server = 1.1.1.1 .'; }
ip(){
  case "$2" in
    addr) echo 'inet 192.168.1.1/24' ;;
    route) echo "$4 dev br0 src 192.168.1.1" ;;
  esac
}
netstat(){ echo 'tcp :::10811 LISTEN'; }
iptables(){
  echo "$*" >> "$LAB/calls"
  case " $* " in
    *" -D "*|*" -C "*) return 1 ;;
    *" -nL XRAY_REDIRECT "*) echo '8 REDIRECT tcp dpt:443 redir ports 10808' ;;
  esac
  return 0
}
STUB
sed -e 's|/opt/|$LAB/|g;s|/tmp/|$LAB/tmp/|g' -e '/^case "$cmd" in/i\
. "$LAB/stubs"
' kox-dns.sh > "$LAB/dns"
for bad in 10.1.2.3 192.168.1.256 192.168.1.0 192.168.1.2/24 192.168.1.01; do
  if sh "$LAB/dns" web "$bad"; then exit 1; fi
done
sh "$LAB/dns" web "$pc" >/dev/null
grep -q -- '-I XRAY_REDIRECT 8 -j KOX_WEB' "$LAB/calls"
[ "$(cat "$LAB/etc/kox-dns/web")" = "$pc" ]
grep -q "^v4/$pc/" "$LAB/tmp/kox-dns/args"
sh "$LAB/dns" web off >/dev/null
[ ! -e "$LAB/etc/kox-dns/web" ]
grep -q '^v4//' "$LAB/tmp/kox-dns/args"
grep -q -- '-D XRAY_REDIRECT -j KOX_WEB' "$LAB/calls"
echo 'Web CLI on/off OK'

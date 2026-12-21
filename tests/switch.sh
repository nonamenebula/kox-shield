#!/bin/sh
# Exercise the real switch loop with isolated paths and fake service commands.
set -e
cd "$(dirname "$0")/.."
umask 077
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
sed -n '/^kox_switch_auto() {/,/^}/p' kox-cli.sh | sed 's|/opt/tmp/|/tmp/|g;s|/tmp/|$root/|g;s|/opt/sbin/xray|fake_xray|g' > "$root/loop"
. "$root/loop"
KOX_SUB_URL=fixture
CONF="$root/xray"; KOXCONF="$root/settings"; HYSTERIA_CONF="$root/hy"
XRAY_INIT=restart_mock
load_conf() { KOX_SERVER=primary; KOX_PROTO=hysteria2; }
kox_populate_auto_servers_file() { printf '%s\n' primary backup > "$root/kox-auto-servers.txt"; }
kox_prioritize_backup_server() { :; }
uri_host() { echo "$1"; }
uri_port() { echo 443; }
uri_proto() { echo hysteria2; }
kox_decode_remark() { echo "$1"; }
kox_apply_server_uri() { for f in "$CONF" "$KOXCONF" "$HYSTERIA_CONF"; do echo "$1" > "$f"; done; }
fake_xray() { :; }
killall() { :; }
sleep() { :; }
kox_xray_start() { :; }
pgrep() { :; }
netstat() { echo ':10808 '; }
kox_vpn_probe() { return "$result"; }
kox_hysteria_start() { :; }
restart_mock() { touch "$root/restarted"; }
fail() { :; }
kox_apply_server_uri primary
result=1
if kox_switch_auto --quiet; then exit 1; fi
test -f "$root/restarted"
for f in "$CONF" "$KOXCONF" "$HYSTERIA_CONF"; do grep -qx primary "$f"; done
result=0
kox_switch_auto --quiet >/dev/null
for f in "$CONF" "$KOXCONF" "$HYSTERIA_CONF"; do grep -qx backup "$f"; done
echo 'switch and restore OK'
KOX_PREFERRED_HOST=other
if kox_switch_auto --quiet --preferred; then exit 1; fi
KOX_PREFERRED_HOST=backup
kox_switch_auto --quiet --preferred >/dev/null
echo 'preferred target OK'

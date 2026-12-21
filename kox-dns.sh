#!/bin/sh
# KOX DNS uses a separate loopback listener. Never replace Keenetic on :53.
PATH=/opt/sbin:/opt/bin:/sbin:/usr/sbin:/usr/bin:/bin
export PATH SSL_CERT_FILE=/opt/etc/ssl/cert.pem GOMEMLIMIT=24MiB GOMAXPROCS=2
umask 077
D=/opt/etc/kox-dns
R=/tmp/kox-dns
BIN=/opt/sbin/kox-dnsd
CFG=/opt/etc/xray/config.json
mkdir -p "$D" "$R" || exit 1
mode=$(cat "$D/mode" 2>/dev/null || echo off)
policy=$(cat "$D/policy" 2>/dev/null || echo availability)
cmd=${1:-status}
running() {
  p=$(cat "$R/pid" 2>/dev/null)
  [ -n "$p" ] && [ "$(cat "/proc/$p/comm" 2>/dev/null)" = kox-dnsd ]
}
status() {
  echo "Режим $mode / $policy"
  if running && iptables -w -C OUTPUT -j KOX_DNS_GUARD 2>/dev/null && iptables -w -t nat -C PREROUTING -j KOX_DNS_LAN 2>/dev/null && [ "$(cat "$R/health" 2>/dev/null)" != "Сбой защищённого DNS" ] && iptables -w -t nat -C OUTPUT -j KOX_DNS_OUT 2>/dev/null; then
    echo "DoH IPv4 · $(cat "$R/resolver" 2>/dev/null || echo ожидание)"
    if [ -f "$R/failed" ]; then echo "Проверка DNS не прошла, ожидается повтор"; fi
    [ ! -s "$R/full" ] || echo "Full · $(cat "$R/full")"
  elif [ "$mode" = off ]; then echo "Штатный DNS"
  else echo "Внимание — защита не подтверждена"; fi
}
case "$cmd" in
  status) status; exit ;;
  test) running || { echo "DNS выключен"; exit 1; }
    exec "$BIN" test 127.0.0.1:5053 youtube.com whatsapp.com telegram.org github.com wikipedia.org kox.nonamenebula.ru ;;
  tick|start|hook) [ "$mode" != off ] || exit 0 ;;
  on|auto|vpn|direct|cloudflare|google|quad9|restore|off|stop|strict|availability|flush) ;;
  *) echo "kox dns auto|direct|vpn|cloudflare|google|quad9|status|test|strict|availability|flush|restore"; exit 2 ;;
esac
mkdir "$R/lock" 2>/dev/null || {
  old=$(cat "$R/lock/pid" 2>/dev/null)
  [ -n "$old" ] && [ ! -d "/proc/$old" ] || exit 1
  rm -f "$R/lock/pid"; rmdir "$R/lock" && mkdir "$R/lock" || exit 1
}
echo $$ > "$R/lock/pid"
trap 'rm -f "$R/lock/pid"; rmdir "$R/lock"' EXIT
trap 'exit 1' INT TERM
nat() { iptables -w -t nat "$@"; }
detach() {
  while nat -D "$1" -j "$2" 2>/dev/null; do :; done
  nat -F "$2" 2>/dev/null; nat -X "$2" 2>/dev/null || :
}
clear_rules() {
  while iptables -w -D OUTPUT -j KOX_DNS_GUARD 2>/dev/null; do :; done
  iptables -w -F KOX_DNS_GUARD 2>/dev/null
  iptables -w -X KOX_DNS_GUARD 2>/dev/null || :
  detach PREROUTING KOX_DNS_LAN
  detach OUTPUT KOX_DNS_OUT
  "$BIN" reset-dns >/dev/null 2>&1 || :
  while iptables -w -t mangle -D KOX_UDP -p udp --dport 53 -j KOX_DNS_SKIP 2>/dev/null; do :; done
  iptables -w -t mangle -F KOX_DNS_SKIP 2>/dev/null
  iptables -w -t mangle -X KOX_DNS_SKIP 2>/dev/null || :
}
stop_proxy() {
  if running; then kill "$p"; sleep 1; fi
  rm -f "$R/pid" "$R/resolver" "$R/full" "$R/args"
}
case "$cmd" in
  restore|off|stop)
    [ "$cmd" = stop ] || echo off > "$D/mode"
    clear_rules; stop_proxy; rm -f "$R/failed" "$R/last-ok" "$R/health" "$R/event"; echo "Штатный DNS восстановлен"; exit 0 ;;
  strict|availability)
    policy=$cmd; echo "$cmd" > "$D/policy" || exit 1
    [ "$mode" != off ] || exit 0
    cmd=tick ;;
  on) mode=auto ;;
  auto|direct|vpn|cloudflare|google|quad9) mode=$cmd ;;
  flush) [ "$mode" != off ] || exit 1
    rm -f "$R/rules"; echo "Сброс соединений KOX DNS. Системный кеш сохраняется." ;;
esac
[ -x "$BIN" ] || { echo "Не установлен kox-dnsd"; exit 1; }
lan=$(ip -4 addr show br0 | awk '/inet / {split($2,a,"/");print a[1];exit}')
[ -n "$lan" ] || exit 1
proxy=
clients=
if [ ! -f /tmp/kox-vpn-off ]; then
  if jq -e '.outbounds[]|select(.tag=="kox-proxy" and .protocol=="socks" and .settings.servers[0].address=="127.0.0.1" and .settings.servers[0].port==11888)' "$CFG" >/dev/null 2>&1; then
    proxy=127.0.0.1:11888
  elif jq -e '.inbounds[]|select(.tag=="kox-dns-vpn" and .port==10812)' "$CFG" >/dev/null 2>&1; then
    proxy=127.0.0.1:10812
  fi
  clients=$(awk '/^192\.168\.[0-9]+\.[0-9]+([ \t]|$)/ {print $1}' /opt/etc/xray/full-tunnel.txt 2>/dev/null | sort -u | tr '\n' ',' | sed 's/,$//')
fi
upstream=$(ndmc -c 'show dns-proxy' | awk '$1=="dns_server" && $4=="." && $3~/^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && $3!~/^127\./ {print $3}' | sort -u)
[ -n "$upstream" ] || { echo "Нет IPv4 DNS Keenetic"; exit 1; }
wan=$(ip -4 route get "${upstream%%[[:space:]]*}" 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="src") print $(i+1)}')
if [ "$policy" = strict ]; then export KOX_DNS_REQUIRE_VPN=1; else export KOX_DNS_REQUIRE_VPN=0; fi
args="v3/$policy/$mode/$proxy/$lan/$clients/$wan"
if [ "$mode" = vpn ] && [ -z "$proxy" ] && [ "$cmd" = vpn ]; then
  echo "Нет доступного VPN для DNS"; exit 1
fi
if [ "$cmd" = hook ]; then
  running && [ "$(cat "$R/args" 2>/dev/null)" = "$args" ] || exit 0
elif ! running || [ "$(cat "$R/args" 2>/dev/null)" != "$args" ]; then
  stop_proxy
  trap '' HUP
  "$BIN" serve "$mode" "$proxy" "$lan" "$clients" "$R" </dev/null >"$R/log" 2>&1 &
  echo $! > "$R/pid"
  echo "$args" > "$R/args"
  sleep 1
fi
event() {
  if [ "$(cat "$R/health" 2>/dev/null)" != "$1" ]; then
    [ ! -s "$R/health" ] || echo "$1" > "$R/event"
    echo "$1" > "$R/health"
  fi
}
if [ "$cmd" != hook ]; then
  if ! running || ! "$BIN" health 127.0.0.1:5053; then
    if [ "$cmd" != tick ] && [ "$cmd" != start ]; then
      previous=$(cat "$D/mode" 2>/dev/null || echo off)
      clear_rules; stop_proxy
      rm -f "$R/lock/pid"; rmdir "$R/lock"; trap - EXIT
      if [ "$previous" != off ]; then "$0" start >/dev/null 2>&1 || :; fi
      echo "Режим недоступен. Восстановлен предыдущий выбор"; exit 1
    fi
    if [ "$cmd" = tick ] && running && [ ! -f "$R/failed" ]; then
      date +%s > "$R/failed"
      event "Повторная проверка DNS через минуту"
      exit 1
    fi
    event "Сбой защищённого DNS"
    if [ "$policy" != strict ]; then
      clear_rules
    fi
    echo "Ошибка DoH. Проверьте kox dns status"; exit 1
  fi
  rm -f "$R/failed"
  date +%s > "$R/last-ok"
fi
skip_udp() {
  iptables -w -t mangle -S KOX_UDP >/dev/null 2>&1 || return 0
  iptables -w -t mangle -C KOX_UDP -p udp --dport 53 -j KOX_DNS_SKIP 2>/dev/null && return 0
  iptables -w -t mangle -N KOX_DNS_SKIP 2>/dev/null || iptables -w -t mangle -F KOX_DNS_SKIP || return 1
  iptables -w -t mangle -A KOX_DNS_SKIP -j ACCEPT &&
  iptables -w -t mangle -I KOX_UDP 1 -p udp --dport 53 -j KOX_DNS_SKIP
}
apply_rules() {
  clear_rules
  iptables -w -N KOX_DNS_GUARD || return 1
  nat -N KOX_DNS_OUT && nat -N KOX_DNS_LAN || return 1
  for proto in udp tcp; do
    for dst in $upstream; do
      iptables -w -A KOX_DNS_GUARD -d "$dst" -p "$proto" --dport 53 -j DROP || return 1
      nat -A KOX_DNS_OUT -d "$dst" -p "$proto" --dport 53 -j REDIRECT --to-ports 5053 || return 1
    done
    for client in $(echo "$clients"|tr ',' ' '); do
      nat -A KOX_DNS_LAN -i br0 -s "$client" -d "$lan" -p "$proto" --dport 53 -j REDIRECT --to-ports 5054 || return 1
    done
    for block in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 224.0.0.0/4; do
      nat -A KOX_DNS_LAN -d "$block" -p "$proto" --dport 53 -j RETURN || return 1
    done
    for client in $(echo "$clients"|tr ',' ' '); do
      nat -A KOX_DNS_LAN -i br0 -s "$client" -p "$proto" --dport 53 -j REDIRECT --to-ports 5054 || return 1
    done
    nat -A KOX_DNS_LAN -i br0 -p "$proto" --dport 53 -j REDIRECT --to-ports 53 || return 1
  done
  iptables -w -I OUTPUT 1 -j KOX_DNS_GUARD && nat -I OUTPUT 1 -j KOX_DNS_OUT && nat -I PREROUTING 1 -j KOX_DNS_LAN && skip_udp
}
if [ "$(cat "$R/rules" 2>/dev/null)" != "$args/$upstream" ] ||
   ! iptables -w -C OUTPUT -j KOX_DNS_GUARD 2>/dev/null ||
   ! nat -C OUTPUT -j KOX_DNS_OUT 2>/dev/null ||
   [ "$(nat -S PREROUTING | sed -n '2p')" != "-A PREROUTING -j KOX_DNS_LAN" ]; then
  apply_rules || { clear_rules; echo "Ошибка iptables"; exit 1; }
  "$BIN" reset-dns $upstream || { clear_rules; exit 1; }
  echo "$args/$upstream" > "$R/rules"
else
  skip_udp || exit 1
  if [ "$cmd" = tick ] && awk -v wan="$wan" -v list="$(echo "$upstream"|tr '\n' ' ')" '
    $3=="udp" && $6=="src="wan && $9=="dport=53" && $14=="sport=53" && index(" "list," "substr($7,5)" ") { found=1; exit }
    END {exit !found}' /proc/net/nf_conntrack; then
    "$BIN" reset-dns $upstream >/dev/null || exit 1
  fi
fi
[ "$(cat "$D/mode" 2>/dev/null)" = "$mode" ] || echo "$mode" > "$D/mode"
if [ "$cmd" != hook ]; then
  event "DNS работает через $(cat "$R/resolver")"
fi
[ "$cmd" = tick ] || [ "$cmd" = hook ] || status

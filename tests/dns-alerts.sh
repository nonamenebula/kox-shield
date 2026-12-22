#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -n '/^wd_dns_notify() {/,/^}/p' kox-watchdog.sh > "$tmp/filter"
. "$tmp/filter"
tg_notify() { echo "$1" >> "$tmp/out"; }
: > "$tmp/out"
tick() {
  echo "$1" > "$tmp/health"
  echo "$2" > "$tmp/last-ok"
  echo "$1" > "$tmp/event"
  wd_dns_notify "$tmp" auto
  test "$(wc -l < "$tmp/out")" -eq "$3"
}
good="DNS работает через"
bad="Сбой защищённого DNS"
waitmsg="Повторная проверка DNS через минуту"
tick "$good cloudflare" 1 0
tick "$good google" 2 0
tick "$waitmsg" 2 0
tick "$good vpn-cloudflare" 3 0
tick "$bad" 3 1
tick "$bad" 3 1
tick "$good google" 4 1
tick "$good cloudflare" 5 1
tick "$bad" 5 1
tick "$good cloudflare" 6 1
wd_dns_notify "$tmp" auto
tick "$good google" 7 1
echo 8 > "$tmp/last-ok"
wd_dns_notify "$tmp" auto
test "$(wc -l < "$tmp/out")" -eq 2
tick "$good quad9" 9 2
tick "$bad" 9 3
wd_dns_notify "$tmp" off
tick "$good google" 10 3
test ! -f "$tmp/alert-open"
echo 'DNS alerts OK'

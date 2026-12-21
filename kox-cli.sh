#!/bin/sh
# KOX Shield Management Console
# https://kox.nonamenebula.ru | t.me/PrivateProxyKox
PATH=/opt/sbin:/opt/bin:/sbin:/usr/sbin:/usr/bin:/bin
export PATH

KOX_VERSION="2026.12.22.38"

KOX_LIB="/opt/etc/kox-lib.sh"
[ -f "$KOX_LIB" ] || KOX_LIB="$(dirname "$0")/kox-lib.sh"
[ -f "$KOX_LIB" ] && . "$KOX_LIB"

CONF="/opt/etc/xray/config.json"
KOXCONF="/opt/etc/xray/kox.conf"
ERRLOG="/opt/var/log/xray-err.log"
ACCLOG="/opt/var/log/xray-acc.log"
BACKUP_DIR="/opt/etc/xray/backups"
XRAY_INIT="/opt/etc/init.d/S24xray"
BOT_INIT="/opt/etc/init.d/S90kox-bot"
HYSTERIA_BIN="/opt/sbin/hysteria"
HYSTERIA_UPSTREAM="2.14.1"
HYSTERIA_CONF="/opt/etc/hysteria/client.yaml"
HYSTERIA_INIT="/opt/etc/init.d/S25hysteria"
HYSTERIA_SOCKS_PORT="11888"
PROXY_TAG="kox-proxy"
DOMAIN_MARKER="kox-custom-marker"
IP_MARKER="192.0.2.255/32"

R=$(printf '\033[0;31m'); G=$(printf '\033[0;32m'); Y=$(printf '\033[0;33m')
C=$(printf '\033[0;36m'); W=$(printf '\033[1;37m'); N=$(printf '\033[0m')

ok()   { printf " ${G}✓${N}  %s\n" "$*"; }
fail() { printf " ${R}✗${N}  %s\n" "$*"; }
info() { printf " ${C}•${N}  %s\n" "$*"; }
warn() { printf " ${Y}!${N}  %s\n" "$*"; }
sep()  { printf "${C}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${N}\n"; }

# ── Xray: лимит fd и патч S24xray (BusyBox-совместимо) ─────────────────
kox_xray_ulimit() { ulimit -n 65535 2>/dev/null || true; }

kox_xray_start() {
  kox_xray_ulimit
  if [ -x "$XRAY_INIT" ]; then
    "$XRAY_INIT" start 2>/dev/null
  else
    /opt/sbin/xray -config "$CONF" >> "$ERRLOG" 2>&1 &
  fi
}

# ── Protocol-agnostic URI (kox-lib.sh) + hysteria/xray helpers ─────────

# Write hysteria client.yaml — kox_hysteria_write_conf() in kox-lib.sh

kox_hysteria_start() {
  type kox_hysteria_ensure_wan_bind >/dev/null 2>&1 && kox_hysteria_ensure_wan_bind "$HYSTERIA_CONF"
  _try=0
  while [ "$_try" -lt 3 ]; do
    if [ -x "$HYSTERIA_INIT" ]; then
      "$HYSTERIA_INIT" restart >/dev/null 2>&1
    else
      killall hysteria 2>/dev/null; sleep 1
      "$HYSTERIA_BIN" client -c "$HYSTERIA_CONF" >> /opt/var/log/hysteria.log 2>&1 &
    fi
    _w=0
    while [ "$_w" -lt 8 ]; do
      if type kox_hysteria_alive >/dev/null 2>&1 && kox_hysteria_alive "$HYSTERIA_SOCKS_PORT"; then
        return 0
      fi
      # FATAL выходит сразу — не ждать пустой порт
      if [ "$_w" -ge 2 ] && ! pgrep -f hysteria >/dev/null 2>&1; then
        break
      fi
      sleep 1
      _w=$((_w + 1))
    done
    _try=$((_try + 1))
    sleep 1
  done
  return 1
}

kox_hysteria_stop() {
  [ -x "$HYSTERIA_INIT" ] && "$HYSTERIA_INIT" stop >/dev/null 2>&1
  killall hysteria 2>/dev/null
}

# Перезапуск Xray после правки config.json; в режиме HY2 проверяет hysteria.
kox_reload_config() {
  load_conf
  kox_xray_ulimit
  "$XRAY_INIT" restart >/dev/null 2>&1 || return 1
  if [ "${KOX_PROTO:-vless}" = "hysteria2" ]; then
    sleep 1
    pgrep -f hysteria >/dev/null 2>&1 && \
      netstat -ln 2>/dev/null | grep -q ":${HYSTERIA_SOCKS_PORT} " && return 0
    kox_hysteria_start
    sleep 1
  fi
  return 0
}

# Rebuild the kox-proxy outbound (by tag) as a socks outbound -> hysteria client.
kox_proxy_set_socks() {
  local TMP=/tmp/kox-proxy-socks.json
  jq --argjson port "$HYSTERIA_SOCKS_PORT" --arg tag "$PROXY_TAG" '
    .outbounds = [.outbounds[] |
      if .tag == $tag then
        {tag: $tag, protocol: "socks",
         settings: {servers: [{address: "127.0.0.1", port: ($port|tonumber)}]}}
      else . end ]
  ' "$CONF" > "$TMP" 2>/dev/null
  [ -s "$TMP" ] && mv "$TMP" "$CONF"
}

# Rebuild the kox-proxy outbound (by tag) as a native vless/Reality outbound.
kox_proxy_set_vless() {
  local ADDR="$1" PORT="$2" UUID="$3" FLOW="$4" SNI="$5" PBK="$6" SID="$7" FP="$8" SPX="$9"
  local TMP=/tmp/kox-proxy-vless.json
  jq --arg tag "$PROXY_TAG" --arg addr "$ADDR" --argjson port "${PORT:-443}" \
     --arg uuid "$UUID" --arg flow "$FLOW" --arg sni "${SNI:-www.google.com}" \
     --arg pbk "$PBK" --arg sid "$SID" --arg fp "${FP:-chrome}" --arg spx "${SPX:-/}" '
    .outbounds = [.outbounds[] |
      if .tag == $tag then
        {tag: $tag, protocol: "vless",
         settings: {vnext: [{address: $addr, port: ($port|tonumber),
           users: [{id: $uuid, encryption: "none", flow: $flow}]}]},
         streamSettings: {network: "tcp", security: "reality",
           realitySettings: {serverName: $sni, publicKey: $pbk,
             shortId: $sid, fingerprint: $fp, spiderX: $spx}}}
      else . end ]
  ' "$CONF" > "$TMP" 2>/dev/null
  [ -s "$TMP" ] && mv "$TMP" "$CONF"
}

# kox.conf setter — kox_conf_set() in kox-lib.sh
_kox_conf_set() { kox_conf_set "$1" "$2" "$KOXCONF"; }

# Apply a subscription URI (vless or hysteria2) to the active config.
# Updates kox-proxy outbound + kox.conf (KOX_PROTO and fields). Does NOT restart.
kox_apply_server_uri() {
  local URI="$1"
  local HOST PORT REM
  HOST=$(uri_host "$URI"); PORT=$(uri_port "$URI"); [ -z "$PORT" ] && PORT=443
  _kox_conf_set KOX_SERVER "$HOST"
  _kox_conf_set KOX_PORT   "$PORT"
  if uri_is_hy "$URI"; then
    local AUTH SNI
    AUTH=$(uri_userinfo "$URI"); SNI=$(uri_qparam "$URI" sni)
    kox_hysteria_write_conf "$URI"
    # Set KOX_PROTO BEFORE starting hysteria — S25hysteria gates on it.
    _kox_conf_set KOX_PROTO hysteria2
    kox_hysteria_start
    kox_proxy_set_socks
    _kox_conf_set KOX_UUID  "$AUTH"
    [ -n "$SNI" ] && _kox_conf_set KOX_SNI "$SNI"
    _kox_conf_set KOX_FLOW ""
  else
    local UUID PARAMS SNI FLOW PBK SID FP SPX
    UUID=$(uri_userinfo "$URI")
    PARAMS=$(printf '%s' "$URI" | sed 's/.*?\(.*\)#.*/\1/; s/.*?\(.*\)/\1/')
    SNI=$(printf '%s'  "$PARAMS" | grep -o 'sni=[^&]*'  | cut -d= -f2)
    FLOW=$(printf '%s' "$PARAMS" | grep -o 'flow=[^&]*' | cut -d= -f2)
    PBK=$(printf '%s'  "$PARAMS" | grep -o 'pbk=[^&]*'  | cut -d= -f2)
    SID=$(printf '%s'  "$PARAMS" | grep -o 'sid=[^&]*'  | cut -d= -f2)
    FP=$(printf '%s'   "$PARAMS" | grep -o 'fp=[^&]*'   | cut -d= -f2)
    SPX=$(kox_decode_remark "$(printf '%s' "$PARAMS" | grep -o 'spx=[^&]*' | cut -d= -f2)")
    [ -z "$SPX" ] && SPX="/"
    kox_hysteria_stop
    kox_proxy_set_vless "$HOST" "$PORT" "$UUID" "$FLOW" "$SNI" "$PBK" "$SID" "$FP" "$SPX"
    _kox_conf_set KOX_PROTO vless
    _kox_conf_set KOX_UUID "$UUID"
    _kox_conf_set KOX_SNI  "${SNI:-www.google.com}"
    _kox_conf_set KOX_FLOW "$FLOW"
  fi
  kox_bypass_ips_sync_auto 2>/dev/null || true
  kox_sync_bypass_routing "$CONF" 2>/dev/null || true
}

kox_patch_s24xray() {
  [ -f "$XRAY_INIT" ] || return 1
  grep -q 'ulimit.*65535' "$XRAY_INIT" 2>/dev/null && return 0
  awk '
    BEGIN { inserted=0 }
    {
      if (!inserted && $0 ~ /^\. \/opt\/etc\/init\.d\/rc\.func/) {
        print "ulimit -n 65535 2>/dev/null || true"
        inserted=1
      }
      print
    }
    END {
      if (!inserted) print "ulimit -n 65535 2>/dev/null || true"
    }
  ' "$XRAY_INIT" > /tmp/kox-s24xray.new 2>/dev/null || return 1
  [ -s /tmp/kox-s24xray.new ] || return 1
  mv /tmp/kox-s24xray.new "$XRAY_INIT"
  chmod +x "$XRAY_INIT" 2>/dev/null
  return 0
}

kox_install_kox_lib() {
  LIB="/opt/etc/kox-lib.sh"
  if [ -f "$LIB" ] && grep -q 'kox-lib.sh' "$LIB" 2>/dev/null; then
    chmod +x "$LIB" 2>/dev/null
    return 0
  fi
  kox_fetch_repo_file "kox-lib.sh" "$LIB" 30 && [ -s "$LIB" ] && chmod +x "$LIB" && return 0
  return 1
}

kox_install_maintenance_script() {
  MAINT="/opt/etc/kox-maintenance.sh"
  if [ -f "$MAINT" ] && grep -q 'kox-maintenance' "$MAINT" 2>/dev/null; then
    chmod +x "$MAINT" 2>/dev/null
    return 0
  fi
  if [ -f "$(dirname "$0")/kox-maintenance.sh" ]; then
    cp "$(dirname "$0")/kox-maintenance.sh" "$MAINT" 2>/dev/null && chmod +x "$MAINT" && return 0
  fi
  kox_fetch_repo_file "kox-maintenance.sh" "$MAINT" 30 \
    && [ -s "$MAINT" ] && chmod +x "$MAINT" && return 0
  return 1
}

kox_install_maintenance_cron() {
  MAINT="/opt/etc/kox-maintenance.sh"
  CRON_LINE="5 4 * * * ${MAINT} >> /opt/var/log/kox-maintenance.log 2>&1 # kox-maintenance"
  kox_install_maintenance_script 2>/dev/null || return 1
  TMP=/tmp/kox-cron.$$
  crontab -l 2>/dev/null | grep -v 'kox-xray-refresh' | grep -v 'kox-maintenance' > "$TMP" 2>/dev/null || : > "$TMP"
  echo "$CRON_LINE" >> "$TMP"
  crontab "$TMP" 2>/dev/null || echo "$CRON_LINE" >> /opt/var/spool/cron/crontabs/root 2>/dev/null
  rm -f "$TMP"
}

kox_ensure_crond() {
  CRON_INIT="/opt/etc/init.d/S10cron"
  if [ -f "$CRON_INIT" ] && ! head -1 "$CRON_INIT" 2>/dev/null | grep -q '^#!/bin/sh'; then
    warn "S10cron повреждён — восстанавливаю init-скрипт"
    cat > "$CRON_INIT" << 'CRONINIT'
#!/bin/sh
ENABLED=yes
PROCS=crond
ARGS="-c /opt/var/spool/cron/crontabs -l 2 -L /opt/var/log/crond.log"
PREARGS=""
DESC=crond
PATH=/opt/sbin:/opt/bin:/sbin:/bin:/usr/sbin:/usr/bin
. /opt/etc/init.d/rc.func
CRONINIT
    chmod +x "$CRON_INIT"
  fi
  if ! pgrep crond >/dev/null 2>&1; then
    [ -x "$CRON_INIT" ] && "$CRON_INIT" start 2>/dev/null
    if ! pgrep crond >/dev/null 2>&1 && [ -x /opt/sbin/crond ]; then
      /opt/sbin/crond -c /opt/var/spool/cron/crontabs -l 2 -L /opt/var/log/crond.log 2>/dev/null &
      sleep 1
    fi
  fi
  if pgrep crond >/dev/null 2>&1; then
    ok "Cron (crond) запущен"
    return 0
  fi
  warn "crond не запущен — авто-watchdog и cron-задачи не работают"
  return 1
}

kox_install_watchdog_cron() {
  WD="/opt/etc/kox-watchdog.sh"
  CRON_LINE="* * * * * ${WD}"
  [ -f "$WD" ] || return 1
  crontab -l 2>/dev/null | grep -q 'kox-watchdog' && return 0
  (crontab -l 2>/dev/null; echo "$CRON_LINE") | crontab - 2>/dev/null || \
    echo "$CRON_LINE" >> /opt/var/spool/cron/crontabs/root 2>/dev/null
}

# 0, если версия $1 старше $2. Обе в виде 2.9.2 или v2.9.2.
kox_ver_lt() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    sub(/^v/, "", a); sub(/^v/, "", b)
    n = split(a, A, "."); m = split(b, B, ".")
    t = (n > m ? n : m)
    for (i = 1; i <= t; i++) {
      x = A[i] + 0; y = B[i] + 0
      if (x < y) exit 0
      if (x > y) exit 1
    }
    exit 1
  }'
}

kox_hysteria_arch() {
  _opkg_arch=$(opkg print-architecture 2>/dev/null | awk '{print $2}' | grep -v '^all$\|^noarch$' | tail -1)
  _raw_arch="${_opkg_arch:-$(uname -m)}"
  case "$_raw_arch" in
    *aarch64*|*arm64*) echo arm64 ;;
    *armv7*|*armv6*|*arm*) echo arm ;;
    *mipsel*|*mipsle*|*mips64el*) echo mipsle ;;
    *mips*) echo mips ;;
    *x86_64*|*amd64*) echo amd64 ;;
    *i?86*|*x86*) echo 386 ;;
    *) return 1 ;;
  esac
}

# Кладёт бинарник v${HYSTERIA_UPSTREAM} в $1. На mips при несовместимом
# hard-float повторяет загрузку варианта -sf.
kox_hysteria_fetch() {
  _dest="$1"
  _arch=$(kox_hysteria_arch) || return 1
  _url="https://github.com/apernet/hysteria/releases/download/app/v${HYSTERIA_UPSTREAM}/hysteria-linux-${_arch}"
  curl -fsSL --max-time 90 "$_url" -o "$_dest" || return 1
  chmod +x "$_dest" 2>/dev/null || return 1
  if ! "$_dest" version >/dev/null 2>&1; then
    case "$_arch" in
      mips|mipsle)
        curl -fsSL --max-time 90 "${_url}-sf" -o "$_dest" || return 1
        chmod +x "$_dest" 2>/dev/null || return 1
        "$_dest" version >/dev/null 2>&1 || return 1
        ;;
      *) return 1 ;;
    esac
  fi
  return 0
}

kox_hysteria_current() {
  "$HYSTERIA_BIN" version 2>/dev/null | sed -n 's/^Version:[[:space:]]*//p' | head -1
}

# Пакеты, без которых не работают подписка, списки и Xray.
kox_upgrade_components() {
  [ -x /opt/bin/opkg ] || return 0
  info "Проверяю пакеты KOX..."
  _xray_before=$(opkg list-installed 2>/dev/null | awk '/^xray-core /{print $3}')
  opkg update >/dev/null 2>&1 || warn "opkg update не удался — ставлю из уже скачанного списка"
  for _pkg in xray-core curl libcurl jq ca-certificates ca-bundle libopenssl libnghttp2 zlib cron iptables; do
    opkg list-installed 2>/dev/null | grep -q "^${_pkg} " || continue
    opkg upgrade "$_pkg" >/tmp/kox-opkg-up.log 2>&1
    if grep -q "^Upgrading ${_pkg} " /tmp/kox-opkg-up.log 2>/dev/null; then
      ok "${_pkg} обновлён"
    fi
  done
  rm -f /tmp/kox-opkg-up.log
  _xray_after=$(opkg list-installed 2>/dev/null | awk '/^xray-core /{print $3}')
  if [ -n "$_xray_after" ] && [ "$_xray_before" != "$_xray_after" ]; then
    KOX_PKG_UPDATED=1
    ok "Xray ${_xray_before:-?} → ${_xray_after}"
  fi
}

# Install hysteria binary + S25hysteria init (idempotent). Used on upgrade so
# existing installs gain hysteria2 support. vless keeps working if this fails.
kox_install_hysteria() {
  local INITD="/opt/etc/init.d"
  if [ -x "$HYSTERIA_BIN" ] && "$HYSTERIA_BIN" version >/dev/null 2>&1; then
    _hy_now=$(kox_hysteria_current)
    if [ -n "$_hy_now" ] && kox_ver_lt "$_hy_now" "$HYSTERIA_UPSTREAM"; then
      info "Обновляю hysteria ${_hy_now} → v${HYSTERIA_UPSTREAM}..."
      if kox_hysteria_fetch /tmp/hysteria.new; then
        mv /tmp/hysteria.new "$HYSTERIA_BIN"
        chmod +x "$HYSTERIA_BIN"
        ok "hysteria v${HYSTERIA_UPSTREAM}"
        KOX_HY_UPDATED=1
      else
        rm -f /tmp/hysteria.new
        warn "hysteria не обновлена, остаётся ${_hy_now}"
      fi
    else
      ok "hysteria уже установлен"
    fi
  else
    _hy_arch=$(kox_hysteria_arch) || _hy_arch=""
    if [ -z "$_hy_arch" ]; then
      warn "hysteria: не определена архитектура — пропуск (vless работает)"
    else
      mkdir -p "$(dirname "$HYSTERIA_BIN")"
      if kox_hysteria_fetch "$HYSTERIA_BIN"; then
        ok "hysteria установлен (${_hy_arch})"
        KOX_HY_UPDATED=1
      else
        rm -f "$HYSTERIA_BIN"
        warn "hysteria: не удалось загрузить (vless работает)"
      fi
    fi
  fi
  if [ ! -f "${INITD}/S25hysteria" ]; then
    cat > "${INITD}/S25hysteria" << 'HYINIT'
#!/bin/sh
# S25hysteria — KOX Shield hysteria2 client (управляется kox)
BIN=/opt/sbin/hysteria
HCONF=/opt/etc/hysteria/client.yaml
KOXCONF=/opt/etc/xray/kox.conf
LOG=/opt/var/log/hysteria.log
[ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
hy_start() {
  [ "${KOX_PROTO:-vless}" = "hysteria2" ] || { echo "hysteria: KOX_PROTO!=hysteria2 — пропуск"; return 0; }
  [ -x "$BIN" ]   || { echo "hysteria: бинарник отсутствует"; return 1; }
  [ -f "$HCONF" ] || { echo "hysteria: нет client.yaml"; return 1; }
  if ! grep -q 'bindInterface:' "$HCONF" 2>/dev/null; then
    _wan=$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
    [ -n "$_wan" ] && printf '\nquic:\n  sockopts:\n    bindInterface: %s\n' "$_wan" >> "$HCONF"
  fi
  killall hysteria 2>/dev/null; sleep 1
  ulimit -n 65535 2>/dev/null || true
  "$BIN" client -c "$HCONF" >> "$LOG" 2>&1 &
  echo "hysteria client запущен"
}
hy_stop() { killall hysteria 2>/dev/null; echo "hysteria остановлен"; }
case "$1" in
  start) hy_start ;; stop) hy_stop ;; restart) hy_stop; sleep 1; hy_start ;;
  *) echo "usage: $0 {start|stop|restart}" ;;
esac
HYINIT
    chmod +x "${INITD}/S25hysteria"
    ok "S25hysteria init создан"
  fi
  if [ -f "$KOXCONF" ] && ! grep -q '^KOX_PROTO=' "$KOXCONF" 2>/dev/null; then
    printf 'KOX_PROTO="vless"\n' >> "$KOXCONF"
    ok "KOX_PROTO=vless добавлен в kox.conf"
  fi
}

# The previous CLI calls _upgrade-post from the new script.
kox_dns_update() (
  set -eu
  umask 077
  action=${1:-auto}
  D=/opt/etc/kox-dns
  prior=$(cat "$D/mode" 2>/dev/null || echo new)
  skip() { echo "KOX DNS: $1. Режим DNS сохранён."; exit 0; }
  if [ "$action" = auto ]; then
    [ "$prior" != off ] || skip "отключён пользователем"
    [ -x /opt/etc/kox-watchdog.sh ] && crontab -l | grep -q '^[*].*kox-watchdog.sh' || skip "нет watchdog"
    [ -r /proc/net/nf_conntrack ] && [ -r /opt/etc/ssl/cert.pem ] || skip "нет conntrack или сертификатов"
    [ "$(awk '/MemAvailable:/{print $2+0}' /proc/meminfo)" -ge 49152 ] || skip "мало свободной памяти"
    [ "$(df -k /opt | awk 'END{print $(NF-2)}')" -ge 24576 ] || skip "мало места на /opt"
    if [ "$prior" = new ]; then
      [ ! -e /tmp/kox-vpn-off ] || skip "туннель выключен"
      ip -4 addr show br0 | grep -q 'inet ' || skip "нет IPv4 на br0"
      ndmc -c "show dns-proxy" | grep -q '^dns_server = [0-9]' || skip "нет системного IPv4 DNS"
      settings=$(ndmc -c "show running-config" | grep -Ei 'name-server|dns-over|https upstream|tls upstream|dns-override|filter engine|dns-server|dns-proxy|adguard|safedns' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
      printf '%s\n' "$settings" | grep -qx 'service dns-proxy' || skip "нестандартная конфигурация"
      if printf '%s\n' "$settings" | grep -Ev '^(service dns-proxy|dns-proxy|filter engine opkg)$' | grep -q .; then skip "обнаружены настройки DNS или фильтрации"; fi
      if iptables -w -t nat -S | grep -E -- '--dport 53 ' | grep -v KOX_DNS | grep -q .; then skip "уже есть правила DNS"; fi
      if netstat -ln | grep -Eq ':(5053|5054) '; then skip "порт занят"; fi
      if ip -6 route show default 2>/dev/null | grep -q '^default'; then skip "активен IPv6"; fi
    fi
  fi
  tmp=$(mktemp -d /opt/tmp/kox-dns-upgrade.XXXXXX)
  trap 'rm -rf "$tmp"' EXIT
  for url in "https://kox.nonamenebula.ru/static/kox-shield/install-dns.sh" "https://github.com/nonamenebula/kox-shield/releases/download/v$KOX_VERSION/install-dns.sh"; do
    if /opt/bin/curl --proto '=https' --proto-redir '=https' --cacert /opt/etc/ssl/cert.pem -fsSL --max-time 25 "$url" -o "$tmp/install" &&
       [ "$(sha256sum "$tmp/install" | cut -d' ' -f1)" = "e541fad3569df1d897ffe5606efd17239b249e89a1259f42189451e4516f2e15" ]; then
      oldsha=$(sha256sum /opt/sbin/kox-dnsd 2>/dev/null | cut -d' ' -f1)
      sh "$tmp/install" || exit 1
      if [ -n "$oldsha" ] && [ "$prior" != off ] && [ "$prior" != new ] &&
         [ "$oldsha" != "$(sha256sum /opt/sbin/kox-dnsd | cut -d' ' -f1)" ]; then
        rm -f /tmp/kox-dns/args
        /opt/etc/kox-dns.sh tick || exit 1
      fi
      if [ "$action" = install ]; then echo "KOX DNS установлен"; exit 0; fi
      if [ "$prior" = new ]; then
        if [ ! -e /tmp/kox-vpn-off ] && ! jq -e '.inbounds[]|select(.tag=="kox-dns-vpn")' "$CONF" >/dev/null; then
          (set +eu; kox_apply_nat_rules) >/dev/null 2>&1 || skip "не удалось обновить вход Xray"
        fi
        if ! /opt/etc/kox-dns.sh auto || ! /opt/sbin/kox-dnsd test 127.0.0.1:53 youtube.com whatsapp.com >/dev/null; then
          /opt/etc/kox-dns.sh restore
          skip "проверка после запуска не пройдена"
        fi
      else
        /opt/etc/kox-dns.sh tick || exit 1
      fi
      /opt/etc/kox-dns.sh status
      exit 0
    fi
  done
  exit 1
)

kox_upgrade_post() {
  kox_patch_s24xray 2>/dev/null
  if grep -q 'ulimit.*65535' "$XRAY_INIT" 2>/dev/null; then
    ok "S24xray: ulimit -n 65535 (защита от too many open files)"
  elif [ -f "$XRAY_INIT" ]; then
    warn "Не удалось пропатчить S24xray — добавьте ulimit вручную"
  fi
  kox_ensure_crond 2>/dev/null
  kox_install_watchdog_cron 2>/dev/null && ok "Cron: watchdog каждую минуту" || \
    warn "Не удалось добавить cron watchdog"
  kox_install_kox_lib 2>/dev/null && ok "kox-lib.sh установлен" || warn "kox-lib.sh не установлен"
  kox_install_maintenance_cron 2>/dev/null && \
    ok "Cron: ежедневное обслуживание в 04:05 (hysteria + xray)" || \
    warn "Не удалось добавить cron kox-maintenance"
  if [ -f "$KOXCONF" ] && ! grep -q '^KOX_FAILOVER_MINUTES=' "$KOXCONF" 2>/dev/null; then
    printf 'KOX_FAILOVER_MINUTES="10"\n' >> "$KOXCONF"
    ok "KOX_FAILOVER_MINUTES=10 (авто-переключение при сбое VPN; 0 или 999 = выкл)"
  fi
  kox_upgrade_components 2>/dev/null || true
  kox_install_hysteria 2>/dev/null || true
  if type kox_bypass_sync_subscription >/dev/null 2>&1; then
    if kox_bypass_sync_subscription force; then
      kox_bypass_refresh no-reload 2>/dev/null || true
      ok "Обход: адреса серверов из подписки"
    fi
  fi
  if [ "${KOX_PKG_UPDATED:-0}" = 1 ] || [ "${KOX_HY_UPDATED:-0}" = 1 ]; then
    if /opt/sbin/xray -test -config "$CONF" >/dev/null 2>&1; then
      kox_restart || warn "Туннель после обновления компонентов не перезапустился"
    else
      warn "Новый Xray не принял конфиг — работающий процесс не трогал"
    fi
  fi
  kox_dns_update auto || warn "Модуль DNS не обновлён. Проверьте kox dns status"
}

# OSC 8 clickable hyperlink (works in iTerm2, VSCode, Kitty, etc.)
# Uses BEL (0x07) as OSC terminator to avoid \t escape conflicts
hyperlink() { printf '\033]8;;%s\007%s\033]8;;\007' "$1" "$2"; }

kox_banner() {
  printf "\n"
  printf "${W}  ██╗  ██╗  ██████╗  ██╗  ██╗${N}\n"
  printf "${W}  ██║ ██╔╝  ██╔══██╗ ╚██╗██╔╝${N}\n"
  printf "${W}  █████╔╝   ██║  ██║  ╚███╔╝ ${N}\n"
  printf "${W}  ██╔═██╗   ██║  ██║  ██╔██╗ ${N}\n"
  printf "${W}  ██║  ██╗  ╚██████╔╝██╔╝ ██╗${N}\n"
  printf "${W}  ╚═╝  ╚═╝   ╚═════╝  ╚═╝  ╚═╝${N}\n"
  printf "\n"
  printf "${C}            ── VPN Console ──${N}\n"
  printf "${C}              v${KOX_VERSION}${N}\n"
  printf "\n"
  printf "  ${C}🌐 $(hyperlink 'https://kox.nonamenebula.ru/register' 'kox.nonamenebula.ru')${N}\n"
  printf "  ${C}📢 $(hyperlink 'https://t.me/PrivateProxyKox' 't.me/PrivateProxyKox')${N}\n"
  printf "  ${C}🤖 $(hyperlink 'https://t.me/kox_nonamenebula_bot' '@kox_nonamenebula_bot')${N}\n"
  sep
}

kox_help() {
  echo "  kox dns install|auto|status|test|direct|vpn|restore — защищённый DNS"
  printf " ${W}Команды KOX Shield:${N}\n\n"
  printf "  ${G}kox status${N}           — статус Xray и туннеля\n"
  printf "  ${G}kox on${N}               — включить VPN (iptables)\n"
  printf "  ${G}kox off${N}              — выключить VPN (iptables)\n"
  printf "  ${G}kox fix-nat${N}          — обновить NAT + QUIC + UDP (звонки/игры)\n"
  printf "  ${G}kox restart${N}          — перезапустить VPN (Xray + Hysteria2)\n"
  printf "  ${G}kox test${N}             — проверить конфиг Xray\n"
  printf "  ${G}kox server${N}           — инфо о текущем сервере (VLESS/HY2)\n"
  printf "  ${G}kox stats${N}            — статистика трафика\n\n"
  printf "  ${G}kox add <домен>${N}      — добавить домен в туннель\n"
  printf "  ${G}kox del <домен>${N}      — удалить домен из туннеля\n"
  printf "  ${G}kox check <домен>${N}    — проверить маршрут домена\n"
  printf "  ${G}kox list${N}             — все домены в туннеле\n\n"
  printf "  ${G}kox add-ip <CIDR>${N}    — добавить IP/подсеть в туннель\n"
  printf "  ${G}kox del-ip <CIDR>${N}    — удалить IP/подсеть\n"
  printf "  ${G}kox list-ip${N}          — все IP/подсети\n\n"
  printf "  ${G}kox bypass add <IP>${N}  — не перехватывать IP (SSTP-сервер)\n"
  printf "  ${G}kox bypass del <IP>${N}  — убрать IP из обхода\n"
  printf "  ${G}kox bypass list${N}       — список IP без перехвата\n"
  printf "  ${G}kox bypass lan add <IP>${N} — весь ПК без KOX (SSTP ok, Telegram нет)\n"
  printf "  ${G}kox bypass lan del <IP>${N} — убрать LAN-обход\n"
  printf "  ${G}kox full add <IP>${N}    — весь трафик этого устройства в туннель\n"
  printf "  ${G}kox full del <IP>${N}    — вернуть устройство к обычным спискам\n"
  printf "  ${G}kox full list${N}        — устройства с полным туннелем\n\n"
  printf "  ${G}kox log${N}              — последние ошибки Xray\n"
  printf "  ${G}kox log-live${N}         — логи в реальном времени\n"
  printf "  ${G}kox clear-log${N}        — очистить логи\n"
  printf "  ${G}kox watchdog-log${N}     — лог авто-перезапуска Xray (fallback)\n\n"
  printf "  ${G}kox backup${N}           — создать резервную копию\n"
  printf "  ${G}kox restore [файл]${N}   — восстановить из бэкапа\n\n"
  printf "  ${G}kox list-cats${N}                   — список категорий (с номерами)\n"
  printf "  ${G}kox list-load${N}                  — интерактивный выбор категорий\n"
  printf "  ${G}kox list-load 1 3 5${N}            — загрузить по номерам\n"
  printf "  ${G}kox list-load all${N}              — загрузить все категории\n"
  printf "  ${G}kox list-remove${N}                — интерактивное удаление\n"
  printf "  ${G}kox list-remove all${N}            — удалить все категории\n"
  printf "  ${G}kox list-check${N}                 — проверить обновления\n"
  printf "  ${G}kox list-update${N}                — обновить списки (GitHub / зеркало)\n\n"
  printf "  ${G}kox clean-legacy${N}     — удалить Kvass, Habr/Shadowsocks, SOCKS\n"
  printf "  ${G}kox update-sub${N}       — обновить серверные параметры из подписки\n"
  printf "  ${G}kox sub set <URL>${N}    — задать URL подписки\n"
  printf "  ${G}kox sub get${N}          — показать текущий URL подписки\n"
  printf "  ${G}kox servers${N}          — список серверов из подписки с пингом\n"
  printf "  ${G}kox switch <N>${N}       — переключиться на сервер №N (с проверкой)\n"
  printf "  ${G}kox switch-auto${N}      — авто-переключение на первый рабочий сервер\n"
  printf "  ${G}kox cron-on${N}          — авто-обновление (ежедневно 04:00)\n"
  printf "  ${G}kox cron-off${N}         — отключить авто-обновление\n"
  printf "  ${G}kox upgrade${N}          — проверить и установить обновление KOX Shield\n\n"
  printf "  ${G}kox bot-setup${N}        — мастер первичной настройки Telegram бота\n"
  printf "  ${G}kox bot${N}              — статус Telegram бота\n"
  printf "  ${G}kox admin set <id>${N}   — назначить Telegram-администратора\n"
  printf "  ${G}kox admin show${N}       — показать текущего администратора\n\n"
  printf "  ${G}kox help${N}             — эта справка\n\n"
}

load_conf() {
  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
}

kox_status() {
  kox_banner
  info "Проверка статуса KOX Shield..."
  sep

  # Xray process
  if pgrep xray >/dev/null 2>&1; then
    ok "Xray запущен (PID: $(pgrep xray | head -1))"
  else
    fail "Xray НЕ запущен"
  fi

  # Port
  if netstat -tlnp 2>/dev/null | grep -q 10808; then
    ok "Порт 10808 слушает"
  else
    fail "Порт 10808 не слушает"
  fi

  # IPTables
  if iptables -t nat -L XRAY_REDIRECT 2>/dev/null | grep -q REDIRECT; then
    ok "iptables правила активны"
  else
    warn "iptables правила отсутствуют — VPN может быть отключен"
  fi
  if kox_quic_block_active; then
    ok "QUIC-блок (UDP/443): активен — YouTube через TCP/туннель"
  elif [ ! -f /tmp/kox-vpn-off ]; then
    warn "QUIC-блок не активен — выполните: ${W}kox fix-nat${N}"
  fi
  if type kox_udp_tproxy_active >/dev/null 2>&1 && kox_udp_tproxy_active; then
    ok "UDP TPROXY: только звонки TG/WhatsApp и Clash Royale; остальные игры напрямую"
  elif [ ! -f /tmp/kox-vpn-off ]; then
    warn "UDP TPROXY не активен — звонки TG/WA мимо VPN (kox fix-nat)"
  fi
  if iptables -t nat -L XRAY_REDIRECT -n 2>/dev/null | grep -q 'dpt:9339'; then
    ok "Clash Royale / Supercell: TCP 9339 в туннеле"
  elif [ ! -f /tmp/kox-vpn-off ]; then
    warn "TCP 9339 не перехватывается — Clash Royale может не зайти (kox fix-nat)"
  fi

  # VPN on/off marker
  if [ -f /tmp/kox-vpn-off ]; then
    warn "VPN выключен командой 'kox off'"
  else
    ok "VPN включен"
  fi

  # Server info
  load_conf
  if [ -n "${KOX_SERVER:-}" ]; then
    info "Сервер: ${W}${KOX_SERVER}:${KOX_PORT:-443}${N}  (${W}${KOX_PROTO:-vless}${N})"
  else
    SRV=$(grep -m1 '"address"' "$CONF" 2>/dev/null | sed 's/.*"address": *"\([^"]*\)".*/\1/')
    PORT=$(grep -m1 '"port"' "$CONF" 2>/dev/null | sed 's/.*"port": *\([0-9]*\).*/\1/')
    [ -n "$SRV" ] && info "Сервер: ${W}${SRV}:${PORT}${N}"
  fi
  # Hysteria client health (when active protocol is hysteria2)
  if [ "${KOX_PROTO:-vless}" = "hysteria2" ]; then
    if pgrep -f "hysteria client" >/dev/null 2>&1; then
      ok "Hysteria2-клиент запущен (socks 127.0.0.1:${HYSTERIA_SOCKS_PORT})"
    else
      warn "Hysteria2-клиент не запущен — выполните kox switch <N> или kox restart"
    fi
  fi

  # Connectivity
  if ping -c 1 -W 3 8.8.8.8 >/dev/null 2>&1; then
    ok "Интернет: доступен"
  else
    fail "Интернет: недоступен"
  fi

  # Recent errors
  ERRS=$(tail -5 "$ERRLOG" 2>/dev/null | grep -ic "error\|fail\|reject" || true)
  if [ "${ERRS:-0}" -gt 0 ]; then
    warn "Ошибок в последних строках лога: ${ERRS} (kox log)"
  else
    ok "Критических ошибок в логе нет"
  fi

  info "Версия KOX Shield: ${W}v${KOX_VERSION}${N}"
  sep
}

kox_on() {
  info "Включаю VPN..."
  rm -f /tmp/kox-vpn-off
  kox_bypass_ips_sync_auto 2>/dev/null || true
  if kox_apply_nat_rules; then
    ok "iptables правила применены — VPN включен"
  else
    NAT_SCRIPT="/opt/etc/ndm/netfilter.d/99-kox-nat.sh"
    if [ -f "$NAT_SCRIPT" ] && sh "$NAT_SCRIPT" 2>/dev/null; then
      sh "$NAT_SCRIPT" ip6tables 2>/dev/null || true
      ok "iptables правила применены — VPN включен"
    else
      fail "Ошибка применения iptables правил"
    fi
  fi
}

kox_fix_nat() {
  info "Обновляю NAT-скрипт (QUIC + UDP TPROXY)..."
  if kox_install_nat_script; then
    ok "99-kox-nat.sh установлен"
  else
    fail "Не удалось загрузить 99-kox-nat.sh"
    return 1
  fi
  if kox_apply_nat_rules; then
    kox_bypass_ips_sync_auto 2>/dev/null || true
    kox_sync_bypass_routing "$CONF" 2>/dev/null || true
    if kox_quic_block_active; then
      ok "QUIC-блок активен — YouTube должен открываться через TCP"
    else
      warn "Правила применены, но QUIC-блок не обнаружен"
      info "Проверьте: iptables -t mangle -L PREROUTING -n -v | grep 443"
    fi
    if type kox_udp_tproxy_active >/dev/null 2>&1 && kox_udp_tproxy_active; then
      ok "UDP TPROXY активен — звонки и игры через туннель"
    else
      warn "UDP TPROXY не активен (нет xt_TPROXY или Xray ещё не слушает 10810)"
    fi
  else
    fail "Ошибка применения NAT-правил"
    return 1
  fi
}

kox_off() {
  info "Выключаю VPN (iptables)..."
  touch /tmp/kox-vpn-off
  if type kox_iptables_remove_xray_nat >/dev/null 2>&1; then
    kox_iptables_remove_xray_nat
  else
    iptables -t nat -F XRAY_REDIRECT 2>/dev/null || true
    iptables -t nat -D PREROUTING -i br0 -p tcp -j XRAY_REDIRECT 2>/dev/null || true
    iptables -t nat -D PREROUTING -i br0 -p udp --dport 443 -j XRAY_REDIRECT 2>/dev/null || true
    iptables -t mangle -D PREROUTING -i br0 -j KOX_QUIC 2>/dev/null || true
    iptables -t mangle -D PREROUTING -i br0 -j KOX_UDP 2>/dev/null || true
    iptables -t mangle -D PREROUTING -i br0 -p udp -m socket -j KOX_DIVERT 2>/dev/null || true
    iptables -t mangle -D PREROUTING -i br0 -p udp --dport 443 -j DROP 2>/dev/null || true
    ip rule del fwmark 0x2c0c lookup 252 2>/dev/null || true
    ip route flush table 252 2>/dev/null || true
    iptables -t nat -X XRAY_REDIRECT 2>/dev/null || true
    ip6tables -t nat -F XRAY_REDIRECT 2>/dev/null || true
    ip6tables -t nat -D PREROUTING -i br0 -p tcp -j XRAY_REDIRECT 2>/dev/null || true
    ip6tables -t mangle -D PREROUTING -i br0 -p udp --dport 443 -j DROP 2>/dev/null || true
    ip6tables -t nat -X XRAY_REDIRECT 2>/dev/null || true
  fi
  ok "VPN выключен: перехват трафика снят, Xray продолжает работать."
  info "Полная остановка Xray: ${W}kox restart${N} или ${W}/opt/etc/init.d/S24xray stop${N}"
  info "Для включения: ${W}kox on${N}"
}

kox_restart() {
  load_conf
  _hy_ok=1
  # В hysteria-режиме поднимаем/перезапускаем hysteria-клиент (xray остаётся фронтом)
  if [ "${KOX_PROTO:-vless}" = "hysteria2" ]; then
    info "Перезапускаю Hysteria2-клиент..."
    if kox_hysteria_start; then
      ok "Hysteria2 подключена (socks 127.0.0.1:${HYSTERIA_SOCKS_PORT})"
    else
      _hy_ok=0
      fail "Hysteria2 не поднялась — туннель мёртв, NAT не вешаю (иначе сайты зависнут)"
      warn "Смотрите: tail /opt/var/log/hysteria.log"
    fi
  else
    kox_hysteria_stop 2>/dev/null || true
  fi
  info "Перезапускаю Xray..."
  kox_patch_s24xray 2>/dev/null || true
  kox_xray_ulimit
  "$XRAY_INIT" restart
  sleep 2
  if [ "${KOX_PROTO:-vless}" = "hysteria2" ] && [ "$_hy_ok" = "0" ]; then
    info "Повторный запуск Hysteria2..."
    kox_hysteria_start && _hy_ok=1 && ok "Hysteria2 поднялась со второй попытки"
  fi
  if pgrep xray >/dev/null 2>&1; then
    ok "Xray перезапущен успешно"
    if [ "${KOX_PROTO:-vless}" = "hysteria2" ] && [ "$_hy_ok" = "0" ]; then
      warn "Xray есть, Hysteria нет — интернет напрямую, VPN после восстановления туннеля"
      return 1
    fi
    if [ ! -f /tmp/kox-vpn-off ] && type kox_apply_nat_rules >/dev/null 2>&1; then
      kox_apply_nat_rules 2>/dev/null && ok "iptables NAT восстановлен" || \
        warn "iptables REDIRECT не восстановлен — выполните: kox fix-nat"
    fi
  else
    fail "Xray не запустился, проверьте: kox log"
  fi
}

kox_test() {
  info "Проверяю конфигурацию Xray..."
  /opt/sbin/xray -test -config "$CONF" && ok "Конфиг корректен" || fail "Ошибка в конфиге!"
}

kox_server() {
  kox_banner
  load_conf
  _si=$(kox_show_server_info "$KOXCONF" "$CONF")
  _proto=$(printf '%s\n' "$_si" | sed -n 's/^PROTO=//p')
  _srv=$(printf '%s\n' "$_si" | sed -n 's/^SRV=//p')
  _port=$(printf '%s\n' "$_si" | sed -n 's/^PORT=//p')
  _auth=$(printf '%s\n' "$_si" | sed -n 's/^AUTH=//p')
  _sni=$(printf '%s\n' "$_si" | sed -n 's/^SNI=//p')
  _flow=$(printf '%s\n' "$_si" | sed -n 's/^FLOW=//p')
  _sub=$(printf '%s\n' "$_si" | sed -n 's/^SUB=//p')
  info "${W}Текущий сервер (${_proto}):${N}"
  sep
  printf "  Протокол:  ${W}%s${N}\n" "${_proto:-vless}"
  printf "  Сервер:    ${W}%s${N}\n" "${_srv:-неизвестно}"
  printf "  Порт:      ${W}%s${N}\n" "${_port:-443}"
  if [ "${_proto:-vless}" = "hysteria2" ]; then
    printf "  Auth:      ${W}%s${N}\n" "${_auth:-?}"
  else
    printf "  UUID:      ${W}%s${N}\n" "${_auth:-?}"
    printf "  Flow:      ${W}%s${N}\n" "${_flow:-}"
  fi
  [ -n "$_sni" ] && printf "  SNI:       ${W}%s${N}\n" "$_sni"
  [ -n "$_sub" ] && printf "  Подписка:  ${W}%s${N}\n" "$_sub"
  if [ "${_proto:-vless}" = "hysteria2" ]; then
    if pgrep -f hysteria >/dev/null 2>&1; then
      ok "Hysteria2-клиент: запущен (socks 127.0.0.1:${HYSTERIA_SOCKS_PORT})"
    else
      warn "Hysteria2-клиент: не запущен"
    fi
  fi
  sep
}

kox_check_domain() {
  DOM="${1:-}"
  [ -z "$DOM" ] && fail "Укажите домен: kox check example.com" && return 1
  if grep -q "\"domain:${DOM}\"" "$CONF" 2>/dev/null; then
    ok "Домен ${W}${DOM}${N} — ${G}в туннеле${N}"
  else
    info "Домен ${W}${DOM}${N} — ${W}прямое соединение${N}"
  fi
}

kox_add_domain() {
  DOM="${1:-}"
  [ -z "$DOM" ] && fail "Укажите домен: kox add example.com" && return 1
  kox_validate_domain "$DOM" || { fail "Некорректный домен: ${DOM}"; return 1; }
  if grep -q "\"domain:${DOM}\"" "$CONF" 2>/dev/null; then
    warn "Домен ${W}${DOM}${N} уже в конфиге"
    return 0
  fi

  if ! grep -q "$DOMAIN_MARKER" "$CONF"; then
    fail "Маркер '${DOMAIN_MARKER}' не найден в конфиге"
    info "Обратитесь в поддержку: t.me/PrivateProxyKox"
    return 1
  fi

  _line=$(printf '          "domain:%s",' "$DOM")
  kox_config_insert_line "$CONF" "$DOMAIN_MARKER" "$_line" \
    || { fail "Конфиг не обновлён: строка сломала бы JSON"; return 1; }

  ok "Добавлен: ${W}${DOM}${N}"
  info "Перезапускаю Xray..."
  kox_reload_config && ok "Xray перезапущен — домен активен" || fail "Ошибка перезапуска"
}

kox_del_domain() {
  DOM="${1:-}"
  [ -z "$DOM" ] && fail "Укажите домен: kox del example.com" && return 1

  if ! grep -q "\"domain:${DOM}\"" "$CONF" 2>/dev/null; then
    warn "Домен ${W}${DOM}${N} не найден в конфиге"
    return 0
  fi

  grep -v "\"domain:${DOM}\"" "$CONF" > /tmp/kox-config.tmp && mv /tmp/kox-config.tmp "$CONF"
  ok "Удалён: ${W}${DOM}${N}"
  info "Перезапускаю Xray..."
  kox_reload_config && ok "Xray перезапущен" || fail "Ошибка перезапуска"
}

kox_add_ip() {
  IP="${1:-}"
  [ -z "$IP" ] && fail "Укажите IP/CIDR: kox add-ip 1.2.3.0/24" && return 1
  kox_validate_ip_cidr "$IP" || { fail "Некорректный IP/CIDR: ${IP}"; return 1; }
  if grep -q "\"${IP}\"" "$CONF" 2>/dev/null; then
    warn "IP ${W}${IP}${N} уже в конфиге"
    return 0
  fi

  if ! grep -q "$IP_MARKER" "$CONF"; then
    fail "Маркер IP не найден в конфиге"
    return 1
  fi

  _line=$(printf '          "%s",' "$IP")
  kox_config_insert_line "$CONF" "$IP_MARKER" "$_line" \
    || { fail "Конфиг не обновлён: строка сломала бы JSON"; return 1; }

  ok "Добавлен IP: ${W}${IP}${N}"
  kox_reload_config && ok "Xray перезапущен" || fail "Ошибка перезапуска"
}

kox_del_ip() {
  IP="${1:-}"
  [ -z "$IP" ] && fail "Укажите IP/CIDR: kox del-ip 1.2.3.0/24" && return 1

  if ! grep -qF "\"${IP}\"" "$CONF" 2>/dev/null; then
    warn "IP ${W}${IP}${N} не найден в конфиге"
    return 0
  fi

  grep -vF "\"${IP}\"" "$CONF" > /tmp/kox-config.tmp && mv /tmp/kox-config.tmp "$CONF"
  ok "Удалён IP: ${W}${IP}${N}"
  kox_reload_config && ok "Xray перезапущен" || fail "Ошибка перезапуска"
}

kox_list_domains() {
  info "${W}Домены в туннеле:${N}"
  sep
  grep '"domain:' "$CONF" 2>/dev/null | grep -v 'kox-custom-marker' | \
    sed 's/.*"domain:\([^"]*\)".*/  \1/' | sort
  sep
  COUNT=$(grep '"domain:' "$CONF" 2>/dev/null | grep -v 'kox-custom-marker' | wc -l | tr -d ' ')
  info "Всего: ${W}${COUNT}${N} доменов"
}

kox_list_ips() {
  info "${W}IP/подсети в туннеле:${N}"
  sep
  grep -E '"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+"' "$CONF" 2>/dev/null | \
    grep -v '192\.0\.2\.255' | grep -v '192\.0\.2\.254' | \
    sed 's/.*"\([0-9./]*\)".*/  \1/'
  grep -E '"[0-9a-f:]+/[0-9]+"' "$CONF" 2>/dev/null | \
    sed 's/.*"\([0-9a-f:./]*\)".*/  \1/'
  sep
}

kox_bypass_list() {
  info "${W}VPN-серверы без перехвата (LAN-клиенты Happ/HY2):${N}"
  sep
  kox_bypass_ips_collect 2>/dev/null | sort -u | while read -r _ip; do
    [ -n "$_ip" ] && printf '  %s\n' "$_ip"
  done
  sep
  if [ -f "$KOX_BYPASS_IPS_FILE" ]; then
    _n=$(grep -vc '^#' "$KOX_BYPASS_IPS_FILE" 2>/dev/null || echo 0)
    info "Своих IP в ${W}${KOX_BYPASS_IPS_FILE}${N}: ${_n}"
  fi
  info "Адреса из подписки добавляются сами, примерно раз в 15 минут."
}

kox_bypass_add() {
  local IP="${1:-}"
  [ -z "$IP" ] && fail "Укажите IP: kox bypass add 1.2.3.4" && return 1
  kox_validate_ip_cidr "$IP" || { fail "Некорректный IP: ${IP}"; return 1; }
  kox_bypass_ip_add "$IP" && ok "Добавлен обход: ${W}${IP%%/*}${N}" || fail "Не удалось добавить"
  info "iptables и routing обновлены — попробуйте VPN на LAN-клиенте"
}

kox_bypass_del() {
  local IP="${1:-}"
  [ -z "$IP" ] && fail "Укажите IP: kox bypass del 1.2.3.4" && return 1
  kox_bypass_ip_del "$IP" && ok "Удалён из обхода: ${W}${IP%%/*}${N}" || fail "Не удалось удалить"
}

kox_log() {
  sep
  info "${W}Последние ошибки Xray:${N}"
  sep
  tail -50 "$ERRLOG" 2>/dev/null || warn "Лог пуст или отсутствует"
  sep
}

kox_log_live() {
  info "Логи в реальном времени (Ctrl+C для выхода):"
  tail -f "$ERRLOG" 2>/dev/null
}

kox_clear_log() {
  printf '' > "$ERRLOG" 2>/dev/null || true
  printf '' > "$ACCLOG" 2>/dev/null || true
  printf '' > "/opt/var/log/kox-bot.log" 2>/dev/null || true
  printf '' > "/opt/var/log/hysteria.log" 2>/dev/null || true
  printf '' > "/opt/var/log/kox-maintenance.log" 2>/dev/null || true
  ok "Логи очищены (err, acc, bot, hysteria, maintenance)"
}

kox_backup() {
  mkdir -p "$BACKUP_DIR"
  TS=$(date +%Y%m%d_%H%M%S)
  BFILE="${BACKUP_DIR}/config_${TS}.json"
  cp "$CONF" "$BFILE"
  [ -f "$KOXCONF" ] && cp "$KOXCONF" "${BACKUP_DIR}/kox_${TS}.conf"
  ok "Бэкап создан: ${W}${BFILE}${N}"
  ls -la "$BACKUP_DIR" | tail -5
}

kox_restore() {
  BFILE="${1:-}"
  if [ -z "$BFILE" ]; then
    info "Доступные бэкапы:"
    ls -lh "${BACKUP_DIR}/"*.json 2>/dev/null || warn "Бэкапы не найдены"
    info "Использование: kox restore <файл>"
    return 0
  fi

  [ ! -f "$BFILE" ] && BFILE="${BACKUP_DIR}/${BFILE}"

  if [ ! -f "$BFILE" ]; then
    fail "Файл не найден: ${BFILE}"
    return 1
  fi

  /opt/sbin/xray -test -config "$BFILE" 2>/dev/null || { fail "Файл не прошёл проверку xray"; return 1; }
  cp "$CONF" "${CONF}.pre-restore"
  cp "$BFILE" "$CONF"
  ok "Конфиг восстановлен из: ${W}${BFILE}${N}"
  kox_restart
}

kox_stats() {
  sep
  info "${W}Статистика трафика:${N}"
  sep
  info "iptables XRAY_REDIRECT:"
  iptables -t nat -vL XRAY_REDIRECT 2>/dev/null | grep -v "^$" | \
    while IFS= read -r LINE; do printf "  %s\n" "$LINE"; done
  sep
  CONN=$(netstat -tn 2>/dev/null | grep ':10808' 2>/dev/null | wc -l | tr -d ' \n\r')
  case "$CONN" in ''|*[!0-9]*) CONN=0 ;; esac
  info "Соединений через Xray: ${W}${CONN}${N}"
  sep
  info "Размер логов:"
  [ -f "$ERRLOG" ] && printf "  Ошибки:  %s\n" "$(ls -lh "$ERRLOG" | awk '{print $5}')"
  [ -f "$ACCLOG" ] && printf "  Доступ:  %s\n" "$(ls -lh "$ACCLOG" | awk '{print $5}')"
  sep
}

kox_update_sub() {
  load_conf
  [ -z "${KOX_SUB_URL:-}" ] && fail "KOX_SUB_URL не задан в kox.conf" && return 1
  info "Обновляю подписку: ${W}${KOX_SUB_URL}${N}"

  # Fetch subscription (try via VPN first, then direct)
  _sub_url=$(kox_normalize_sub_url "${KOX_SUB_URL}" 2>/dev/null || printf '%s' "${KOX_SUB_URL}")
  RAW=$(curl -fsSL -x socks5h://127.0.0.1:10809 --max-time 15 "$_sub_url" 2>/dev/null)
  [ -z "$RAW" ] && RAW=$(curl -fsSL --max-time 15 "$_sub_url" 2>/dev/null)
  [ -z "$RAW" ] && { fail "Не удалось получить данные подписки"; return 1; }

  if kox_is_html_payload "$RAW" 2>/dev/null; then
    fail "Получена HTML (/u/ личный кабинет). Укажите подписку /c/... в kox.conf"
    return 1
  fi

  if type kox_decode_subscription_body >/dev/null 2>&1; then
    DECODED=$(kox_decode_subscription_body "$RAW")
  else
    DECODED=$(printf '%s' "$RAW" | base64 -d 2>/dev/null || printf '%s' "$RAW")
  fi
  if type kox_count_lines >/dev/null 2>&1; then
    SERVERS_COUNT=$(kox_count_lines "$DECODED" "$KOX_URI_GREP")
  else
    SERVERS_COUNT=$(printf '%s\n' "$DECODED" | grep -E "$KOX_URI_GREP" 2>/dev/null | wc -l | tr -d ' \n\r')
  fi
  case "$SERVERS_COUNT" in ''|*[!0-9]*) SERVERS_COUNT=0 ;; esac

  [ "$SERVERS_COUNT" -eq 0 ] && { fail "Серверы (vless/hysteria2) не найдены в подписке"; return 1; }

  # Invalidate the CLI server cache so kox servers/switch use fresh data next time
  rm -f /tmp/kox-cli-servers.txt

  ok "Подписка содержит ${W}${SERVERS_COUNT}${N} сервер(ов)"

  # Find the entry (vless или hysteria2) matching the currently configured server.
  # Falls back to the first entry if the current server is not in the subscription.
  CURRENT_HOST="${KOX_SERVER:-}"
  SRV_LINE=""
  if [ -n "$CURRENT_HOST" ]; then
    SRV_LINE=$(printf '%s\n' "$DECODED" | grep -E "$KOX_URI_GREP" | grep "@${CURRENT_HOST}:" | head -1)
    [ -n "$SRV_LINE" ] && info "Нашёл текущий сервер ${W}${CURRENT_HOST}${N} в подписке — обновляю его параметры"
  fi
  if [ -z "$SRV_LINE" ]; then
    SRV_LINE=$(printf '%s\n' "$DECODED" | grep -m1 -E "$KOX_URI_GREP")
    warn "Текущий сервер не найден в подписке — использую первый сервер"
  fi

  local NEW_HOST NEW_PORT NEW_PROTO
  NEW_HOST=$(uri_host "$SRV_LINE"); NEW_PORT=$(uri_port "$SRV_LINE"); [ -z "$NEW_PORT" ] && NEW_PORT=443
  NEW_PROTO=$(uri_proto "$SRV_LINE")
  [ -z "$NEW_HOST" ] && { fail "Не удалось разобрать ссылку сервера"; return 1; }

  # Применяем (vless или hysteria2) единой логикой — обновляет config.json + kox.conf
  kox_apply_server_uri "$SRV_LINE"
  _idx=0
  printf '%s\n' "$DECODED" | grep -E "$KOX_URI_GREP" | while read -r _u; do
    _idx=$((_idx + 1))
    _h=$(uri_host "$_u")
    _p=$(uri_port "$_u"); [ -z "$_p" ] && _p=443
    printf '%s\t%s\t%s\t\t\t%s\n' "$_idx" "$_h" "$_p" "$_u"
  done > /tmp/kox-cli-servers.txt 2>/dev/null || true
  kox_bypass_sync_subscription force >/dev/null 2>&1 || true
  kox_bypass_refresh no-reload 2>/dev/null || true
  ok "config.json и kox.conf обновлены (${NEW_PROTO})"

  kox_restart
  ok "Подписка обновлена: ${W}${NEW_HOST}:${NEW_PORT}${N} (${NEW_PROTO})"
  sep
  info "Серверов в подписке: ${W}${SERVERS_COUNT}${N}. Используйте ${W}kox servers${N} чтобы увидеть все."
}

kox_cron_enable() {
  load_conf
  if [ -z "${KOX_SUB_URL:-}" ]; then
    warn "URL подписки не настроен"
    info "Добавьте KOX_SUB_URL в ${KOXCONF}"
    return 1
  fi
  crontab -l 2>/dev/null | grep -q kox-update && { warn "Авто-обновление уже настроено"; return 0; }
  (crontab -l 2>/dev/null; echo "0 4 * * * /opt/bin/kox update-sub >> /opt/var/log/kox-update.log 2>&1") | crontab -
  ok "Авто-обновление включено (ежедневно в 04:00)"
}

kox_cron_disable() {
  crontab -l 2>/dev/null | grep -v kox-update | crontab -
  ok "Авто-обновление отключено"
}

# ── Habr Shadowsocks (663862): ipset unblock, 100-redirect.sh, dnsmasq ──

_clean_detect_habr_ss() {
  FOUND_HABR=false
  HABR_REPORT=""

  if [ -f /opt/etc/ndm/netfilter.d/100-redirect.sh ]; then
    FOUND_HABR=true
    HABR_REPORT="${HABR_REPORT}  ${Y}→${N} /opt/etc/ndm/netfilter.d/100-redirect.sh\n"
  fi
  if [ -f /opt/etc/unblock.txt ] || [ -f /opt/bin/unblock_ipset.sh ]; then
    FOUND_HABR=true
    HABR_REPORT="${HABR_REPORT}  ${Y}→${N} unblock.txt / unblock_*.sh\n"
  fi
  if [ -f /opt/etc/init.d/S99unblock ]; then
    FOUND_HABR=true
    HABR_REPORT="${HABR_REPORT}  ${Y}→${N} S99unblock (автозапуск ipset)\n"
  fi
  if ipset list unblock >/dev/null 2>&1; then
    FOUND_HABR=true
    HABR_REPORT="${HABR_REPORT}  ${Y}→${N} ipset «unblock» (активен)\n"
  fi
  if iptables-save 2>/dev/null | grep -qE 'match-set unblock|:1082'; then
    FOUND_HABR=true
    HABR_REPORT="${HABR_REPORT}  ${Y}→${N} iptables REDIRECT → порт 1082 (ipset unblock)\n"
  fi
  if iptables-save 2>/dev/null | grep -qE 'dpt:53.*DNAT'; then
    if iptables-save 2>/dev/null | grep 'dpt:53' | grep -q DNAT; then
      FOUND_HABR=true
      HABR_REPORT="${HABR_REPORT}  ${Y}→${N} iptables DNAT DNS (порт 53 → роутер)\n"
    fi
  fi
  if [ -f /opt/etc/dnsmasq.conf ] && grep -q 'unblock.dnsmasq' /opt/etc/dnsmasq.conf 2>/dev/null; then
    FOUND_HABR=true
    HABR_REPORT="${HABR_REPORT}  ${Y}→${N} Entware dnsmasq + unblock.dnsmasq\n"
  fi
  if crontab -l 2>/dev/null | grep -q unblock_ipset; then
    FOUND_HABR=true
    HABR_REPORT="${HABR_REPORT}  ${Y}→${N} cron: unblock_ipset.sh\n"
  fi
}

_clean_habr_iptables() {
  info "Снимаю правила Habr (ipset unblock, порт 1082, DNS DNAT)..."
  _n=0
  while [ "$_n" -lt 20 ]; do
    _n=$((_n + 1))
    iptables -t nat -D PREROUTING -i br0 -p tcp -m set --match-set unblock dst -j REDIRECT --to-ports 1082 2>/dev/null || true
    iptables -t nat -D PREROUTING -i br0 -p udp -m set --match-set unblock dst -j REDIRECT --to-ports 1082 2>/dev/null || true
    iptables -t nat -D PREROUTING -i br0 -p tcp -m set --match-set unblock dst -j REDIRECT --to-port 1082 2>/dev/null || true
    iptables -t nat -D PREROUTING -i br0 -p udp -m set --match-set unblock dst -j REDIRECT --to-port 1082 2>/dev/null || true
    iptables -t nat -D PREROUTING -i br0 -p tcp -m set --match-set unblock dst -j REDIRECT --to-ports 1181 2>/dev/null || true
    iptables -t nat -D PREROUTING -i br0 -p tcp -m set --match-set unblock dst -j REDIRECT --to-ports 1080 2>/dev/null || true
  done
  for PORT in 1082 1080 1081 1181 1090; do
    _n=0
    while [ "$_n" -lt 10 ]; do
      _n=$((_n + 1))
      iptables -t nat -D PREROUTING -p tcp -j REDIRECT --to-ports "$PORT" 2>/dev/null || break
    done
  done
  for IP in 192.168.1.1 192.168.0.1 10.0.0.1 192.168.50.1 192.168.2.1; do
    iptables -t nat -D PREROUTING -i br0 -p udp --dport 53 -j DNAT --to "$IP" 2>/dev/null || true
    iptables -t nat -D PREROUTING -i br0 -p tcp --dport 53 -j DNAT --to "$IP" 2>/dev/null || true
    iptables -t nat -D PREROUTING -i br0 -p udp --dport 53 -j DNAT --to-destination "${IP}:53" 2>/dev/null || true
    iptables -t nat -D PREROUTING -i br0 -p tcp --dport 53 -j DNAT --to-destination "${IP}:53" 2>/dev/null || true
  done
  if [ -f /opt/etc/dnsmasq.conf ]; then
    grep -oE 'listen-address=[0-9.]+' /opt/etc/dnsmasq.conf 2>/dev/null | cut -d= -f2 | while IFS= read -r IP; do
      [ -z "$IP" ] || [ "$IP" = "127.0.0.1" ] && continue
      iptables -t nat -D PREROUTING -i br0 -p udp --dport 53 -j DNAT --to "$IP" 2>/dev/null || true
      iptables -t nat -D PREROUTING -i br0 -p tcp --dport 53 -j DNAT --to "$IP" 2>/dev/null || true
    done
  fi
  ipset flush unblock 2>/dev/null || true
  ipset destroy unblock 2>/dev/null || true
  ok "iptables/ipset Habr сняты"
}

_clean_habr_files() {
  info "Удаляю файлы Habr Shadowsocks..."
  /opt/etc/init.d/S99unblock stop 2>/dev/null || true
  if [ -x /opt/etc/init.d/S56dnsmasq ] && [ -f /opt/etc/dnsmasq.conf ] \
      && grep -q 'unblock.dnsmasq' /opt/etc/dnsmasq.conf 2>/dev/null; then
    /opt/etc/init.d/S56dnsmasq stop 2>/dev/null || true
    sed -i '/unblock\.dnsmasq/d' /opt/etc/dnsmasq.conf 2>/dev/null || true
    ok "Entware dnsmasq (unblock) остановлен"
  fi
  rm -f /opt/etc/ndm/netfilter.d/100-redirect.sh \
        /opt/etc/ndm/fs.d/100-ipset.sh \
        /opt/etc/unblock.txt \
        /opt/etc/unblock.dnsmasq \
        /opt/bin/unblock_ipset.sh \
        /opt/bin/unblock_dnsmasq.sh \
        /opt/bin/unblock_update.sh \
        /opt/etc/init.d/S99unblock \
        /opt/etc/shadowsocks.json 2>/dev/null
  if crontab -l 2>/dev/null | grep -q unblock_ipset; then
    crontab -l 2>/dev/null | grep -v unblock_ipset | crontab - 2>/dev/null || true
    ok "Cron unblock_ipset удалён"
  fi
  ok "Файлы Habr удалены"
}

_clean_habr_shadowsocks() {
  if [ -f /opt/etc/init.d/S22shadowsocks ]; then
    info "Останавливаю Shadowsocks..."
    sed -i 's/^ENABLED=yes/ENABLED=no/' /opt/etc/init.d/S22shadowsocks 2>/dev/null || true
    /opt/etc/init.d/S22shadowsocks stop 2>/dev/null || true
    killall ss-redir ss-local 2>/dev/null || true
    rm -f /opt/etc/init.d/S22shadowsocks 2>/dev/null || true
    ok "Shadowsocks (S22) удалён"
  else
    killall ss-redir ss-local 2>/dev/null || true
  fi
  _clean_habr_iptables
  _clean_habr_files
}

kox_clean_legacy() {
  FORCE_MODE=false
  [ "${1:-}" = "--force" ] && FORCE_MODE=true

  kox_banner
  sep
  printf " ${W}🧹 Очистка устаревших VPN-решений${N}\n"
  sep
  printf "\n"
  info "Сканирую роутер..."
  printf "\n"

  FOUND_ANY=false

  # ── Detect ───────────────────────────────────────────────────────
  FOUND_KVAS=false
  if [ -f /opt/etc/init.d/S96kvas ] || [ -f /opt/bin/kvas ] || [ -d /opt/apps/kvas ]; then
    FOUND_KVAS=true; FOUND_ANY=true
    warn "Найден: ${R}Kvass (KVAS)${N} — старый VPN через SOCKS"
  fi

  FOUND_SS=false
  if [ -f /opt/etc/init.d/S22shadowsocks ] || pgrep -x ss-redir >/dev/null 2>&1 || pgrep -x ss-local >/dev/null 2>&1; then
    FOUND_SS=true; FOUND_ANY=true
    warn "Найден: ${Y}Shadowsocks${N} (ss-redir / S22shadowsocks)"
  fi

  _clean_detect_habr_ss
  if $FOUND_HABR; then
    FOUND_ANY=true
    warn "Найден: ${R}Habr Shadowsocks${N} (остатки ipset/iptables/dnsmasq):"
    printf '%b' "$HABR_REPORT"
  fi

  FOUND_SINGBOX=false
  if [ -f /opt/sbin/sing-box ] && pgrep -x sing-box >/dev/null 2>&1; then
    FOUND_SINGBOX=true; FOUND_ANY=true
    warn "Найден: ${Y}sing-box${N} (запущен)"
  fi

  # Detect stray SOCKS iptables rules (port 1080–1181, 1082 Habr, not our 10808)
  FOUND_IPT=false
  if iptables -t nat -L PREROUTING -n 2>/dev/null | grep -qE 'REDIRECT.*:1(082|080|181|090)'; then
    FOUND_IPT=true; FOUND_ANY=true
    warn "Найдены: старые правила iptables (SOCKS 1082/1080/1181)"
  fi
  if iptables-save 2>/dev/null | grep -q 'match-set unblock'; then
    FOUND_IPT=true; FOUND_ANY=true
    warn "Найдены: iptables ipset «unblock» (Habr/Kvass)"
  fi

  # Detect Keenetic SOCKS interfaces (type=Socks in ndmc)
  FOUND_SOCKS_IF=false
  SOCKS_IFACE_LIST=""
  if command -v ndmc >/dev/null 2>&1; then
    SOCKS_IFACE_LIST=$(ndmc -c 'show interface' 2>/dev/null | awk '
      /^Interface, name =/ { iface=$4; gsub(/"/, "", iface) }
      /type: Socks/         { print iface }
    ')
    if [ -n "$SOCKS_IFACE_LIST" ]; then
      FOUND_SOCKS_IF=true; FOUND_ANY=true
      warn "Найдены: SOCKS-интерфейсы Keenetic:"
      printf '%s\n' "$SOCKS_IFACE_LIST" | while read -r IF; do
        printf "    ${Y}→ %s${N}\n" "$IF"
      done
    fi
  fi

  # Check for old dnsmasq / Habr unblock configs
  FOUND_DNS=false
  if ls /opt/etc/dnsmasq.d/kvas*.conf /opt/etc/kvas.dnsmasq 2>/dev/null | grep -q .; then
    FOUND_DNS=true; FOUND_ANY=true
    warn "Найдены: старые DNS-правила KVAS"
  fi
  if [ -f /opt/etc/dnsmasq.conf ] && grep -q 'unblock.dnsmasq' /opt/etc/dnsmasq.conf 2>/dev/null; then
    FOUND_DNS=true; FOUND_ANY=true
    warn "Найден: Entware dnsmasq (Habr unblock.dnsmasq)"
  fi

  printf "\n"

  if ! $FOUND_ANY; then
    ok "Устаревших VPN-решений не найдено — роутер чистый!"
    sep
    return 0
  fi

  sep
  if $FORCE_MODE; then
    info "Режим --force: удаляю без подтверждения"
  else
    printf " ${W}Найдено устаревшее ПО. Удалить всё? [y/N]:${N} "
    kox_read_tty CONFIRM
    printf "\n"
    if ! kox_confirm_yes "$CONFIRM"; then
      info "Отмена. Ничего не изменено."
      info "Подсказка: без вопроса — ${W}kox clean-legacy --force${N}"
      return 0
    fi
  fi

  sep
  printf " ${W}Удаляю...${N}\n\n"

  # ── Clean Kvass ──────────────────────────────────────────────────
  if $FOUND_KVAS; then
    info "Останавливаю Kvass..."
    /opt/etc/init.d/S96kvas stop 2>/dev/null; sleep 1
    /opt/bin/opkg remove kvas 2>/dev/null || true
    rm -f /opt/etc/init.d/S96kvas \
          /opt/etc/ndm/iflayerchanged.d/kvas-ips-reset \
          /opt/etc/ndm/ifdestroyed.d/kvas-iface-del \
          /opt/etc/ndm/ifcreated.d/kvas-iface-add \
          /opt/etc/ndm/netfilter.d/kvas-nat.sh \
          /opt/etc/cron.5mins/ipset.kvas \
          /opt/etc/dnsmasq.d/kvas.dnsmasq \
          /opt/etc/kvas.dnsmasq \
          /opt/bin/kvas \
          /opt/etc/kvas.conf \
          /opt/etc/kvas.list 2>/dev/null
    rm -rf /opt/apps/kvas /opt/etc/.kvas 2>/dev/null
    iptables -t nat -D PREROUTING -i br0 -p tcp -m set --match-set unblock dst -j REDIRECT --to-ports 1181 2>/dev/null || true
    ipset destroy unblock 2>/dev/null || true
    ok "Kvass удалён"
  fi

  # ── Habr Shadowsocks (https://habr.com/ru/articles/663862/) ─────
  if $FOUND_SS || $FOUND_HABR; then
    _clean_habr_shadowsocks
  elif $FOUND_IPT && iptables-save 2>/dev/null | grep -qE 'unblock|:1082'; then
    _clean_habr_iptables
  fi

  # ── Clean sing-box ───────────────────────────────────────────────
  if $FOUND_SINGBOX; then
    info "Останавливаю sing-box..."
    killall sing-box 2>/dev/null || true
    ok "sing-box остановлен"
  fi

  # ── Clean old iptables rules (generic) ───────────────────────────
  if $FOUND_IPT; then
    info "Удаляю прочие старые правила iptables..."
    for PORT in 1082 1080 1081 1090 1181; do
      _n=0
      while [ "$_n" -lt 8 ]; do
        _n=$((_n + 1))
        iptables -t nat -D PREROUTING -p tcp -j REDIRECT --to-ports "$PORT" 2>/dev/null || break
      done
    done
    ok "Старые правила iptables удалены"
  fi

  # ── Clean old DNS rules ──────────────────────────────────────────
  if $FOUND_DNS; then
    rm -f /opt/etc/dnsmasq.d/kvas*.conf /opt/etc/kvas.dnsmasq 2>/dev/null
    if [ -f /opt/etc/dnsmasq.conf ] && grep -q 'unblock.dnsmasq' /opt/etc/dnsmasq.conf 2>/dev/null; then
      /opt/etc/init.d/S56dnsmasq stop 2>/dev/null || true
      sed -i '/unblock\.dnsmasq/d' /opt/etc/dnsmasq.conf 2>/dev/null || true
    fi
    /opt/etc/init.d/S56dnsmasq restart 2>/dev/null || true
    ok "Старые DNS-правила удалены"
  fi

  # ── Remove Keenetic SOCKS interfaces ────────────────────────────
  if $FOUND_SOCKS_IF; then
    info "Удаляю SOCKS-интерфейсы Keenetic..."
    printf '%s\n' "$SOCKS_IFACE_LIST" | while read -r IF; do
      [ -z "$IF" ] && continue
      ndmc -c "no interface ${IF}" 2>/dev/null && ok "Удалён интерфейс: ${IF}" || warn "Не удалось удалить: ${IF} (сделайте вручную в веб-интерфейсе)"
    done
  fi

  printf "\n"
  sep
  ok "${W}Очистка завершена!${N}"

  # Восстановить правила KOX после снятия Habr
  if [ ! -f /tmp/kox-vpn-off ] && pgrep xray >/dev/null 2>&1; then
    info "Применяю правила KOX Shield..."
    if type kox_apply_nat_rules >/dev/null 2>&1; then
      kox_apply_nat_rules 2>/dev/null && ok "NAT KOX применён (QUIC-блок + XRAY_REDIRECT)"
    elif [ -f /opt/etc/ndm/netfilter.d/99-kox-nat.sh ]; then
      sh /opt/etc/ndm/netfilter.d/99-kox-nat.sh 2>/dev/null
      sh /opt/etc/ndm/netfilter.d/99-kox-nat.sh ip6tables 2>/dev/null || true
      ok "NAT KOX применён"
    fi
  fi

  info "Рекомендуется перезагрузить роутер: ${W}reboot${N}"
  if [ -f /opt/etc/dnsmasq.conf ] && grep -q 'listen-address=192.168' /opt/etc/dnsmasq.conf 2>/dev/null; then
    warn "Если DNS «плывёт» — в веб-интерфейсе Keenetic отключите «Перенаправление DNS» (opkg dns-override)"
  fi
  info "Опционально: ${W}opkg remove shadowsocks-libev-ss-redir shadowsocks-libev-config${N}"
  sep
  printf "\n"
}

kox_bot_setup() {
  load_conf
  kox_banner

  # ── Проверка: уже настроен? ──────────────────────────────────────
  ALREADY_TOKEN="${KOX_BOT_TOKEN:-}"
  ALREADY_ADMIN="${KOX_ADMIN_ID:-}"
  if [ -n "$ALREADY_TOKEN" ] && [ -n "$ALREADY_ADMIN" ]; then
    sep
    ok "${W}Telegram бот уже настроен!${N}"
    sep
    info "Токен: ${W}${ALREADY_TOKEN%%:*}:****${N}"
    info "Admin ID: ${W}${ALREADY_ADMIN}${N}"
    sep
    printf "\n  Хотите сбросить настройки и настроить заново? [y/N]: "
    read -r RESET_CONFIRM </dev/tty
    printf "\n"
    case "$RESET_CONFIRM" in
      y|Y|yes|YES|д|Д)
        info "Сбрасываю настройки..."
        sed -i '/^KOX_BOT_TOKEN=/d' "$KOXCONF" 2>/dev/null
        sed -i '/^KOX_ADMIN_ID=/d' "$KOXCONF" 2>/dev/null
        ok "Настройки сброшены"
        printf "\n"
        ;;
      *)
        info "Отмена. Текущие настройки сохранены."
        printf "\n"
        return 0
        ;;
    esac
  fi

  sep
  printf " ${W}🤖 Мастер настройки Telegram бота KOX Shield${N}\n"
  sep
  printf "\n"

  # ── Шаг 1: BotFather ────────────────────────────────────────────
  printf " ${W}Шаг 1 из 3 — Создайте Telegram бота${N}\n\n"
  printf "  1. Откройте Telegram и перейдите к боту ${C}@BotFather${N}\n"
  printf "     Ссылка: $(hyperlink 'https://t.me/BotFather' 'https://t.me/BotFather')\n\n"
  printf "  2. Отправьте команду: ${W}/newbot${N}\n\n"
  printf "  3. Введите название бота (например: ${W}My KOX Shield${N})\n\n"
  printf "  4. Введите username бота (должен заканчиваться на ${W}bot${N},\n"
  printf "     например: ${W}mykoxshield_bot${N})\n\n"
  printf "  5. BotFather пришлёт вам токен вида:\n"
  printf "     ${Y}1234567890:ABCDefGHIJKLmnoPQRSTuvwXYZ${N}\n\n"
  sep
  printf " ${C}Вставьте токен бота сюда:${N} "
  read -r INPUT_TOKEN </dev/tty
  # Strip any accidental whitespace
  INPUT_TOKEN=$(printf '%s' "$INPUT_TOKEN" | tr -d ' \t\r\n')
  printf "\n"

  # Validate token format (relaxed: digits:base64url, no strict length)
  printf '%s' "$INPUT_TOKEN" | grep -qE '^[0-9]+:[A-Za-z0-9_-]+$' || {
    fail "Неверный формат токена."
    printf "  Ожидается вид: ${Y}1234567890:ABCDefGHIJKLmnoPQRSTuvwXYZ${N}\n"
    printf "  Получить токен можно у ${C}@BotFather${N} командой /newbot\n\n"
    return 1
  }

  # Test token via Telegram API (through VPN proxy like bot does)
  info "Проверяю токен через Telegram API..."
  BOT_INFO=$(curl -fsSL -x "socks5h://127.0.0.1:10809" --max-time 10 \
    "https://api.telegram.org/bot${INPUT_TOKEN}/getMe" 2>/dev/null)
  # Fallback: try direct if proxy unavailable (VPN may not be running yet)
  if [ -z "$BOT_INFO" ]; then
    BOT_INFO=$(curl -fsSL --max-time 10 \
      "https://api.telegram.org/bot${INPUT_TOKEN}/getMe" 2>/dev/null)
  fi

  BOT_OK=$(printf '%s' "$BOT_INFO" | grep -o '"ok":true' || true)
  BOT_USERNAME=$(printf '%s' "$BOT_INFO" | grep -o '"username":"[^"]*"' | cut -d'"' -f4)

  if [ -n "$BOT_OK" ] && [ -n "$BOT_USERNAME" ]; then
    ok "Токен действителен! Бот: ${W}@${BOT_USERNAME}${N}"
  else
    warn "Не удалось проверить токен через API (нет доступа к Telegram)."
    printf "  Убедитесь, что токен скопирован точно от ${C}@BotFather${N}.\n"
    printf "  Продолжаем — токен будет проверен при запуске бота.\n\n"
    BOT_USERNAME=""
  fi
  printf "\n"

  # Save token to kox.conf
  _conf_set() {
    local KEY="$1" VAL="$2"
    if [ ! -f "$KOXCONF" ]; then
      printf '%s="%s"\n' "$KEY" "$VAL" > "$KOXCONF"
    elif grep -q "^${KEY}=" "$KOXCONF"; then
      sed -i "s|^${KEY}=.*|${KEY}=\"${VAL}\"|" "$KOXCONF"
    else
      printf '\n%s="%s"\n' "$KEY" "$VAL" >> "$KOXCONF"
    fi
  }
  _conf_set "KOX_BOT_TOKEN" "$INPUT_TOKEN"

  # ── Шаг 2: Ваш Telegram ID ──────────────────────────────────────
  sep
  printf " ${W}Шаг 2 из 3 — Узнайте ваш Telegram ID${N}\n\n"
  printf "  Бот будет управляться только вами — для этого нужен\n"
  printf "  ваш числовой Telegram ID.\n\n"
  printf "  ${W}Способ 1:${N} Откройте ${C}@userinfobot${N} и нажмите /start\n"
  printf "  Ссылка: $(hyperlink 'https://t.me/userinfobot' 'https://t.me/userinfobot')\n\n"
  printf "  ${W}Способ 2:${N} Напишите ${C}/start${N} своему новому боту —\n"
  printf "  он ответит сообщением с вашим ID.\n\n"
  printf "  Пример ID: ${Y}108707475${N}\n\n"
  sep
  printf " ${C}Вставьте ваш Telegram ID сюда:${N} "
  read -r INPUT_ADMIN_ID </dev/tty
  INPUT_ADMIN_ID=$(printf '%s' "$INPUT_ADMIN_ID" | tr -d ' \t\r\n')
  printf "\n"

  # Validate numeric ID
  printf '%s' "$INPUT_ADMIN_ID" | grep -qE '^[0-9]{5,15}$' || {
    fail "Неверный ID. Ожидается числовой ID, например: ${Y}108707475${N}"
    return 1
  }

  _conf_set "KOX_ADMIN_ID" "$INPUT_ADMIN_ID"
  ok "Admin ID сохранён: ${W}${INPUT_ADMIN_ID}${N}"
  printf "\n"

  # Ensure default conf values exist
  for KEY_VAL in \
    'KOX_AUTO_UPGRADE="no"' \
    'KOX_AUTO_LIST_UPDATE="no"' \
    'KOX_UPGRADE_NOTIFY="yes"' \
    'KOX_LIST_NOTIFY="yes"'
  do
    KEY="${KEY_VAL%%=*}"
    grep -q "^${KEY}=" "$KOXCONF" 2>/dev/null || printf '%s\n' "$KEY_VAL" >> "$KOXCONF"
  done

  # ── Шаг 3: Запуск бота ──────────────────────────────────────────
  sep
  printf " ${W}Шаг 3 из 3 — Запускаю бота${N}\n\n"

  if [ -f "$BOT_INIT" ]; then
    info "Запускаю Telegram бота..."
    "$BOT_INIT" restart >/dev/null 2>&1
    sleep 3
    if pgrep -f kox-bot >/dev/null 2>&1; then
      ok "Бот запущен!"
    else
      warn "Бот не запустился — проверьте токен командой: ${W}kox bot${N}"
    fi
  else
    warn "init-скрипт бота не найден (${BOT_INIT})"
  fi

  printf "\n"
  sep
  printf " ${G}✓  Настройка завершена!${N}\n\n"
  if [ -n "$BOT_USERNAME" ]; then
    printf "  Перейдите в вашего бота и нажмите ${W}/start${N}:\n"
    printf "  ${C}https://t.me/${BOT_USERNAME}${N}\n\n"
  else
    printf "  Найдите вашего бота в Telegram и нажмите ${W}/start${N}\n\n"
  fi
  printf "  После этого бот пришлёт главное меню управления.\n\n"
  sep
  printf "\n"
}

kox_bot() {
  load_conf
  sep
  info "${W}Telegram Bot статус:${N}"
  sep
  if [ -f "$BOT_INIT" ]; then
    "$BOT_INIT" status 2>/dev/null
  else
    warn "Telegram bot не установлен"
  fi
  if [ -n "${KOX_BOT_TOKEN:-}" ]; then
    info "Token: ${W}${KOX_BOT_TOKEN%%:*}:****${N}"
  else
    warn "Bot token не настроен"
  fi
  if [ -n "${KOX_ADMIN_ID:-}" ]; then
    info "Admin ID: ${W}${KOX_ADMIN_ID}${N}"
  else
    warn "Admin ID не установлен"
    info "Напишите боту — он ответит вашим Telegram ID"
    info "Затем: ${W}kox admin set <ID>${N}"
  fi
  sep
}

kox_admin() {
  SUBCMD="${1:-}"
  case "$SUBCMD" in
    set)
      NEW_ID="${2:-}"
      [ -z "$NEW_ID" ] && fail "Укажите ID: kox admin set 123456789" && return 1
      printf '%s' "$NEW_ID" | grep -qE '^[0-9]+$' || { fail "ID должен быть числом"; return 1; }

      if [ ! -f "$KOXCONF" ]; then
        printf 'KOX_ADMIN_ID="%s"\n' "$NEW_ID" > "$KOXCONF"
      elif grep -q 'KOX_ADMIN_ID' "$KOXCONF"; then
        sed -i "s|^KOX_ADMIN_ID=.*|KOX_ADMIN_ID=\"${NEW_ID}\"|" "$KOXCONF"
      else
        printf '\nKOX_ADMIN_ID="%s"\n' "$NEW_ID" >> "$KOXCONF"
      fi

      ok "Admin ID установлен: ${W}${NEW_ID}${N}"

      if [ -f "$BOT_INIT" ]; then
        info "Перезапускаю Telegram бота..."
        "$BOT_INIT" restart >/dev/null 2>&1 && ok "Бот перезапущен" || warn "Не удалось перезапустить бота"
      fi
      ;;
    show)
      load_conf
      if [ -n "${KOX_ADMIN_ID:-}" ]; then
        info "Admin ID: ${W}${KOX_ADMIN_ID}${N}"
      else
        warn "Admin ID не установлен"
      fi
      ;;
    *)
      info "Использование:"
      info "  kox admin set <telegram_id>   — назначить администратора"
      info "  kox admin show                — показать администратора"
      ;;
  esac
}

KOX_LISTS_DIR="/opt/etc/xray/lists"
KOX_LISTS_LOADED="/opt/etc/xray/lists/kox-lists-loaded.conf"

# Миграция: старый путь kox-lists-loaded.conf → новый внутри lists/
_OLD_LL="/opt/etc/xray/kox-lists-loaded.conf"
if [ -f "$_OLD_LL" ] && [ ! -f "$KOX_LISTS_LOADED" ]; then
  mkdir -p "$KOX_LISTS_DIR"
  cp "$_OLD_LL" "$KOX_LISTS_LOADED" 2>/dev/null && rm -f "$_OLD_LL" 2>/dev/null || true
fi
unset _OLD_LL

_list_is_loaded() { grep -qx "$1" "$KOX_LISTS_LOADED" 2>/dev/null; }
_list_mark_loaded() {
  touch "$KOX_LISTS_LOADED"
  grep -qx "$1" "$KOX_LISTS_LOADED" 2>/dev/null || printf '%s\n' "$1" >> "$KOX_LISTS_LOADED"
}
_list_unmark_loaded() {
  [ -f "$KOX_LISTS_LOADED" ] && grep -v "^${1}$" "$KOX_LISTS_LOADED" > /tmp/kox-ll.tmp && mv /tmp/kox-ll.tmp "$KOX_LISTS_LOADED"
}
_list_fetch_cat() {
  mkdir -p "$KOX_LISTS_DIR"
  kox_fetch_list_rel "${1}.txt" "${KOX_LISTS_DIR}/${1}.txt"
}
_list_fetch_categories_json() {
  mkdir -p "$KOX_LISTS_DIR"
  kox_fetch_list_rel "categories.json" "${KOX_LISTS_DIR}/categories.json"
}

_list_add_entries() {
  SLUG="$1"; FILE="${KOX_LISTS_DIR}/${SLUG}.txt"
  [ -f "$FILE" ] || { fail "Файл ${SLUG}.txt не найден"; return 1; }
  APPLIED="${KOX_LISTS_DIR}/.applied-${SLUG}"
  printf '' > "$APPLIED"
  ADDED_D=0; ADDED_IP=0; SKIP_D=0; SKIP_IP=0
  while IFS= read -r LINE; do
    case "$LINE" in '#'*|'') continue ;; esac
    if printf '%s' "$LINE" | grep -qE '^[0-9a-f:.]+/[0-9]+$'; then
      kox_validate_ip_cidr "$LINE" || continue
      if grep -qF "\"${LINE}\"" "$CONF" 2>/dev/null; then
        SKIP_IP=$((SKIP_IP+1))
      elif grep -q "$IP_MARKER" "$CONF"; then
        _line=$(printf '          "%s",' "$LINE")
        kox_config_insert_line "$CONF" "$IP_MARKER" "$_line" || continue
        printf 'cidr:%s\n' "$LINE" >> "$APPLIED"; ADDED_IP=$((ADDED_IP+1))
      fi
    else
      kox_validate_domain "$LINE" || continue
      if grep -qF "\"domain:${LINE}\"" "$CONF" 2>/dev/null; then
        SKIP_D=$((SKIP_D+1))
      elif grep -q "$DOMAIN_MARKER" "$CONF"; then
        _line=$(printf '          "domain:%s",' "$LINE")
        kox_config_insert_line "$CONF" "$DOMAIN_MARKER" "$_line" || continue
        printf 'domain:%s\n' "$LINE" >> "$APPLIED"; ADDED_D=$((ADDED_D+1))
      fi
    fi
  done < "$FILE"
  printf '%d %d %d %d' "$ADDED_D" "$ADDED_IP" "$SKIP_D" "$SKIP_IP"
}

_list_remove_entries() {
  SLUG="$1"; APPLIED="${KOX_LISTS_DIR}/.applied-${SLUG}"
  [ -f "$APPLIED" ] || { warn "Нет данных для ${SLUG}"; return 0; }
  REM_D=0; REM_IP=0
  while IFS= read -r ENTRY; do
    case "$ENTRY" in
      domain:*) DOM="${ENTRY#domain:}"
        grep -vF "\"domain:${DOM}\"" "$CONF" > /tmp/kox-c.tmp && mv /tmp/kox-c.tmp "$CONF"
        REM_D=$((REM_D+1)) ;;
      cidr:*)   IP="${ENTRY#cidr:}"
        grep -vF "\"${IP}\"" "$CONF" > /tmp/kox-c.tmp && mv /tmp/kox-c.tmp "$CONF"
        REM_IP=$((REM_IP+1)) ;;
    esac
  done < "$APPLIED"
  rm -f "$APPLIED"
  printf '%d %d' "$REM_D" "$REM_IP"
}

_list_print_menu() {
  # Prints numbered menu, returns slug lookup table to /tmp/kox-slugmap
  CATS_FILE="${KOX_LISTS_DIR}/categories.json"
  LOADED=$(cat "$KOX_LISTS_LOADED" 2>/dev/null || echo "")
  printf '' > /tmp/kox-slugmap
  N=0
  jq -r '.categories[] | "\(.slug)|\(.emoji)|\(.name)|\(.domains)|\(.cidrs)"' "$CATS_FILE" 2>/dev/null | \
  while IFS='|' read -r SLUG EMJ NAME DOMS CIDRS; do
    N=$((N+1))
    STATUS=" "; printf '%s' "$LOADED" | grep -qx "$SLUG" && STATUS="✓"
    CNT="${DOMS}д"; [ "$CIDRS" -gt 0 ] 2>/dev/null && CNT="${CNT}+${CIDRS}ip"
    printf "%2d. [%s] %s %-28s %s\n" "$N" "$STATUS" "$EMJ" "$NAME" "($CNT)"
    printf '%d=%s\n' "$N" "$SLUG" >> /tmp/kox-slugmap
  done
}

_slug_from_arg() {
  # Resolves number or slug to slug; prints resolved slug
  ARG="$1"
  if printf '%s' "$ARG" | grep -qE '^[0-9]+$'; then
    grep "^${ARG}=" /tmp/kox-slugmap 2>/dev/null | cut -d= -f2
  else
    printf '%s' "$ARG"
  fi
}

kox_list_cats() {
  CATS_FILE="${KOX_LISTS_DIR}/categories.json"
  if [ ! -f "$CATS_FILE" ]; then
    info "Загружаю список категорий..."; _list_fetch_categories_json || { fail "Нет подключения"; return 1; }
  fi
  sep; info "${W}Доступные категории доменов:${N}  ✓ = уже загружена"; sep
  _list_print_menu
  sep
  printf "\n"
  info "Загрузить одну:      ${W}kox list-load 2${N}        (по номеру)"
  info "Загрузить несколько: ${W}kox list-load 1 2 5${N}    (несколько)"
  info "Загрузить все:       ${W}kox list-load all${N}"
  info "Удалить:             ${W}kox list-remove 2${N}"
  info "Обновления:          ${W}kox list-check${N}"
  printf "\n"
}

_load_one_slug() {
  S="$1"
  if _list_is_loaded "$S"; then
    warn "Уже загружена: ${W}${S}${N}"
    return 0
  fi
  printf ' %s  ' "$S"
  _list_fetch_cat "$S" >/dev/null 2>&1 || { printf '%s\n' "— ошибка загрузки"; return 1; }
  RES=$(_list_add_entries "$S")
  D=$(printf '%s' "$RES" | cut -d' ' -f1); I=$(printf '%s' "$RES" | cut -d' ' -f2)
  SD=$(printf '%s' "$RES" | cut -d' ' -f3); SI=$(printf '%s' "$RES" | cut -d' ' -f4)
  _list_mark_loaded "$S"
  if [ "$D" -gt 0 ] || [ "$I" -gt 0 ]; then
    printf '→ %s+%s новых\n' "$D" "$I"
  else
    printf '→ уже было (%sд+%sip)\n' "$SD" "$SI"
  fi
}

kox_list_load() {
  CATS_FILE="${KOX_LISTS_DIR}/categories.json"
  [ -f "$CATS_FILE" ] || _list_fetch_categories_json

  # No args: show interactive menu
  if [ $# -eq 0 ]; then
    sep; info "${W}Загрузка категорий в туннель${N}  (✓ = уже загружена)"; sep
    _list_print_menu
    sep
    printf "\n  Введите номера или названия через пробел\n"
    printf "  (например: ${W}1 3 5${N}  или  ${W}telegram youtube${N}  или  ${W}all${N}): "
    read -r INPUT </dev/tty 2>/dev/null || INPUT=""
    [ -z "$INPUT" ] && info "Отмена." && return 0
    set -- $INPUT
  fi

  # "all" — load everything
  if [ "$1" = "all" ]; then
    sep; info "${W}Загружаю все категории...${N}"; sep
    SLUGS=$(jq -r '.categories[].slug' "$CATS_FILE" 2>/dev/null || \
            grep '"slug"' "$CATS_FILE" | sed 's/.*"slug": *"\([^"]*\)".*/\1/')
    TOTAL_D=0; TOTAL_IP=0
    for S in $SLUGS; do
      _list_fetch_cat "$S" >/dev/null 2>&1
      RES=$(_list_add_entries "$S")
      D=$(printf '%s' "$RES" | cut -d' ' -f1); I=$(printf '%s' "$RES" | cut -d' ' -f2)
      TOTAL_D=$((TOTAL_D+D)); TOTAL_IP=$((TOTAL_IP+I))
      _list_mark_loaded "$S"
      ok "${S}: +${D}д +${I}ip"
    done
    sep; ok "Итого: ${W}${TOTAL_D}${N} доменов, ${W}${TOTAL_IP}${N} IP/подсетей"
  else
    # One or more numbers/slugs
    # Build slug map first (in case user passed numbers)
    _list_print_menu >/dev/null 2>/dev/null
    sep; info "${W}Загружаю выбранные категории:${N}"; sep
    for ARG in "$@"; do
      SLUG=$(_slug_from_arg "$ARG")
      if [ -z "$SLUG" ]; then
        fail "Неизвестный номер или категория: ${ARG}"
        continue
      fi
      _load_one_slug "$SLUG"
    done
  fi

  sep; info "Перезапускаю Xray..."; sep
  kox_reload_config && ok "Xray перезапущен" || fail "Ошибка перезапуска"
}

kox_list_remove() {
  CATS_FILE="${KOX_LISTS_DIR}/categories.json"
  [ -f "$CATS_FILE" ] || _list_fetch_categories_json

  # No args: show interactive menu of loaded categories
  if [ $# -eq 0 ]; then
    LOADED=$(cat "$KOX_LISTS_LOADED" 2>/dev/null | grep -v '^$')
    if [ -z "$LOADED" ]; then warn "Нет загруженных категорий"; return 0; fi
    sep; info "${W}Загруженные категории:${N}"; sep
    N=0
    printf '%s\n' "$LOADED" | while IFS= read -r S; do
      N=$((N+1))
      printf "  %2d. ✓ %s\n" "$N" "$S"
    done
    sep
    printf "\n  Введите номера/названия для удаления (или ${W}all${N}): "
    read -r INPUT </dev/tty 2>/dev/null || INPUT=""
    [ -z "$INPUT" ] && info "Отмена." && return 0
    set -- $INPUT
  fi

  _list_print_menu >/dev/null 2>/dev/null

  if [ "$1" = "all" ]; then
    sep; info "${W}Удаляю все загруженные категории...${N}"; sep
    TOTAL_D=0; TOTAL_IP=0
    while IFS= read -r S; do
      [ -z "$S" ] && continue
      RES=$(_list_remove_entries "$S")
      D=$(printf '%s' "$RES" | cut -d' ' -f1); I=$(printf '%s' "$RES" | cut -d' ' -f2)
      TOTAL_D=$((TOTAL_D+D)); TOTAL_IP=$((TOTAL_IP+I))
      _list_unmark_loaded "$S"
      ok "${S}: -${D}д -${I}ip"
    done < "${KOX_LISTS_LOADED:-/dev/null}"
    ok "Итого удалено: ${W}${TOTAL_D}${N} доменов, ${W}${TOTAL_IP}${N} IP/подсетей"
  else
    sep; info "${W}Удаляю выбранные категории:${N}"; sep
    for ARG in "$@"; do
      SLUG=$(_slug_from_arg "$ARG")
      [ -z "$SLUG" ] && fail "Неизвестно: ${ARG}" && continue
      _list_is_loaded "$SLUG" || { warn "${SLUG}: не загружена"; continue; }
      RES=$(_list_remove_entries "$SLUG")
      D=$(printf '%s' "$RES" | cut -d' ' -f1); I=$(printf '%s' "$RES" | cut -d' ' -f2)
      _list_unmark_loaded "$SLUG"
      ok "${SLUG}: удалено ${D}д+${I}ip"
    done
  fi

  sep; info "Перезапускаю Xray..."; sep
  kox_reload_config && ok "Xray перезапущен" || fail "Ошибка перезапуска"
}

kox_list_check() {
  info "Проверяю обновления списков..."
  LOCAL_VER=$(cat "${KOX_LISTS_DIR}/LISTS_VERSION" 2>/dev/null | tr -d '[:space:]')
  REMOTE_VER=$(kox_fetch_list_text "LISTS_VERSION" 10 2>/dev/null | tr -d '[:space:]')
  if [ -z "$REMOTE_VER" ] || ! printf '%s' "$REMOTE_VER" | grep -qE '^[0-9]'; then
    fail "Не удалось получить версию списков"; return 1
  fi
  CUR_INT=$(printf '%s' "${LOCAL_VER:-0}" | tr -d '.'); REM_INT=$(printf '%s' "$REMOTE_VER" | tr -d '.')
  if [ "$REM_INT" -le "${CUR_INT:-0}" ] 2>/dev/null; then
    ok "Списки актуальны: ${W}v${REMOTE_VER}${N}"
  else
    warn "Доступно обновление: ${W}v${REMOTE_VER}${N} (текущая: ${LOCAL_VER:-нет})"
    info "Для обновления: ${W}kox list-update${N}"
  fi
}

kox_list_update() {
  info "Обновляю списки (GitHub / зеркало KOX)..."
  mkdir -p "$KOX_LISTS_DIR"
  REMOTE_VER=$(kox_fetch_list_text "LISTS_VERSION" 10 2>/dev/null | tr -d '[:space:]')
  [ -z "$REMOTE_VER" ] && fail "Нет подключения" && return 1
  ! printf '%s' "$REMOTE_VER" | grep -qE '^[0-9]' && fail "Некорректная версия списков" && return 1
  LOCAL_VER=$(cat "${KOX_LISTS_DIR}/LISTS_VERSION" 2>/dev/null | tr -d '[:space:]')
  CUR_INT=$(printf '%s' "${LOCAL_VER:-0}" | tr -d '.'); REM_INT=$(printf '%s' "$REMOTE_VER" | tr -d '.')
  if [ "$REM_INT" -le "${CUR_INT:-0}" ] 2>/dev/null; then
    ok "Списки уже актуальны: ${W}v${REMOTE_VER}${N}"; return 0
  fi
  warn "Новая версия: ${W}v${REMOTE_VER}${N}"
  _list_fetch_categories_json || { fail "Ошибка загрузки индекса"; return 1; }
  LOADED=$(cat "$KOX_LISTS_LOADED" 2>/dev/null || echo "")
  if [ -z "$LOADED" ]; then
    printf '%s\n' "$REMOTE_VER" > "${KOX_LISTS_DIR}/LISTS_VERSION"
    ok "Индекс категорий обновлён. Загруженных категорий нет."; return 0
  fi
  printf '%s\n' "$LOADED" | while IFS= read -r S; do
    [ -z "$S" ] && continue
    _list_remove_entries "$S" >/dev/null 2>&1
    _list_fetch_cat "$S" >/dev/null 2>&1
    RES=$(_list_add_entries "$S")
    D=$(printf '%s' "$RES" | cut -d' ' -f1); I=$(printf '%s' "$RES" | cut -d' ' -f2)
    ok "Обновлено ${W}${S}${N}: +${D}д +${I}ip"
  done
  printf '%s\n' "$REMOTE_VER" > "${KOX_LISTS_DIR}/LISTS_VERSION"
  ok "Обновлено до v${REMOTE_VER}"
  kox_reload_config && ok "Xray перезапущен" || fail "Ошибка перезапуска"
}

kox_upgrade() {
  FORCE="${1:-}"
  info "Проверяю обновления KOX Shield..."

  _ver_tmp="/tmp/kox-remote-ver.$$"
  REMOTE_VERSION=""
  if kox_fetch_repo_meta "VERSION" "$_ver_tmp" 12; then
    REMOTE_VERSION=$(tr -d '[:space:]' < "$_ver_tmp")
  fi
  rm -f "$_ver_tmp"

  if [ -z "$REMOTE_VERSION" ] || ! printf '%s' "$REMOTE_VERSION" | grep -qE '^[0-9]{4}\.[0-9]{2}\.[0-9]{2}'; then
    fail "Не удалось получить версию (GitHub / зеркало KOX)"
    info "Проверьте подключение к интернету"
    return 1
  fi

  CUR_INT=$(printf '%s' "$KOX_VERSION"    | tr -d '.')
  REM_INT=$(printf '%s' "$REMOTE_VERSION" | tr -d '.')

  if [ "$REM_INT" -le "$CUR_INT" ] 2>/dev/null; then
    ok "У вас актуальная версия: ${W}v${KOX_VERSION}${N}"
    return 0
  fi

  warn "Доступно обновление: ${W}v${REMOTE_VERSION}${N}  (текущая: v${KOX_VERSION})"
  sep

  _cl_tmp="/tmp/kox-changelog.$$"
  _cl_ok=0
  if kox_fetch_repo_meta "CHANGELOG.md" "$_cl_tmp" 15; then
    _cl_ok=1
    _cl_range=$(kox_changelog_between "$KOX_VERSION" "$REMOTE_VERSION" "$_cl_tmp" 100)
    if [ -n "$_cl_range" ]; then
      _ver_count=$(printf '%s\n' "$_cl_range" | grep '^## ' 2>/dev/null | wc -l | tr -d ' \n\r')
      case "$_ver_count" in ''|*[!0-9]*) _ver_count=0 ;; esac
      if [ "$_ver_count" -gt 1 ] 2>/dev/null; then
        info "${W}Изменения v${KOX_VERSION} → v${REMOTE_VERSION}${N} (${_ver_count} версий):"
      else
        info "${W}Что нового в v${REMOTE_VERSION}:${N}"
      fi
      printf '%s\n' "$_cl_range" | while IFS= read -r LINE; do
        case "$LINE" in
          '## '[0-9]*) printf "  ${W}%s${N}\n" "$LINE" ;;
          '') printf '\n' ;;
          *) printf "  ${C}%s${N}\n" "$LINE" ;;
        esac
      done
    else
      _cl_one=$(awk -v ver="$REMOTE_VERSION" '
        $0 == "## " ver { found=1; next }
        found && /^## / { exit }
        found && !/^[[:space:]]*$/ { print }
      ' "$_cl_tmp" 2>/dev/null)
      if [ -n "$_cl_one" ]; then
        info "${W}Что нового в v${REMOTE_VERSION}:${N}"
        printf '%s\n' "$_cl_one" | while IFS= read -r LINE; do
          printf "  ${C}%s${N}\n" "$LINE"
        done
      else
        warn "Не удалось разобрать CHANGELOG (обновление всё равно доступно)"
      fi
    fi
  else
    warn "CHANGELOG недоступен (CDN / GitHub) — список изменений пропущен"
  fi
  rm -f "$_cl_tmp"

  sep

  # --force: skip interactive prompt (called from bot)
  if [ "$FORCE" != "--force" ]; then
    printf "\n"
    printf "  Установить обновление? [y/N] "
    kox_read_tty ANSWER
    if ! kox_confirm_yes "$ANSWER"; then
        info "Обновление отменено"
        return 0
    fi
  fi

  info "Загружаю обновление (CDN → GitHub)..."
  kox_ensure_https_tools 2>/dev/null

  # Backup current scripts
  cp /opt/bin/kox     /opt/bin/kox.backup     2>/dev/null || true
  cp /opt/bin/kox-bot /opt/bin/kox-bot.backup 2>/dev/null || true

  FAIL=0

  # kox-cli.sh → /opt/bin/kox
  info "  kox-cli.sh..."
  if kox_fetch_repo_upgrade "kox-cli.sh" /tmp/kox-upgrade-cli \
      && [ -s /tmp/kox-upgrade-cli ]; then
    chmod +x /tmp/kox-upgrade-cli
    mv /tmp/kox-upgrade-cli /opt/bin/kox
    ok "kox (консоль) обновлён"
  else
    fail "Ошибка загрузки kox-cli.sh — восстанавливаю backup"
    mv /opt/bin/kox.backup /opt/bin/kox 2>/dev/null || true
    FAIL=1
  fi

  # kox-bot.sh → /opt/bin/kox-bot
  info "  kox-bot.sh..."
  if kox_fetch_repo_upgrade "kox-bot.sh" /tmp/kox-upgrade-bot \
      && [ -s /tmp/kox-upgrade-bot ]; then
    chmod +x /tmp/kox-upgrade-bot
    mv /tmp/kox-upgrade-bot /opt/bin/kox-bot
    ok "kox-bot обновлён"
  else
    warn "Ошибка загрузки kox-bot.sh"
  fi

  # S90kox-bot → /opt/etc/init.d/S90kox-bot
  info "  S90kox-bot..."
  if kox_fetch_repo_upgrade "S90kox-bot" /tmp/kox-upgrade-init \
      && [ -s /tmp/kox-upgrade-init ]; then
    chmod +x /tmp/kox-upgrade-init
    mv /tmp/kox-upgrade-init "$BOT_INIT"
    ok "S90kox-bot обновлён"
  fi

  # kox-watchdog.sh → /opt/etc/kox-watchdog.sh
  info "  kox-watchdog.sh..."
  if kox_fetch_repo_upgrade "kox-watchdog.sh" /tmp/kox-upgrade-wd \
      && [ -s /tmp/kox-upgrade-wd ]; then
    chmod +x /tmp/kox-upgrade-wd
    mv /tmp/kox-upgrade-wd /opt/etc/kox-watchdog.sh
    ok "Watchdog обновлён (/opt/etc/kox-watchdog.sh)"
  else
    warn "Не удалось загрузить kox-watchdog.sh"
  fi

  # kox-lib.sh → /opt/etc/kox-lib.sh
  info "  kox-lib.sh..."
  if kox_fetch_repo_upgrade "kox-lib.sh" /tmp/kox-upgrade-lib \
      && [ -s /tmp/kox-upgrade-lib ]; then
    chmod +x /tmp/kox-upgrade-lib
    mv /tmp/kox-upgrade-lib /opt/etc/kox-lib.sh
    ok "kox-lib обновлён (/opt/etc/kox-lib.sh)"
  else
    warn "Не удалось загрузить kox-lib.sh"
  fi

  # kox-maintenance.sh → /opt/etc/kox-maintenance.sh
  info "  kox-maintenance.sh..."
  if kox_fetch_repo_upgrade "kox-maintenance.sh" /tmp/kox-upgrade-maint \
      && [ -s /tmp/kox-upgrade-maint ]; then
    chmod +x /tmp/kox-upgrade-maint
    mv /tmp/kox-upgrade-maint /opt/etc/kox-maintenance.sh
    ok "Maintenance-скрипт обновлён (/opt/etc/kox-maintenance.sh)"
  else
    warn "Не удалось загрузить kox-maintenance.sh"
  fi

  # 99-kox-nat.sh — полная замена (QUIC-блок для YouTube)
  NAT_FILE="/opt/etc/ndm/netfilter.d/99-kox-nat.sh"
  if kox_install_nat_script; then
    kox_apply_nat_rules 2>/dev/null || true
    ok "NAT-скрипт обновлён (QUIC-блок UDP/443)"
  elif [ -f "$NAT_FILE" ] && ! grep -q "pgrep xray" "$NAT_FILE" 2>/dev/null; then
    sed -i '1a\
\
# Не применять если Xray не запущен — иначе весь трафик уйдёт в никуда\
[ -f /tmp/kox-vpn-off ] && exit 0\
pgrep xray >/dev/null 2>&1 || exit 0' "$NAT_FILE" 2>/dev/null && \
      ok "NAT-скрипт обновлён (добавлена защита от blackhole)" || \
      warn "Не удалось обновить NAT-скрипт"
  else
    warn "Не удалось обновить NAT-скрипт — выполните: kox fix-nat"
  fi

  # S24xray + cron: шаги из НОВОГО /opt/bin/kox (этот процесс ещё со старым кодом в RAM)
  if [ "$FAIL" -eq 0 ] && [ -x /opt/bin/kox ]; then
    sh /opt/bin/kox _upgrade-post 2>/dev/null || true
  fi

  [ "$FAIL" -eq 1 ] && return 1

  sep
  ok "Обновление завершено! Версия: ${W}v${REMOTE_VERSION}${N}"
  info "Перезапускаю Telegram бота..."
  # S90kox-bot restart гасит все процессы бота (и тот, что запустил upgrade) и
  # поднимает один. Замок не трогаем: если watchdog успел поднять бота, start это увидит.
  "$BOT_INIT" restart >/dev/null 2>&1 && ok "Бот перезапущен" || warn "Не удалось запустить бота"
  info "Изменения в консоли вступят в силу в следующем SSH-сеансе"

  # Suggest loading domain lists if none loaded
  LOADED=$(cat "$KOX_LISTS_LOADED" 2>/dev/null | grep -v '^$' | wc -l | tr -d ' ')
  if [ "${LOADED:-0}" -eq 0 ]; then
    sep
    warn "У вас не загружено ни одной категории доменов!"
    info "KOX Shield работает только с доменами из вашего конфига."
    info "Рекомендуем загрузить готовые списки:"
    printf "\n"
    info "  ${W}kox list-cats${N}           — посмотреть доступные категории"
    info "  ${W}kox list-load telegram${N}  — загрузить категорию"
    info "  ${W}kox list-load all${N}       — загрузить все категории сразу"
    printf "\n"
    printf "  Загрузить все категории сейчас? [y/N] "
    read -r ANS </dev/tty 2>/dev/null || ANS=""
    case "$ANS" in
      y|Y|yes|YES|д|Д) kox_list_load all ;;
      *) info "Загрузить позже: ${W}kox list-load all${N}" ;;
    esac
  fi
  sep
}

# ── Server switching from CLI ─────────────────────────────────────────
# Print a TAB-separated list of servers from subscription:
# IDX<TAB>HOST<TAB>PORT<TAB>ENCODED_REMARK<TAB>PING<TAB>VLESS_URL
# Note: REMARK stays URL-encoded in the file. Decoding happens at display
# time via `printf "%b"` to avoid BusyBox subshell pipe quirks where
# %b doesn't interpret \xHH inside $() of `while read` loops.

# Заполнить /tmp/kox-auto-servers.txt (только vless:// строки). Сначала подписка, затем кэш.
kox_populate_auto_servers_file() {
  local RAW DECODED
  load_conf
  if [ -n "${KOX_SUB_URL:-}" ]; then
    RAW=$(curl -fsSL -x socks5h://127.0.0.1:10809 --max-time 10 "$KOX_SUB_URL" 2>/dev/null)
    [ -z "$RAW" ] && RAW=$(curl -fsSL --max-time 10 "$KOX_SUB_URL" 2>/dev/null)
  fi
  if [ -n "$RAW" ]; then
    DECODED=$(printf '%s' "$RAW" | base64 -d 2>/dev/null || printf '%s' "$RAW")
    printf '%s\n' "$DECODED" | grep -E "$KOX_URI_GREP" > /tmp/kox-auto-servers.txt
    [ -s /tmp/kox-auto-servers.txt ] && return 0
  fi
  for cache in /tmp/kox-cli-servers.txt /tmp/kox-servers.txt; do
    if [ -s "$cache" ]; then
      cut -f6- "$cache" 2>/dev/null | grep -E "$KOX_URI_GREP" > /tmp/kox-auto-servers.txt
      [ -s /tmp/kox-auto-servers.txt ] && return 0
    fi
  done
  return 1
}

_fetch_servers() {
  load_conf
  [ -z "${KOX_SUB_URL:-}" ] && { fail "URL подписки не задан"; info "Используйте: ${W}kox sub set <URL>${N}"; return 1; }
  local RAW DECODED
  RAW=$(curl -fsSL -x socks5h://127.0.0.1:10809 --max-time 15 "$KOX_SUB_URL" 2>/dev/null)
  [ -z "$RAW" ] && RAW=$(curl -fsSL --max-time 15 "$KOX_SUB_URL" 2>/dev/null)
  if [ -z "$RAW" ]; then
    for cache in /tmp/kox-cli-servers.txt /tmp/kox-servers.txt; do
      if [ -s "$cache" ]; then
        warn "Подписка недоступна — список из кэша ($cache)"
        cat "$cache"
        return 0
      fi
    done
    fail "Не удалось получить подписку"
    return 1
  fi
  DECODED=$(printf '%s' "$RAW" | base64 -d 2>/dev/null || printf '%s' "$RAW")
  # Номера с 1, как в kox switch. Раньше список шёл с 0, и шестой сервер был под номером 5.
  # Цикл читает файл, а не пайп: на BusyBox Keenetic счётчик внутри «| while» не сохраняется.
  printf '%s\n' "$DECODED" | grep -E "$KOX_URI_GREP" > /tmp/kox-fetch-uris.txt
  local IDX=0 HOST PORT ENCODED_REMARK PING_MS VLINE
  while IFS= read -r VLINE; do
    [ -z "$VLINE" ] && continue
    IDX=$((IDX + 1))
    HOST=$(uri_host "$VLINE")
    PORT=$(uri_port "$VLINE"); [ -z "$PORT" ] && PORT=443
    ENCODED_REMARK=$(printf '%s' "$VLINE" | sed 's/.*#//')
    [ -z "$ENCODED_REMARK" ] && ENCODED_REMARK="$HOST"
    PING_MS=$(ping -c 1 -W 2 "$HOST" 2>/dev/null | grep 'time=' | sed 's/.*time=\([0-9.]*\).*/\1/' | head -1)
    [ -z "$PING_MS" ] && PING_MS="—"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${IDX}" "${HOST}" "${PORT}" "${ENCODED_REMARK}" "${PING_MS}" "${VLINE}"
  done < /tmp/kox-fetch-uris.txt
}

kox_servers() {
  sep
  info "${W}Серверы из подписки:${N}"
  sep
  load_conf
  local CURRENT_SRV
  CURRENT_SRV="${KOX_SERVER:-}"
  [ -z "$CURRENT_SRV" ] && CURRENT_SRV=$(grep -m1 '"address"' "$CONF" 2>/dev/null | sed 's/.*"address": *"\([^"]*\)".*/\1/')
  _fetch_servers > /tmp/kox-cli-servers.txt
  [ ! -s /tmp/kox-cli-servers.txt ] && { warn "Серверы не найдены"; return 1; }
  while IFS='	' read -r IDX HOST PORT ENC_REMARK PING_MS URL; do
    local MARK=" " REMARK PROTO BADGE
    [ "$HOST" = "$CURRENT_SRV" ] && MARK="${G}✓${N}"
    REMARK=$(kox_decode_remark "$ENC_REMARK")
    if uri_is_hy "$URL"; then BADGE="${C}HY2${N}"; else BADGE="${C}VLESS${N}"; fi
    printf "  %s ${W}[%s]${N}  %s  ${W}(%s)${N}\n        ${C}%s:%s${N}  ping=${Y}%s${N} ms\n" \
      "$MARK" "$IDX" "$REMARK" "$BADGE" "$HOST" "$PORT" "$PING_MS"
  done < /tmp/kox-cli-servers.txt
  sep
  info "Переключиться: ${W}kox switch <номер>${N}"
}

kox_switch() {
  local IDX="${1:-}"
  if [ -z "$IDX" ] || ! printf '%s' "$IDX" | grep -qE '^[0-9]+$'; then
    fail "Использование: ${W}kox switch <номер>${N}"
    info "Сначала посмотрите список: ${W}kox servers${N}"
    return 1
  fi

  load_conf
  # Always fetch fresh — never use a stale cache for switching
  info "Получаю актуальный список серверов из подписки..."
  _fetch_servers > /tmp/kox-cli-servers.txt
  [ ! -s /tmp/kox-cli-servers.txt ] && { fail "Не удалось получить список серверов"; return 1; }

  local SRV_LINE HOST PORT ENC_REMARK REMARK VLESS_URL
  SRV_LINE=$(grep "^${IDX}	" /tmp/kox-cli-servers.txt | head -1)
  [ -z "$SRV_LINE" ] && { fail "Сервер #${IDX} не найден. Используйте ${W}kox servers${N}"; return 1; }
  HOST=$(printf '%s' "$SRV_LINE"     | cut -f2)
  PORT=$(printf '%s' "$SRV_LINE"     | cut -f3)
  ENC_REMARK=$(printf '%s' "$SRV_LINE" | cut -f4)
  REMARK=$(kox_decode_remark "$ENC_REMARK")
  VLESS_URL=$(printf '%s' "$SRV_LINE" | cut -f6-)

  local CURRENT_SRV PROTO
  CURRENT_SRV="${KOX_SERVER:-}"
  PROTO=$(uri_proto "$VLESS_URL")
  if [ "$HOST" = "$CURRENT_SRV" ]; then
    ok "Уже подключено к этому серверу: ${W}${REMARK}${N}"
    return 0
  fi

  [ -z "$HOST" ] && { fail "Не удалось разобрать ссылку сервера"; return 1; }

  sep
  info "${W}Переключаюсь на: ${REMARK}${N}"
  info "Адрес: ${W}${HOST}:${PORT:-443}${N}  Протокол: ${W}${PROTO}${N}"
  sep

  # Step 1: pre-flight (TCP/TLS для vless; ping для hysteria/QUIC)
  info "1/4 — проверяю доступность сервера..."
  local PRE_OK=0
  if [ "$PROTO" = "vless" ]; then
    for i in 1 2 3; do
      if curl -s -o /dev/null -k --connect-timeout 3 --max-time 5 "https://${HOST}:${PORT:-443}/" 2>/dev/null; then
        PRE_OK=1; break
      fi
      sleep 1
    done
  fi
  [ "$PRE_OK" = "0" ] && ping -c 1 -W 2 "$HOST" >/dev/null 2>&1 && PRE_OK=1
  [ "$PRE_OK" = "0" ] && { fail "Сервер недоступен. Текущий VPN не тронут."; return 1; }
  ok "Сервер доступен"

  # Step 2: backup + apply config (vless или hysteria2)
  info "2/4 — применяю новый конфиг (${PROTO})..."
  cp "$CONF"    /tmp/kox-config-backup.json 2>/dev/null
  cp "$KOXCONF" /tmp/kox-conf-backup        2>/dev/null
  cp "$HYSTERIA_CONF" /tmp/kox-hy-backup.yaml 2>/dev/null
  kox_apply_server_uri "$VLESS_URL"
  ok "Конфиг применён"

  # Step 3: restart xray
  info "3/4 — перезапускаю Xray..."
  killall xray 2>/dev/null; sleep 2
  kox_xray_start
  local XRAY_UP=0
  for i in 1 2 3 4 5 6 7 8 9 10; do
    pgrep xray >/dev/null 2>&1 && netstat -ln 2>/dev/null | grep -q ':10808 ' && { XRAY_UP=1; break; }
    sleep 1
  done
  [ "$XRAY_UP" = "1" ] && ok "Xray запущен" || warn "Xray не открыл порт 10808"

  # Step 4: tunnel test
  info "4/4 — тестирую VPN-туннель..."
  local TUNNEL_OK=0 HTTP_CODE=000
  for i in 1 2 3 4; do
    HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" \
      -x socks5h://127.0.0.1:10809 --max-time 3 \
      "https://api.telegram.org" 2>/dev/null)
    case "$HTTP_CODE" in
      000|"") sleep 1 ;;
      *)      TUNNEL_OK=1; break ;;
    esac
  done

  if [ "$TUNNEL_OK" = "1" ]; then
    kox_bypass_refresh no-reload 2>/dev/null || true
    ok "VPN-туннель работает (HTTP $HTTP_CODE)"
    sep
    ok "${W}Переключено на: ${REMARK}${N}"
    sep
    return 0
  fi

  warn "Туннель не отвечает — выполняю откат..."
  cp /tmp/kox-config-backup.json "$CONF"    2>/dev/null
  cp /tmp/kox-conf-backup        "$KOXCONF" 2>/dev/null
  cp /tmp/kox-hy-backup.yaml     "$HYSTERIA_CONF" 2>/dev/null
  # Восстанавливаем движок предыдущего протокола
  load_conf
  if [ "${KOX_PROTO:-vless}" = "hysteria2" ]; then kox_hysteria_start; else kox_hysteria_stop; fi
  killall xray 2>/dev/null; sleep 2
  kox_xray_start
  for i in 1 2 3 4 5 6 7 8 9 10; do
    pgrep xray >/dev/null 2>&1 && netstat -ln 2>/dev/null | grep -q ':10808 ' && break
    sleep 1
  done
  sep
  fail "Переключение отменено — туннель не работает на новом сервере"
  info "Восстановлен предыдущий конфиг"
  sep
  return 1
}

# ── Auto-switch: find and switch to best reachable server ─────────────
# Usage: kox switch-auto [--quiet]
# Called by watchdog or manually. Finds the first server in the
# subscription that passes a pre-flight TCP check, excluding the
# currently broken one, and switches to it.
# Returns 0 on success (exits with new server name in stdout if --quiet).
kox_switch_auto() {
  local QUIET="${1:-}"
  load_conf
  [ -z "${KOX_SUB_URL:-}" ] && [ ! -s /tmp/kox-cli-servers.txt ] && [ ! -s /tmp/kox-servers.txt ] && {
    fail "KOX_SUB_URL не задан и нет кэша серверов (выполните kox servers)"
    return 1
  }

  [ "$QUIET" != "--quiet" ] && { sep; info "${W}Авто-переключение на резервный сервер...${N}"; sep; }

  if ! kox_populate_auto_servers_file; then
    fail "Не удалось получить список серверов (подписка и кэш недоступны)"
    return 1
  fi
  load_conf
  kox_prioritize_backup_server /tmp/kox-auto-servers.txt
  if [ ! -s /tmp/kox-cli-servers.txt ] && [ -s /tmp/kox-auto-servers.txt ]; then
    cp /tmp/kox-auto-servers.txt /tmp/kox-servers.txt 2>/dev/null || true
  fi
  if [ -n "${KOX_BACKUP_HOST:-}" ] && [ "$QUIET" != "--quiet" ]; then
    info "Резервный сервер: ${W}${KOX_BACKUP_REMARK:-$KOX_BACKUP_HOST}${N} — проверяю первым"
  fi

  # Current active server — skip it (it's presumably broken)
  local CURRENT_HOST
  CURRENT_HOST="${KOX_SERVER:-}"

  local TOTAL
  TOTAL=$(wc -l < /tmp/kox-auto-servers.txt | tr -d ' ')
  [ "$TOTAL" -eq 0 ] && { fail "Серверов в подписке нет"; return 1; }

  [ "$QUIET" != "--quiet" ] && info "Проверяю ${W}${TOTAL}${N} серверов (текущий: ${W}${CURRENT_HOST}${N} пропускаю)..."

  local SWITCHED=0
  while IFS= read -r VLINE; do
    [ -z "$VLINE" ] && continue
    local HOST PORT PROTO ENC_REMARK REMARK
    HOST=$(uri_host "$VLINE")
    PORT=$(uri_port "$VLINE"); [ -z "$PORT" ] && PORT=443
    PROTO=$(uri_proto "$VLINE")

    # Skip current server
    [ "$HOST" = "$CURRENT_HOST" ] && continue

    # Quick pre-flight: TCP+TLS для vless, ping для hysteria/QUIC
    [ "$QUIET" != "--quiet" ] && printf "  Проверяю %s:%s (%s) ... " "$HOST" "${PORT:-443}" "$PROTO"
    local OK=0
    if [ "$PROTO" = "vless" ]; then
      curl -s -o /dev/null -k --connect-timeout 3 --max-time 5 \
        "https://${HOST}:${PORT:-443}/" 2>/dev/null && OK=1
    fi
    [ "$OK" = "0" ] && ping -c 1 -W 2 "$HOST" >/dev/null 2>&1 && OK=1

    if [ "$OK" = "0" ]; then
      [ "$QUIET" != "--quiet" ] && printf "${R}недоступен${N}\n"
      continue
    fi
    [ "$QUIET" != "--quiet" ] && printf "${G}доступен${N}\n"

    ENC_REMARK=$(printf '%s' "$VLINE" | sed 's/.*#//')
    REMARK=$(kox_decode_remark "$ENC_REMARK")
    [ -z "$REMARK" ] && REMARK="$HOST"

    cp "$CONF" /tmp/kox-autoswitch-backup.json 2>/dev/null
    cp "$KOXCONF" /tmp/kox-autoswitch-conf-backup 2>/dev/null
    cp "$HYSTERIA_CONF" /tmp/kox-autoswitch-hy-backup.yaml 2>/dev/null

    # Apply server (vless или hysteria2) — единая логика
    kox_apply_server_uri "$VLINE"

    # Restart xray
    killall xray 2>/dev/null; sleep 2
    kox_xray_start

    # Wait for xray to come up
    local XRAY_UP=0
    for i in 1 2 3 4 5 6 7 8 9 10; do
      pgrep xray >/dev/null 2>&1 && netstat -ln 2>/dev/null | grep -q ':10808 ' && { XRAY_UP=1; break; }
      sleep 1
    done

    # End-to-end tunnel test
    local TUNNEL_OK=0 HTTP_CODE=000
    if [ "$XRAY_UP" = "1" ]; then
      for i in 1 2 3 4; do
        HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" \
          -x socks5h://127.0.0.1:10809 --max-time 5 \
          "https://api.telegram.org" 2>/dev/null)
        case "$HTTP_CODE" in 000|"") sleep 1 ;; *) TUNNEL_OK=1; break ;; esac
      done
    fi

    if [ "$TUNNEL_OK" = "1" ]; then
      SWITCHED=1
      [ "$QUIET" != "--quiet" ] && { sep; ok "${W}Переключено на: ${REMARK}${N}  (${HOST}:${PORT:-443})"; sep; }
      printf '%s' "$REMARK"  # stdout for watchdog to capture
      break
    else
      # Tunnel failed — restore and try next
      cp /tmp/kox-autoswitch-backup.json "$CONF" 2>/dev/null
      cp /tmp/kox-autoswitch-conf-backup "$KOXCONF" 2>/dev/null
      cp /tmp/kox-autoswitch-hy-backup.yaml "$HYSTERIA_CONF" 2>/dev/null
      [ "$QUIET" != "--quiet" ] && warn "Туннель к $HOST не прошёл — пробую следующий"
    fi
  done < /tmp/kox-auto-servers.txt
  # Если ни один не подошёл — вернуть движок к текущему протоколу
  if [ "$SWITCHED" = "0" ]; then
    load_conf
    if [ "${KOX_PROTO:-vless}" = "hysteria2" ]; then kox_hysteria_start; else kox_hysteria_stop; fi
  fi

  [ "$SWITCHED" = "0" ] && { fail "Ни один резервный сервер не прошёл тест"; return 1; }
  return 0
}

# ── Main ──────────────────────────────────────────────────────────────
CMD="${1:-}"
shift 2>/dev/null || true

case "$CMD" in
  dns)
    if [ "${1:-}" = install ]; then kox_dns_update install; exit $?; fi
    [ -x /opt/etc/kox-dns.sh ] || { echo "Сначала kox dns install"; exit 1; }
    exec /opt/etc/kox-dns.sh "$@" ;;
  status)        kox_status ;;
  on)            kox_on ;;
  off)           kox_off ;;
  fix-nat)       kox_fix_nat ;;
  restart)       kox_restart ;;
  test)          kox_test ;;
  server)        kox_server ;;
  stats)         kox_stats ;;
  add)           kox_add_domain "$@" ;;
  del)           kox_del_domain "$@" ;;
  check)         kox_check_domain "$@" ;;
  list)          kox_list_domains ;;
  add-ip)        kox_add_ip "$@" ;;
  del-ip)        kox_del_ip "$@" ;;
  list-ip)       kox_list_ips ;;
  full)
    FCMD="${1:-}"; FIP="${2:-}"
    case "$FCMD" in
      add)
        kox_full_tunnel_add "$FIP" && ok "Весь трафик в туннель: ${W}${FIP}${N}" || fail "IP: kox full add 192.168.1.x" ;;
      del)
        kox_full_tunnel_del "$FIP" && ok "Полный туннель снят: ${W}${FIP}${N}" || fail "Ошибка" ;;
      list|"")
        if [ -s "$KOX_FULL_TUNNEL_FILE" ]; then cat "$KOX_FULL_TUNNEL_FILE"; else info "Список пуст"; fi ;;
      *) fail "Использование: kox full add|del|list [IP]" ;;
    esac
    ;;
  bypass)
    BYCMD="${1:-}"; BYIP="${2:-}"
    case "$BYCMD" in
      add)  kox_bypass_add "$BYIP" ;;
      del)  kox_bypass_del "$BYIP" ;;
      list|"") kox_bypass_list ;;
      lan)
        LANCMD="${2:-}"; LANIP="${3:-}"
        case "$LANCMD" in
          add)  kox_validate_ip_cidr "$LANIP" 2>/dev/null || { fail "IP: kox bypass lan add 192.168.1.x"; exit 1; }
                kox_bypass_lan_add "$LANIP" && ok "LAN без KOX: ${W}${LANIP}${N}" || fail "Ошибка" ;;
          del)  kox_bypass_lan_del "$LANIP" && ok "Убран LAN-обход: ${W}${LANIP}${N}" ;;
          list) [ -f "$KOX_BYPASS_LAN_FILE" ] && cat "$KOX_BYPASS_LAN_FILE" || info "Список пуст" ;;
          *) fail "Использование: kox bypass lan add|del|list [IP]" ;;
        esac
        ;;
      *) fail "Использование: kox bypass add|del|list [IP] | kox bypass lan add|del|list [IP]" ;;
    esac
    ;;
  log)           kox_log ;;
  log-live)      kox_log_live ;;
  clear-log)     kox_clear_log ;;
  backup)        kox_backup ;;
  restore)       kox_restore "$@" ;;
  update-sub)    kox_update_sub ;;
  sub)
    # kox sub set <URL>  — save subscription URL to kox.conf
    SUBCMD="${1:-}"; SUBURL="${2:-}"
    case "$SUBCMD" in
      set)
        [ -z "$SUBURL" ] && fail "Использование: kox sub set <URL>" && exit 1
        load_conf
        kox_conf_set KOX_SUB_URL "$SUBURL" "$KOXCONF"
        ok "URL подписки сохранён: ${W}${SUBURL}${N}"
        info "Теперь доступна: kox update-sub" ;;
      get)
        load_conf; info "KOX_SUB_URL=${W}${KOX_SUB_URL:-не задан}${N}" ;;
      *)
        fail "Использование: kox sub set <URL> | kox sub get" ;;
    esac
    ;;
  cron-on)       kox_cron_enable ;;
  cron-off)      kox_cron_disable ;;
  list-cats)     kox_list_cats ;;
  list-load)     kox_list_load "$@" ;;
  list-remove)   kox_list_remove "$@" ;;
  list-check)    kox_list_check ;;
  list-update)   kox_list_update ;;
  upgrade)       kox_upgrade "$@" ;;
  _dns-upgrade) kox_dns_update auto ;;
  _upgrade-post) kox_upgrade_post ;;
  _apply-uri)    kox_apply_server_uri "$1"; kox_reload_config ;;
  servers)       kox_servers ;;
  switch)        kox_switch "$@" ;;
  switch-auto)   kox_switch_auto "$@" ;;
  clean-legacy)  kox_clean_legacy ;;
  watchdog-log)
    WD_LOG="/opt/var/log/kox-watchdog.log"
    sep
    info "${W}Лог watchdog (авто-fallback Xray):${N}"
    sep
    if [ -f "$WD_LOG" ]; then
      tail -30 "$WD_LOG"
    else
      warn "Watchdog лог пуст — Xray ни разу не падал (хорошо!)"
    fi
    sep
    ;;
  bot-setup)     kox_bot_setup ;;
  bot)           kox_bot ;;
  admin)         kox_admin "$@" ;;
  help|--help|-h|"") kox_banner; kox_help ;;
  *) fail "Неизвестная команда: $CMD"; printf "\n"; kox_banner; kox_help ;;
esac

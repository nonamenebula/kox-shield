#!/bin/sh
# KOX Watchdog v12
# — перезапускает xray при падении; при сбое — switch-auto (если включён)
# — считает минуты без VPN (KOX_FAILOVER_MINUTES, default 10; 0 или >=999 = выкл)
PATH=/opt/sbin:/opt/bin:/sbin:/usr/sbin:/usr/bin:/bin
export PATH
# — после падения Xray — переключение без ожидания N минут
# — switch-auto использует кэш серверов если подписка недоступна
# — возврат на основной сервер (KOX_PREFERRED_HOST + KOX_AUTO_RETURN)

KOX_LIB="/opt/etc/kox-lib.sh"
[ -f "$KOX_LIB" ] && . "$KOX_LIB"

KOXCONF="/opt/etc/xray/kox.conf"
CONF="/opt/etc/xray/config.json"
NAT_SCRIPT="/opt/etc/ndm/netfilter.d/99-kox-nat.sh"
LOGF="/opt/var/log/kox-watchdog.log"
ERRLOG="/opt/var/log/xray-err.log"
ACCLOG="/opt/var/log/xray-acc.log"
CRASHLOG="/opt/var/log/xray-err.last-crash.log"
VPN_OFF_MARKER="/tmp/kox-vpn-off"
FAIL_COUNT_FILE="/tmp/kox-vpn-fail-count"
LAST_SWITCH_FILE="/tmp/kox-last-auto-switch"
SWITCHING_LOCK="/tmp/kox-autoswitch.lock"
XRAY_WAS_DOWN="/tmp/kox-wd-xray-was-down"
XRAY_START_FAIL_FILE="/tmp/kox-xray-start-fail-count"
XRAY_INIT="/opt/etc/init.d/S24xray"
HYSTERIA_BIN="/opt/sbin/hysteria"
HYSTERIA_CONF="/opt/etc/hysteria/client.yaml"
HYSTERIA_INIT="/opt/etc/init.d/S25hysteria"
HYSTERIA_SOCKS_PORT="11888"
PROXY_TAG="kox-proxy"

# DNS must survive a manual VPN stop.
if [ -x /opt/etc/kox-dns.sh ]; then
  /opt/etc/kox-dns.sh tick >/dev/null 2>&1 || :
fi
# Если юзер вручную выключил VPN — не трогать
[ -f "$VPN_OFF_MARKER" ] && exit 0

# Если уже идёт авто-переключение — не запускать снова
[ -f "$SWITCHING_LOCK" ] && exit 0

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOGF"; }

wd_restore_nat() {
  if type kox_apply_nat_rules >/dev/null 2>&1; then
    if kox_apply_nat_rules; then
      return 0
    fi
    log "WARN: kox_apply_nat_rules не восстановил REDIRECT"
    return 1
  fi
  sh "$NAT_SCRIPT" 2>/dev/null
  sh "$NAT_SCRIPT" ip6tables 2>/dev/null || true
  iptables -t nat -L XRAY_REDIRECT -n 2>/dev/null | grep -q 'redir ports 10808'
}

kox_xray_ulimit() { ulimit -n 65535 2>/dev/null || true; }

kox_xray_start() {
  kox_xray_ulimit
  if [ -x "$XRAY_INIT" ]; then
    "$XRAY_INIT" start 2>/dev/null
  else
    /opt/sbin/xray -config "$CONF" >> "$ERRLOG" 2>&1 &
  fi
}

kox_xray_restart() {
  kox_save_crash_log
  kox_xray_ulimit
  killall xray 2>/dev/null || true
  sleep 2
  kox_xray_start
  if [ "${KOX_PROTO:-vless}" = "hysteria2" ]; then
    sleep 1
    wd_hysteria_start
  fi
}

kox_hysteria_ok() {
  pgrep -f hysteria >/dev/null 2>&1 && \
    netstat -ln 2>/dev/null | grep -q ":${HYSTERIA_SOCKS_PORT} "
}

kox_save_crash_log() {
  [ -s "$ERRLOG" ] || return 0
  _cs=$(wc -c < "$CRASHLOG" 2>/dev/null | tr -d ' ')
  if [ -n "$_cs" ] && [ "$_cs" -gt 131072 ] 2>/dev/null; then
    tail -c 65536 "$CRASHLOG" > "${CRASHLOG}.tmp" 2>/dev/null && mv "${CRASHLOG}.tmp" "$CRASHLOG"
  fi
  printf '\n--- %s watchdog ---\n' "$(date '+%Y-%m-%d %H:%M:%S')" >> "$CRASHLOG"
  tail -25 "$ERRLOG" >> "$CRASHLOG" 2>/dev/null
}

# URI helpers + kox_conf_set + kox_hysteria_write_conf — kox-lib.sh

wd_conf_set() { kox_conf_set "$1" "$2" "$KOXCONF"; }

wd_hysteria_write_conf() { kox_hysteria_write_conf "$1"; }

wd_hysteria_start() {
  type kox_hysteria_ensure_wan_bind >/dev/null 2>&1 && kox_hysteria_ensure_wan_bind "$HYSTERIA_CONF"
  if [ -x "$HYSTERIA_INIT" ]; then "$HYSTERIA_INIT" restart >/dev/null 2>&1
  else killall hysteria 2>/dev/null; sleep 1; "$HYSTERIA_BIN" client -c "$HYSTERIA_CONF" >> /opt/var/log/hysteria.log 2>&1 & fi
}
wd_hysteria_stop() { [ -x "$HYSTERIA_INIT" ] && "$HYSTERIA_INIT" stop >/dev/null 2>&1; killall hysteria 2>/dev/null; }

wd_proxy_set_socks() {
  TMP=/tmp/kox-wd-socks.json
  jq --argjson port "$HYSTERIA_SOCKS_PORT" --arg tag "$PROXY_TAG" '
    .outbounds = [.outbounds[] | if .tag == $tag then
      {tag: $tag, protocol: "socks", settings: {servers: [{address: "127.0.0.1", port: ($port|tonumber)}]}}
      else . end ]' "$CONF" > "$TMP" 2>/dev/null
  [ -s "$TMP" ] && jq -e . "$TMP" >/dev/null 2>&1 && mv "$TMP" "$CONF" || { rm -f "$TMP"; return 1; }
}

wd_proxy_set_vless() {
  P_ADDR="$1"; P_PORT="$2"; P_UUID="$3"; P_FLOW="$4"; P_SNI="$5"; P_PBK="$6"; P_SID="$7"; P_FP="$8"; P_SPX="$9"
  TMP=/tmp/kox-wd-vless.json
  jq --arg tag "$PROXY_TAG" --arg addr "$P_ADDR" --argjson port "${P_PORT:-443}" \
     --arg uuid "$P_UUID" --arg flow "$P_FLOW" --arg sni "${P_SNI:-www.google.com}" \
     --arg pbk "$P_PBK" --arg sid "$P_SID" --arg fp "${P_FP:-chrome}" --arg spx "${P_SPX:-/}" '
    .outbounds = [.outbounds[] | if .tag == $tag then
      {tag: $tag, protocol: "vless",
       settings: {vnext: [{address: $addr, port: ($port|tonumber),
         users: [{id: $uuid, encryption: "none", flow: $flow}]}]},
       streamSettings: {network: "tcp", security: "reality",
         realitySettings: {show: false, serverName: $sni, publicKey: $pbk,
           shortId: $sid, fingerprint: $fp, spiderX: $spx}}}
      else . end ]' "$CONF" > "$TMP" 2>/dev/null
  [ -s "$TMP" ] && jq -e . "$TMP" >/dev/null 2>&1 && mv "$TMP" "$CONF" || { rm -f "$TMP"; return 1; }
}

# Загрузить конфиг
[ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null

FAILOVER_MINUTES="${KOX_FAILOVER_MINUTES:-10}"
AUTO_RETURN="${KOX_AUTO_RETURN:-yes}"
PREF_HOST="${KOX_PREFERRED_HOST:-}"
PREF_PORT="${KOX_PREFERRED_PORT:-443}"
PREF_REMARK="${KOX_PREFERRED_REMARK:-основной сервер}"
# 800 было актуально при лимите 1024. С ulimit 65535 это ложные рестарты.
FD_WARN="${KOX_FD_WARN:-}"
FD_RESTART_COOLDOWN="${KOX_FD_RESTART_COOLDOWN:-10800}"
FD_RESTART_TS_FILE="/tmp/kox-fd-restart-ts"
ACC_STALE_MINUTES="${KOX_ACC_STALE_MINUTES:-5}"

kox_acc_log_stale() {
  [ -f "$ACCLOG" ] || return 1
  local NOW MTIME AGE
  NOW=$(date +%s 2>/dev/null) || return 1
  MTIME=$(stat -c %Y "$ACCLOG" 2>/dev/null)
  [ -z "$MTIME" ] && return 1
  AGE=$((NOW - MTIME))
  [ "$AGE" -ge $((ACC_STALE_MINUTES * 60)) ]
}

kox_tunnel_ok() {
  local HTTP
  HTTP=$(curl -s -o /dev/null -w "%{http_code}" \
    -x socks5h://127.0.0.1:10809 --max-time 6 \
    "https://api.telegram.org" 2>/dev/null)
  case "$HTTP" in
    000|"") return 1 ;;
    *) return 0 ;;
  esac
}

kox_watchdog_switch_auto() {
  local REASON="${1:-сбой VPN}"
  local CURRENT_HOST NEW_SERVER SWITCH_RC NOW LAST ELAPSED

  if ! kox_failover_enabled "$FAILOVER_MINUTES" 2>/dev/null; then
    log "switch-auto пропущен — выключен (KOX_FAILOVER_MINUTES=${FAILOVER_MINUTES})"
    return 1
  fi

  CURRENT_HOST="${KOX_SERVER:-}"
  [ -z "$CURRENT_HOST" ] && CURRENT_HOST=$(grep -m1 '"address"' "$CONF" 2>/dev/null | sed 's/.*"address": *"\([^"]*\)".*/\1/')
  NOW=$(cat /proc/uptime 2>/dev/null | cut -d. -f1)
  LAST=$(cat "$LAST_SWITCH_FILE" 2>/dev/null || echo 0)
  ELAPSED=$((NOW - LAST))
  if [ "$ELAPSED" -lt 1800 ] && [ -f "$LAST_SWITCH_FILE" ]; then
    log "Кулдаун switch-auto (${REASON}): ещё $((1800 - ELAPSED)) сек"
    return 1
  fi

  log "switch-auto: ${REASON} (текущий сервер: ${CURRENT_HOST:-?})"
  touch "$SWITCHING_LOCK"
  tg_notify "⚠️ <b>KOX Shield — переключаю сервер</b>

Причина: ${REASON}
Текущий: <code>${CURRENT_HOST:-?}</code>
Ищу рабочий сервер из подписки..."

  NEW_SERVER=$(/opt/bin/kox switch-auto --quiet 2>/dev/null)
  SWITCH_RC=$?
  rm -f "$SWITCHING_LOCK"

  if [ "$SWITCH_RC" = "0" ] && [ -n "$NEW_SERVER" ]; then
    printf '%s\n' "$NOW" > "$LAST_SWITCH_FILE"
    printf '0\n' > "$FAIL_COUNT_FILE"
    printf '0\n' > "$XRAY_START_FAIL_FILE"
    rm -f "$XRAY_WAS_DOWN"
    wd_restore_nat
    log "switch-auto успешно: $NEW_SERVER"
    RETURN_NOTE=""
    [ "$AUTO_RETURN" = "yes" ] && [ -n "$PREF_HOST" ] && \
      RETURN_NOTE="

🔄 Когда основной (<b>${PREF_REMARK}</b>) восстановится — вернусь автоматически."
    tg_notify "✅ <b>KOX Shield — сервер переключён</b>

Было: <code>${CURRENT_HOST}</code>
Стало: <b>${NEW_SERVER}</b>
VPN восстановлен.${RETURN_NOTE}"
    return 0
  fi

  log "switch-auto не удался (код $SWITCH_RC)"
  tg_notify "❌ <b>KOX Shield — не удалось переключить сервер</b>

Причина: ${REASON}
Проверьте: <code>kox servers</code> или подписку."
  return 1
}

# ── Отправить сообщение в Telegram ───────────────────────────────────
tg_notify() {
  local MSG="$1"
  [ -z "${KOX_BOT_TOKEN:-}" ] || [ -z "${KOX_ADMIN_ID:-}" ] && return
  # Через VPN прокси сначала, потом напрямую
  curl -s -o /dev/null --max-time 8 \
    -x socks5h://127.0.0.1:10809 \
    "https://api.telegram.org/bot${KOX_BOT_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${KOX_ADMIN_ID}" \
    --data-urlencode "text=${MSG}" \
    -d "parse_mode=HTML" 2>/dev/null || \
  curl -s -o /dev/null --max-time 8 \
    "https://api.telegram.org/bot${KOX_BOT_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${KOX_ADMIN_ID}" \
    --data-urlencode "text=${MSG}" \
    -d "parse_mode=HTML" 2>/dev/null
}

if [ -s /tmp/kox-dns/event ]; then
  tg_notify "KOX Shield · $(cat /tmp/kox-dns/event)"
  rm -f /tmp/kox-dns/event
fi
# ── 1. Проверяем что xray работает ───────────────────────────────────
if ! pgrep xray >/dev/null 2>&1; then
  touch "$XRAY_WAS_DOWN"
  log "Xray не работает — снимаю iptables"
  if type kox_iptables_remove_xray_nat >/dev/null 2>&1; then
    kox_iptables_remove_xray_nat
  else
    iptables  -t nat -F XRAY_REDIRECT 2>/dev/null || true
    iptables  -t nat -D PREROUTING -i br0 -p tcp -j XRAY_REDIRECT 2>/dev/null || true
    iptables  -t nat -D PREROUTING -i br0 -p udp --dport 443 -j XRAY_REDIRECT 2>/dev/null || true
    ip6tables -t nat -F XRAY_REDIRECT 2>/dev/null || true
    ip6tables -t nat -D PREROUTING -i br0 -p tcp -j XRAY_REDIRECT 2>/dev/null || true
    ip6tables -t nat -D PREROUTING -i br0 -p udp --dport 443 -j XRAY_REDIRECT 2>/dev/null || true
    iptables  -t mangle -D PREROUTING -i br0 -p udp --dport 443 -j DROP 2>/dev/null || true
    ip6tables -t mangle -D PREROUTING -i br0 -p udp --dport 443 -j DROP 2>/dev/null || true
  fi
  kox_save_crash_log
  if [ -f "$XRAY_INIT" ] || [ -x /opt/sbin/xray ]; then
    kox_xray_start
    sleep 5
    if pgrep xray >/dev/null 2>&1; then
      wd_restore_nat && log "Xray перезапущен, iptables восстановлен" || \
        log "Xray перезапущен, но iptables REDIRECT не восстановлен"
      if ! kox_tunnel_ok; then
        log "Xray запущен, но туннель не отвечает — пробую switch-auto"
        kox_watchdog_switch_auto "Xray поднялся, туннель мёртв" || true
      else
        printf '0\n' > "$XRAY_START_FAIL_FILE"
        rm -f "$XRAY_WAS_DOWN"
      fi
    else
      SF=$(cat "$XRAY_START_FAIL_FILE" 2>/dev/null || echo 0)
      SF=$((SF + 1))
      printf '%s\n' "$SF" > "$XRAY_START_FAIL_FILE"
      log "Xray не запустился (попытка ${SF})"
      if [ "$SF" -ge 2 ]; then
        kox_watchdog_switch_auto "Xray не запускается на текущем сервере" || true
      fi
      if ! pgrep xray >/dev/null 2>&1; then
        if type kox_iptables_remove_xray_nat >/dev/null 2>&1; then
          kox_iptables_remove_xray_nat
        else
          iptables  -t nat -F XRAY_REDIRECT 2>/dev/null || true
          iptables  -t nat -D PREROUTING -i br0 -p tcp -j XRAY_REDIRECT 2>/dev/null || true
          iptables  -t nat -D PREROUTING -i br0 -p udp --dport 443 -j XRAY_REDIRECT 2>/dev/null || true
          ip6tables -t nat -F XRAY_REDIRECT 2>/dev/null || true
          ip6tables -t nat -D PREROUTING -i br0 -p tcp -j XRAY_REDIRECT 2>/dev/null || true
          ip6tables -t nat -D PREROUTING -i br0 -p udp --dport 443 -j XRAY_REDIRECT 2>/dev/null || true
          iptables  -t mangle -D PREROUTING -i br0 -p udp --dport 443 -j DROP 2>/dev/null || true
          ip6tables -t mangle -D PREROUTING -i br0 -p udp --dport 443 -j DROP 2>/dev/null || true
        fi
        tg_notify "❌ <b>KOX Shield — Xray не запускается</b>

Перезапуск и смена сервера не помогли.
Iptables сняты — интернет напрямую.

<code>kox log</code> · <code>kox watchdog-log</code>"
        exit 0
      fi
    fi
  fi
fi

# ── 1b. Hysteria2-клиент (режим KOX_PROTO=hysteria2) ─────────────────
if [ "${KOX_PROTO:-vless}" = "hysteria2" ] && ! kox_hysteria_ok; then
  log "Hysteria2-клиент не работает — перезапускаю"
  wd_hysteria_start
  sleep 3
  if kox_hysteria_ok; then
    log "Hysteria2-клиент восстановлен"
    if pgrep xray >/dev/null 2>&1 && ! kox_tunnel_ok; then
      log "Hysteria OK, туннель нет — перезапуск Xray"
      kox_xray_restart
      sleep 3
      wd_restore_nat
    fi
  else
    log "Hysteria2 не удалось запустить — switch-auto"
    kox_watchdog_switch_auto "Hysteria2-клиент не запускается" || true
  fi
fi

# ── 2. Проверяем порт 10808 ───────────────────────────────────────────
if ! netstat -ln 2>/dev/null | grep -q ':10808 '; then
  touch "$XRAY_WAS_DOWN"
  log "Xray порт 10808 не слушает — перезапуск"
  kox_xray_restart
  sleep 5
  if pgrep xray >/dev/null 2>&1 && netstat -ln 2>/dev/null | grep -q ':10808 '; then
    wd_restore_nat
    log "Xray перезапущен после сбоя порта 10808"
    if ! kox_tunnel_ok; then
      log "Порт 10808 OK, туннель нет — switch-auto"
      kox_watchdog_switch_auto "порт 10808 без туннеля" || true
    fi
  else
    log "Порт 10808 не восстановился — switch-auto"
    kox_watchdog_switch_auto "порт 10808 не слушает" || true
  fi
fi

# ── 2b. Зависший Xray: процесс есть, но access-лог не пишется ─────────
if pgrep xray >/dev/null 2>&1 && \
   iptables -t nat -L PREROUTING 2>/dev/null | grep -q XRAY_REDIRECT && \
   kox_acc_log_stale; then
  STALE_SEC=$(( $(date +%s 2>/dev/null || echo 0) - $(stat -c %Y "$ACCLOG" 2>/dev/null || echo 0) ))
  log "Access-лог молчит ${STALE_SEC}s при активном VPN — Xray завис, перезапуск"
  touch "$XRAY_WAS_DOWN"
  tg_notify "⚠️ <b>KOX Shield — Xray завис</b>

Трафик через VPN не идёт (~${STALE_SEC} сек без записей в логе).
Перезапускаю Xray..."
  kox_xray_restart
  sleep 5
  wd_restore_nat
  if kox_acc_log_stale; then
    log "После перезапуска access-лог всё ещё молчит — switch-auto"
    kox_watchdog_switch_auto "Xray завис (access-лог)" || true
  else
    log "Xray восстановлен после зависания (access-лог ожил)"
    rm -f "$XRAY_WAS_DOWN"
    printf '0\n' > "$FAIL_COUNT_FILE"
  fi
fi

# ── 3. Восстановить iptables если пропали REDIRECT ───────────────────
_needs_nat=0
if type kox_nat_redirect_ok >/dev/null 2>&1; then
  kox_nat_redirect_ok || _needs_nat=1
else
  iptables -t nat -L XRAY_REDIRECT 2>/dev/null | grep -q 'redir ports 10808' || _needs_nat=1
fi
if [ "$_needs_nat" = "1" ] && [ ! -f "$VPN_OFF_MARKER" ] && pgrep xray >/dev/null 2>&1; then
  log "iptables REDIRECT пропали — восстанавливаю"
  wd_restore_nat || log "WARN: восстановление iptables не удалось"
fi

# ── 4. Получить текущий сервер ────────────────────────────────────────
CURRENT_HOST="${KOX_SERVER:-}"
[ -z "$CURRENT_HOST" ] && CURRENT_HOST=$(grep -m1 '"address"' "$CONF" 2>/dev/null | sed 's/.*"address": *"\([^"]*\)".*/\1/')

# ── 5. Проверка автовозврата на основной сервер ───────────────────────
# Выполняем ПЕРЕД тестом туннеля чтобы работало даже когда резервный работает
if [ "$AUTO_RETURN" = "yes" ] && [ -n "$PREF_HOST" ] && [ "$CURRENT_HOST" != "$PREF_HOST" ]; then
  # Мы на резервном — проверяем вернулся ли основной (только pre-flight, быстро)
  PREF_BACK=0
  curl -s -o /dev/null -k --connect-timeout 3 --max-time 5 \
    "https://${PREF_HOST}:${PREF_PORT}/" 2>/dev/null && PREF_BACK=1
  [ "$PREF_BACK" = "0" ] && ping -c 1 -W 2 "$PREF_HOST" >/dev/null 2>&1 && PREF_BACK=1

  if [ "$PREF_BACK" = "1" ]; then
    log "Основной сервер ${PREF_HOST} снова доступен — переключаюсь обратно"
    tg_notify "🔄 <b>KOX Shield — основной сервер вернулся</b>

Основной сервер <b>${PREF_REMARK}</b> снова доступен.
Переключаюсь с резервного обратно на основной..."

    touch "$SWITCHING_LOCK"
    # Найти VLESS строку для основного сервера и переключиться
    local_sub_switch_pref() {
      [ -z "${KOX_SUB_URL:-}" ] && return 1
      RAW=$(curl -fsSL --max-time 10 "$KOX_SUB_URL" 2>/dev/null)
      DECODED=$(printf '%s' "$RAW" | base64 -d 2>/dev/null || printf '%s' "$RAW")
      # Match the preferred host across vless:// and hysteria2://|hy2://
      VLINE=$(printf '%s\n' "$DECODED" | grep -E "$KOX_URI_GREP" | grep "@${PREF_HOST}:" | head -1)
      [ -z "$VLINE" ] && return 1

      PROTO=$(uri_proto "$VLINE")
      PORT=$(uri_port "$VLINE"); P="${PORT:-443}"

      cp "$CONF" /tmp/kox-wd-backup.json 2>/dev/null
      cp "$KOXCONF" /tmp/kox-wd-conf-backup 2>/dev/null

      if [ "$PROTO" = "hysteria2" ]; then
        AUTH=$(uri_userinfo "$VLINE"); SNI=$(uri_qparam "$VLINE" sni)
        wd_hysteria_write_conf "$VLINE"
        # Set KOX_PROTO BEFORE start — S25hysteria gates on it.
        wd_conf_set KOX_PROTO hysteria2
        wd_hysteria_start
        wd_proxy_set_socks || return 1
        wd_conf_set KOX_SERVER "$PREF_HOST"
        wd_conf_set KOX_PORT "$P"
        wd_conf_set KOX_UUID "$AUTH"
        [ -n "$SNI" ] && wd_conf_set KOX_SNI "$SNI"
        wd_conf_set KOX_FLOW ""
      else
        UUID=$(uri_userinfo "$VLINE")
        PARAMS=$(printf '%s' "$VLINE" | sed 's/.*?\(.*\)#.*/\1/; s/.*?\(.*\)/\1/')
        SNI=$(printf '%s'  "$PARAMS" | grep -o 'sni=[^&]*'  | cut -d= -f2)
        FLOW=$(printf '%s' "$PARAMS" | grep -o 'flow=[^&]*' | cut -d= -f2)
        PBKEY=$(printf '%s' "$PARAMS"| grep -o 'pbk=[^&]*'  | cut -d= -f2)
        SID=$(printf '%s'  "$PARAMS" | grep -o 'sid=[^&]*'  | cut -d= -f2)
        FP=$(printf '%s'   "$PARAMS" | grep -o 'fp=[^&]*'   | cut -d= -f2)
        SPX=$(printf '%s'  "$PARAMS" | grep -o 'spx=[^&]*'  | cut -d= -f2 | sed 's/%2[Ff]/\//g')
        [ -z "$SPX" ] && SPX="/"
        wd_hysteria_stop
        wd_proxy_set_vless "$PREF_HOST" "$P" "$UUID" "$FLOW" "${SNI:-www.google.com}" "$PBKEY" "$SID" "${FP:-chrome}" "$SPX" || return 1
        wd_conf_set KOX_PROTO vless
        wd_conf_set KOX_SERVER "$PREF_HOST"
        wd_conf_set KOX_PORT "$P"
        wd_conf_set KOX_UUID "$UUID"
        wd_conf_set KOX_SNI "${SNI:-www.google.com}"
        wd_conf_set KOX_FLOW "$FLOW"
      fi

      kox_xray_restart

      # Poll xray
      for i in 1 2 3 4 5 6 7 8 9 10; do
        pgrep xray >/dev/null 2>&1 && netstat -ln 2>/dev/null | grep -q ':10808 ' && break
        sleep 1
      done

      # Test tunnel
      for i in 1 2 3 4; do
        HTTP=$(curl -s -o /dev/null -w "%{http_code}" \
          -x socks5h://127.0.0.1:10809 --max-time 5 "https://api.telegram.org" 2>/dev/null)
        case "$HTTP" in 000|"") sleep 1 ;; *) echo "$HTTP"; return 0 ;; esac
      done
      # Tunnel failed — restore config + kox.conf + hysteria state
      cp /tmp/kox-wd-backup.json "$CONF" 2>/dev/null
      cp /tmp/kox-wd-conf-backup "$KOXCONF" 2>/dev/null
      PREV_PROTO=$(grep -m1 '^KOX_PROTO=' "$KOXCONF" 2>/dev/null | cut -d'"' -f2)
      if [ "$PREV_PROTO" = "hysteria2" ]; then wd_hysteria_start; else wd_hysteria_stop; fi
      kox_xray_start
      return 1
    }

    HTTP_RET=$(local_sub_switch_pref 2>/dev/null)
    SWITCH_RC=$?
    rm -f "$SWITCHING_LOCK"

    if [ "$SWITCH_RC" = "0" ]; then
      log "Автовозврат на основной сервер выполнен: $PREF_HOST (HTTP $HTTP_RET)"
      printf '0\n' > "$FAIL_COUNT_FILE"
      tg_notify "✅ <b>KOX Shield — возврат на основной сервер</b>

Переключился обратно на: <b>${PREF_REMARK}</b>
<code>${PREF_HOST}</code>

VPN работает в штатном режиме."
    else
      log "Автовозврат не удался (туннель не прошёл) — остаюсь на резервном"
      tg_notify "⚠️ <b>KOX Shield — автовозврат не удался</b>

Основной сервер <b>${PREF_REMARK}</b> отвечает на ping, но VPN-туннель не прошёл.
Остаюсь на резервном сервере. Попробую снова через минуту."
    fi
    exit 0
  else
    log "На резервном сервере (${CURRENT_HOST}). Основной ${PREF_HOST} ещё недоступен."
  fi
fi

# ── 6. Тест реального VPN-туннеля ─────────────────────────────────────
FAST_SWITCH=0
if [ -f "$XRAY_WAS_DOWN" ]; then
  FAST_SWITCH=1
  rm -f "$XRAY_WAS_DOWN"
fi

if kox_tunnel_ok; then
  COUNT=$(cat "$FAIL_COUNT_FILE" 2>/dev/null || echo 0)
  if [ "$COUNT" -gt 0 ]; then
    log "VPN-туннель восстановился — сброс счётчика"
    printf '0\n' > "$FAIL_COUNT_FILE"
  fi
  printf '0\n' > "$XRAY_START_FAIL_FILE"
else
  COUNT=$(cat "$FAIL_COUNT_FILE" 2>/dev/null || echo 0)
  COUNT=$((COUNT + 1))
  printf '%s\n' "$COUNT" > "$FAIL_COUNT_FILE"
  log "VPN-туннель не отвечает — счётчик ${COUNT}/${FAILOVER_MINUTES} (быстрый=${FAST_SWITCH})"

  if kox_failover_enabled "$FAILOVER_MINUTES" 2>/dev/null; then
    if [ "$FAST_SWITCH" = "1" ] || [ "$COUNT" -ge "$FAILOVER_MINUTES" ]; then
      if [ "$FAST_SWITCH" = "1" ]; then
        kox_watchdog_switch_auto "туннель упал после перезапуска Xray"
      else
        kox_watchdog_switch_auto "${FAILOVER_MINUTES} мин без VPN"
      fi
    fi
  elif [ "$COUNT" -ge 3 ]; then
    log "switch-auto выключен — туннель не отвечает ${COUNT} мин (проверьте kox status)"
  fi
fi

# ── 7. Файловые дескрипторы: днём только считаем, рестарт — ночью (04:05) ─
# 800–2000 fd — нормальная нагрузка дома. Дневной рестарт рвёт сессии и
# вызывает шквал переподключений. Сброс делает kox-maintenance в 04:05.
# Рестарт днём — только если лимит процесса всё ещё ~1024 (старый ulimit).
XPID=$(pgrep xray 2>/dev/null | head -1)
if [ -n "$XPID" ] && [ -d "/proc/$XPID/fd" ]; then
  FD_COUNT=$(ls "/proc/$XPID/fd" 2>/dev/null | wc -l | tr -d ' ')
  case "$FD_COUNT" in
    ''|*[!0-9]*) FD_COUNT=0 ;;
  esac
  FD_LIMIT=$(awk '/Max open files/{print $4; exit}' "/proc/$XPID/limits" 2>/dev/null)
  case "$FD_LIMIT" in
    ''|*[!0-9]*) FD_LIMIT=0 ;;
  esac
  # Днём рестарт только при старом ulimit (~1024). KOX_FD_WARN днём игнорируем.
  if [ "$FD_LIMIT" -gt 0 ] && [ "$FD_LIMIT" -le 2048 ]; then
    [ -z "$FD_WARN" ] || [ "$FD_WARN" -eq 0 ] && FD_WARN=800
  else
    FD_WARN=0
  fi
  if [ "$FD_WARN" -gt 0 ] && [ "$FD_COUNT" -ge "$FD_WARN" ] 2>/dev/null; then
    NOW_TS=$(date +%s 2>/dev/null || echo 0)
    LAST_TS=$(cat "$FD_RESTART_TS_FILE" 2>/dev/null || echo 0)
    case "$LAST_TS" in
      ''|*[!0-9]*) LAST_TS=0 ;;
    esac
    AGE_TS=0
    [ "$NOW_TS" -gt 0 ] && [ "$LAST_TS" -gt 0 ] && AGE_TS=$((NOW_TS - LAST_TS))
    if [ "$LAST_TS" -gt 0 ] && [ "$AGE_TS" -lt "$FD_RESTART_COOLDOWN" ]; then
      log "Xray: ${FD_COUNT} fd при лимите ${FD_LIMIT} — пропуск, cooldown ${AGE_TS}s"
    else
      log "Xray: ${FD_COUNT} fd при низком лимите ${FD_LIMIT} — дневной рестарт"
      tg_notify "⚠️ <b>KOX Shield — профилактический перезапуск Xray</b>

Открыто файловых дескрипторов: <b>${FD_COUNT}</b> из ${FD_LIMIT}.
Перезапускаю Xray, чтобы избежать падения VPN."
      printf '%s\n' "$NOW_TS" > "$FD_RESTART_TS_FILE"
      kox_xray_restart
      sleep 5
      if pgrep xray >/dev/null 2>&1; then
        wd_restore_nat
        log "Дневной рестарт Xray выполнен (fd было ${FD_COUNT})"
      else
        log "Дневной рестарт не удался"
      fi
    fi
  elif [ "$FD_COUNT" -ge 2000 ]; then
    log "Xray: ${FD_COUNT} fd (лимит ${FD_LIMIT}) — днём копим, сброс в 04:05"
  fi
fi

# ── 8. Проверка и авто-восстановление Telegram бота ──────────────────
# Решает проблему когда бот падает (например после самообновления).
# Watchdog крутится каждую минуту — бот поднимется без SSH и без ребута.
BOT_INIT="/opt/etc/init.d/S90kox-bot"
BOT_LOCK="/tmp/kox-bot.lock"
if [ -f "$BOT_INIT" ]; then
  BOT_RUNNING=0
  if [ -f "$BOT_LOCK" ]; then
    BOT_PID=$(cat "$BOT_LOCK" 2>/dev/null)
    kill -0 "$BOT_PID" 2>/dev/null && BOT_RUNNING=1
  fi
  # Во время kox upgrade бота перезапускает сам upgrade. Запуск ещё и отсюда
  # даёт два бота на одном токене и Conflict в getUpdates.
  if [ "$BOT_RUNNING" = "0" ]; then
    for _p in /proc/[0-9]*/cmdline; do
      tr '\0' ' ' < "$_p" 2>/dev/null | grep -q 'bin/kox upgrade' && { BOT_RUNNING=1; break; }
    done
  fi
  if [ "$BOT_RUNNING" = "0" ]; then
    log "Telegram бот не работает — перезапускаю"
    rm -f "$BOT_LOCK" 2>/dev/null
    "$BOT_INIT" start >/dev/null 2>&1
    sleep 2
    if [ -f "$BOT_LOCK" ] && kill -0 "$(cat "$BOT_LOCK" 2>/dev/null)" 2>/dev/null; then
      log "Telegram бот восстановлен"
    else
      log "Telegram бот не удалось запустить"
    fi
  fi
fi

# ── 9. Адреса серверов из подписки — в обход, чтобы Happ видел UDP/443 ─
# Раз в 15 минут. Правила перечитываются только если список адресов изменился.
if type kox_bypass_sync_subscription >/dev/null 2>&1; then
  if kox_bypass_sync_subscription; then
    kox_bypass_refresh no-reload >/dev/null 2>&1 || true
    log "Обход обновлён: адреса серверов из подписки"
  fi
fi
# Файл обхода уже новый, а iptables старые, если прошлая пересборка не удалась.
# Подписка при этом не меняется, и проверка выше больше не запускается.
if [ -s /opt/etc/xray/bypass-ips.auto ] && iptables -t mangle -L KOX_QUIC -n >/dev/null 2>&1; then
  _miss=0
  while IFS= read -r _ip; do
    case "$_ip" in ''|'#'*) continue ;; esac
    _ip="${_ip%%/*}"
    iptables -t mangle -C KOX_QUIC -d "$_ip" -p udp --dport 443 -j RETURN 2>/dev/null || _miss=1
  done < /opt/etc/xray/bypass-ips.auto
  if [ "$_miss" = 1 ]; then
    kox_apply_nat_rules >/dev/null 2>&1 && log "Обход: правила догнаны по списку адресов"
  fi
fi

# ── 10. Ротация лога ──────────────────────────────────────────────────
[ "$(wc -l < "$LOGF" 2>/dev/null || echo 0)" -gt 500 ] && \
  tail -250 "$LOGF" > "${LOGF}.tmp" && mv "${LOGF}.tmp" "$LOGF"

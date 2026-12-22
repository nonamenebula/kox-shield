#!/bin/sh
umask 077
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

kox_guard_begin || exit 0
trap 'kox_guard_end' EXIT
trap 'exit 1' INT TERM
if [ -f /opt/var/lib/kox-update/pending ]; then
  /opt/sbin/kox-update recover >>/opt/var/log/kox-watchdog.log 2>&1
  exit $?
fi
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

wd_hysteria_start() {
  type kox_hysteria_ensure_wan_bind >/dev/null 2>&1 && kox_hysteria_ensure_wan_bind "$HYSTERIA_CONF"
  if [ -x "$HYSTERIA_INIT" ]; then "$HYSTERIA_INIT" restart >/dev/null 2>&1
  else killall hysteria 2>/dev/null; sleep 1; "$HYSTERIA_BIN" client -c "$HYSTERIA_CONF" >> /opt/var/log/hysteria.log 2>&1 & fi
}

# Загрузить конфиг
[ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null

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
  if kox_vpn_probe; then return 0
  elif [ "$?" != 2 ]; then return 1; fi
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
    printf "%s" "$NOW" > /tmp/kox-last-return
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

# Notify on a protection outage, not on the last DoH provider answering.
wd_dns_notify() {
  local dir mode health stamp last count
  dir=$1
  mode=$2
  if [ "$mode" = off ]; then
    rm -f "$dir/alert-open" "$dir/recovery" "$dir/event"
    return 0
  fi
  health=$(cat "$dir/health" 2>/dev/null) || return 0
  if [ -s "$dir/event" ]; then
    # Keep a small, local history in RAM without recording DNS queries.
    if [ -f "$dir/changes" ] && [ "$(wc -l < "$dir/changes" 2>/dev/null || echo 0)" -ge 60 ]; then
      tail -n 39 "$dir/changes" > "$dir/changes.new" && mv "$dir/changes.new" "$dir/changes"
    fi
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$health" >> "$dir/changes"
    rm -f "$dir/event"
  fi
  case "$health" in
    "Сбой защищённого DNS")
      rm -f "$dir/recovery"
      if [ ! -f "$dir/alert-open" ]; then
        tg_notify "KOX Shield · Сбой защищённого DNS. Проверьте kox dns status." || return 0
        : > "$dir/alert-open"
      fi ;;
    "DNS работает через "*)
      [ -f "$dir/alert-open" ] || return 0
      [ ! -e "$dir/failed" ] || { rm -f "$dir/recovery"; return 0; }
      stamp=$(cat "$dir/last-ok" 2>/dev/null) || return 0
      case "$stamp" in ''|*[!0-9]*) return 0 ;; esac
      last=0; count=0
      if [ -s "$dir/recovery" ]; then read -r last count < "$dir/recovery" || return 0; fi
      [ "$stamp" != "$last" ] || return 0
      if [ "$count" -ge 2 ]; then
        tg_notify "KOX Shield · Защищённый DNS восстановлен. Три проверки подряд прошли успешно." || return 0
        rm -f "$dir/alert-open" "$dir/recovery"
      else
        printf '%s %s\n' "$stamp" "$((count+1))" > "$dir/recovery"
      fi ;;
    *) rm -f "$dir/recovery" ;;
  esac
  return 0
}
wd_dns_notify /tmp/kox-dns "$(cat /opt/etc/kox-dns/mode 2>/dev/null || echo off)"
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
  # Limit disruptive attempts even when ICMP is unavailable.
  last=$(cat /tmp/kox-last-return 2>/dev/null || echo 0)
  case "$last" in ''|*[!0-9]*) last=0 ;; esac
  now=$(date +%s)
  if { [ "$now" -lt "$last" ] || [ "$((now-last))" -ge 1800 ]; } &&
     { ping -c 1 -W 2 "$PREF_HOST" >/dev/null 2>&1 ||
       curl -qsI --connect-timeout 3 --max-time 5 "https://${PREF_HOST}:${PREF_PORT}/" >/dev/null 2>&1; }; then
    echo "$now" > /tmp/kox-last-return
    touch "$SWITCHING_LOCK"
    /opt/bin/kox switch-auto --quiet --preferred >/dev/null 2>&1
    SWITCH_RC=$?
    rm -f "$SWITCHING_LOCK"

    if [ "$SWITCH_RC" = "0" ]; then
      log "Автовозврат на основной сервер выполнен: $PREF_HOST"
      printf '0\n' > "$FAIL_COUNT_FILE"
      tg_notify "✅ <b>KOX Shield — возврат на основной сервер</b>

Переключился обратно на: <b>${PREF_REMARK}</b>
<code>${PREF_HOST}</code>

VPN работает в штатном режиме."
    else
      log "Автовозврат не удался (туннель не прошёл) — остаюсь на резервном"
      tg_notify "⚠️ <b>KOX Shield — автовозврат не удался</b>

Основной сервер <b>${PREF_REMARK}</b> не прошёл проверку подключения.
Остаюсь на резервном сервере. Следующая попытка не раньше чем через 30 минут."
    fi
    exit 0
  else
    log "На резервном сервере (${CURRENT_HOST}). Ожидаю следующей проверки основного сервера."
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

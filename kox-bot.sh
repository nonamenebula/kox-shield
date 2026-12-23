#!/bin/sh
umask 077
# KOX Shield Telegram Bot Daemon v4
# Bot API 10.1: rich-сообщения, один пульт на чат, обычный HTML как запасной режим
# https://kox.nonamenebula.ru

KOX_VERSION="2026.12.23.41"

KOX_LIB="/opt/etc/kox-lib.sh"
[ -f "$KOX_LIB" ] || KOX_LIB="/opt/etc/kox-lib.sh"
[ -f "$KOX_LIB" ] && . "$KOX_LIB"
_kox_cli_ver=$(kox_read_cli_version 2>/dev/null || true)
[ -n "$_kox_cli_ver" ] && KOX_VERSION="$_kox_cli_ver"

KOXCONF="/opt/etc/xray/kox.conf"
CONF="/opt/etc/xray/config.json"
ERRLOG="/opt/var/log/xray-err.log"
BOT_LOG="/opt/var/log/kox-bot.log"
# Persistent offset: survives reboots, prevents old callback replay
OFFSET_FILE="/opt/etc/xray/.kox-bot-offset"
LOCK_FILE="/tmp/kox-bot.lock"
WAIT_FILE="/tmp/kox-bot-wait"
# id сообщения-пульта: экраны меняются в нём, а не новыми сообщениями.
PANEL_FILE="/opt/etc/xray/.kox-bot-widget"
NOTE_FILE="/tmp/kox-bot-note"
# Чат, где запустили обновление: новый бот после перезапуска покажет в нём пульт.
UPGRADE_PANEL_FILE="/tmp/kox-bot-upgrade-chat"
XRAY_INIT="/opt/etc/init.d/S24xray"
DOMAIN_MARKER="kox-custom-marker"
IP_MARKER="192.0.2.255/32"
PROXY="socks5h://127.0.0.1:10809"
KOX_LISTS_DIR="/opt/etc/xray/lists"
KOX_LASTCHECK_FILE="/opt/etc/xray/.kox-ver-lastcheck"
KOX_VER_NOTIFIED_FILE="/opt/etc/xray/.kox-upgrade-notified"
LISTS_LASTCHECK_FILE="/opt/etc/xray/.lists-lastcheck"
CHECK_INTERVAL=21600  # 6 hours

PATH=/opt/sbin:/opt/bin:/sbin:/usr/sbin:/usr/bin:/bin
export PATH

HYSTERIA_BIN="/opt/sbin/hysteria"
HYSTERIA_CONF="/opt/etc/hysteria/client.yaml"
HYSTERIA_INIT="/opt/etc/init.d/S25hysteria"
HYSTERIA_SOCKS_PORT="11888"
PROXY_TAG="kox-proxy"

bot_hysteria_start() {
  if [ -x "$HYSTERIA_INIT" ]; then
    "$HYSTERIA_INIT" restart >/dev/null 2>&1
  else
    killall hysteria 2>/dev/null; sleep 1
    "$HYSTERIA_BIN" client -c "$HYSTERIA_CONF" >> /opt/var/log/hysteria.log 2>&1 &
  fi
}

bot_hysteria_stop() {
  [ -x "$HYSTERIA_INIT" ] && "$HYSTERIA_INIT" stop >/dev/null 2>&1
  killall hysteria 2>/dev/null
}

bot_proxy_set_socks() {
  TMP=/tmp/kox-proxy-socks.json
  jq --argjson port "$HYSTERIA_SOCKS_PORT" --arg tag "$PROXY_TAG" '
    .outbounds = [.outbounds[] |
      if .tag == $tag then
        {tag: $tag, protocol: "socks",
         settings: {servers: [{address: "127.0.0.1", port: ($port|tonumber)}]}}
      else . end ]
  ' "$CONF" > "$TMP" 2>/dev/null
  [ -s "$TMP" ] && jq -e . "$TMP" >/dev/null 2>&1 && mv "$TMP" "$CONF" || { rm -f "$TMP"; return 1; }
}

bot_proxy_set_vless() {
  P_ADDR="$1"; P_PORT="$2"; P_UUID="$3"; P_FLOW="$4"; P_SNI="$5"
  P_PBK="$6"; P_SID="$7"; P_FP="$8"; P_SPX="$9"
  TMP=/tmp/kox-proxy-vless.json
  jq --arg tag "$PROXY_TAG" --arg addr "$P_ADDR" --argjson port "${P_PORT:-443}" \
     --arg uuid "$P_UUID" --arg flow "$P_FLOW" --arg sni "${P_SNI:-www.google.com}" \
     --arg pbk "$P_PBK" --arg sid "$P_SID" --arg fp "${P_FP:-chrome}" --arg spx "${P_SPX:-/}" '
    .outbounds = [.outbounds[] |
      if .tag == $tag then
        {tag: $tag, protocol: "vless",
         settings: {vnext: [{address: $addr, port: ($port|tonumber),
           users: [{id: $uuid, encryption: "none", flow: $flow}]}]},
         streamSettings: {network: "tcp", security: "reality",
           realitySettings: {show: false, serverName: $sni, publicKey: $pbk,
             shortId: $sid, fingerprint: $fp, spiderX: $spx}}}
      else . end ]
  ' "$CONF" > "$TMP" 2>/dev/null
  [ -s "$TMP" ] && jq -e . "$TMP" >/dev/null 2>&1 && mv "$TMP" "$CONF" || { rm -f "$TMP"; return 1; }
}

# ── Lock ──────────────────────────────────────────────────────────────────────
if [ -f "$LOCK_FILE" ]; then
  OLD_PID=$(cat "$LOCK_FILE" 2>/dev/null)
  if [ -n "$OLD_PID" ] && kill -0 "$OLD_PID" 2>/dev/null; then exit 1; fi
  rm -f "$LOCK_FILE"
fi
echo $$ > "$LOCK_FILE"
trap "kox_guard_end; rm -f $LOCK_FILE $WAIT_FILE; exit 0" INT TERM EXIT

# ── Config ────────────────────────────────────────────────────────────────────
[ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null
BOT_TOKEN="${KOX_BOT_TOKEN:-}"; ADMIN_ID="${KOX_ADMIN_ID:-}"
[ -z "$BOT_TOKEN" ] && exit 1
API="https://api.telegram.org/bot${BOT_TOKEN}"

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$BOT_LOG"; }
log "Bot v4 started. Admin=${ADMIN_ID:-NONE}"

# Реальный VPN-сервер из kox.conf (в HY2 config.json address = 127.0.0.1).
bot_current_server_host() {
  if [ -f "$KOXCONF" ]; then
    # shellcheck disable=SC1090
    kox_conf_load "$KOXCONF" 2>/dev/null
    [ -n "${KOX_SERVER:-}" ] && printf '%s' "$KOX_SERVER" && return 0
  fi
  grep -m1 '"address"' "$CONF" 2>/dev/null | sed 's/.*"address": *"\([^"]*\)".*/\1/'
}

# Название сервера с флагом из подписки. В файл попадает только имя, не ссылка.
bot_cache_server_label() {
  local HOST="$1" REMARK="$2"
  [ -z "$HOST" ] || [ -z "$REMARK" ] && return 0
  case "$REMARK" in *"://"*|*"@"*|*"?"*) return 0 ;; esac
  printf '%s\t%s\n' "$HOST" "$REMARK" > /tmp/kox-srv-label
}

bot_current_server_label() {
  local HOST LINE ENC REMARK f CH CL RAW DECODED
  HOST=$(bot_current_server_host)
  [ -z "$HOST" ] && { printf '%s' "—"; return; }
  if [ -f /tmp/kox-srv-label ]; then
    CH=$(cut -f1 /tmp/kox-srv-label | head -1)
    CL=$(cut -f2- /tmp/kox-srv-label | head -1)
    if [ "$CH" = "$HOST" ] && [ -n "$CL" ]; then
      printf '%s' "$CL"
      return
    fi
  fi
  for f in /tmp/kox-servers.txt /tmp/kox-cli-servers.txt; do
    [ -s "$f" ] || continue
    LINE=$(awk -F '\t' -v h="$HOST" '$2==h {print; exit}' "$f")
    [ -z "$LINE" ] && continue
    ENC=$(printf '%s' "$LINE" | cut -f4)
    case "$ENC" in *"://"*|*"@"*) continue ;; esac
    case "$ENC" in *%*) REMARK=$(urldecode "$ENC") ;; *) REMARK=$ENC ;; esac
    case "$REMARK" in *"://"*|*"@"*|*"?"*) continue ;; esac
    [ -z "$REMARK" ] && continue
    bot_cache_server_label "$HOST" "$REMARK"
    printf '%s' "$REMARK"
    return
  done
  [ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null
  if [ -n "${KOX_SUB_URL:-}" ]; then
    RAW=$(tg_curl -fsSL --max-time 12 "$KOX_SUB_URL" 2>/dev/null)
    DECODED=$(printf '%s' "$RAW" | base64 -d 2>/dev/null || true)
    [ -z "$DECODED" ] && DECODED=$RAW
    printf '%s\n' "$DECODED" | grep -E "$KOX_URI_GREP" | while IFS= read -r VLINE; do
      H=$(uri_host "$VLINE")
      [ "$H" = "$HOST" ] || continue
      ENC=$(printf '%s' "$VLINE" | sed 's/.*#//')
      case "$ENC" in *"://"*|*"@"*) exit 0 ;; esac
      case "$ENC" in *%*) REMARK=$(urldecode "$ENC") ;; *) REMARK=$ENC ;; esac
      case "$REMARK" in *"://"*|*"@"*|*"?"*) exit 0 ;; esac
      [ -n "$REMARK" ] && bot_cache_server_label "$HOST" "$REMARK"
      exit 0
    done
    if [ -f /tmp/kox-srv-label ]; then
      CH=$(cut -f1 /tmp/kox-srv-label | head -1)
      CL=$(cut -f2- /tmp/kox-srv-label | head -1)
      if [ "$CH" = "$HOST" ] && [ -n "$CL" ]; then
        printf '%s' "$CL"
        return
      fi
    fi
  fi
  printf '%s' "$HOST"
}

# ── Smart curl: proxy first, then direct fallback ─────────────────────────────
# Tracks which mode is working to avoid repeated fallback overhead
_CURL_MODE="proxy"  # proxy | direct

tg_curl() {
  local RESULT=""
  if [ "$_CURL_MODE" = "proxy" ]; then
    RESULT=$(curl -s "$@" -x "$PROXY" 2>/dev/null)
    if [ -z "$RESULT" ]; then
      # Proxy failed — try direct
      RESULT=$(curl -s "$@" 2>/dev/null)
      if [ -n "$RESULT" ]; then
        [ "$_CURL_MODE" != "direct" ] && log "WARN: proxy unavailable, using direct connection"
        _CURL_MODE="direct"
      fi
    fi
  else
    # Already in direct mode — try direct first, retry proxy periodically
    RESULT=$(curl -s "$@" 2>/dev/null)
    if [ -z "$RESULT" ]; then
      RESULT=$(curl -s "$@" -x "$PROXY" 2>/dev/null)
      [ -n "$RESULT" ] && _CURL_MODE="proxy" && log "INFO: proxy connection restored"
    fi
  fi
  printf '%s' "$RESULT"
}

# ── API Helpers ───────────────────────────────────────────────────────────────

# Build and POST to Telegram API, return response
api_call() {
  local METHOD="$1" PAYLOAD="$2"
  tg_curl -m 20 -X POST "${API}/${METHOD}" \
    -H "Content-Type: application/json" -d "$PAYLOAD"
}

answer_cb() {
  api_call "answerCallbackQuery" \
    "$(jq -cn --arg i "$1" --arg t "$2" '{callback_query_id:$i} + (if $t == "" then {} else {text:$t} end)')" \
    > /dev/null
}

# Telegram принимает один ответ на нажатие. Всплывающий текст показывается только из него.
cb_toast() {
  [ -n "$CB_ID" ] && [ "${CB_DONE:-0}" = "0" ] && answer_cb "$CB_ID" "$1"
  CB_DONE=1
}

send_typing() {
  api_call "sendChatAction" \
    "{\"chat_id\":${1},\"action\":\"typing\"}" > /dev/null
}

delete_msg() {
  local CHAT="$1" MID="$2"
  [ -z "$MID" ] || [ "$MID" = "null" ] && return
  api_call "deleteMessage" \
    "{\"chat_id\":${CHAT},\"message_id\":${MID}}" > /dev/null
}

# ── Экран ─────────────────────────────────────────────────────────────────────
# Любой экран: заголовок, строка-уведомление, содержимое, действия, нижнее меню.
# Цвет кнопки: primary — главное действие экрана, success — включить и применить,
# danger — выключить и удалить. Остальные кнопки без цвета.

_rich_esc() { printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g'; }
_esc_stdin() { sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }

# btn ДЕЙСТВИЕ ТЕКСТ [primary|success|danger]
btn() {
  local st=""
  [ -n "$3" ] && st=" style=\"$3\""
  printf '<tg-button type="callback_data"%s data="%s">%s</tg-button>' "$st" "$1" "$(_rich_esc "$2")"
}

btn_copy() {
  printf '<tg-button type="copy_text" text="%s">%s</tg-button>' "$(_rich_esc "$1")" "$(_rich_esc "$2")"
}

row() {
  printf '<tg-button-row>'
  printf '%s' "$@"
  printf '</tg-button-row>\n'
}

back_row() { row "$(btn "$1" "${2:-Назад}")"; }

# Вывод команды блоком кода, без цветов терминала.
pre_html() {
  printf '<pre>%s</pre>' "$(printf '%s' "${1:-пусто}" | sed 's/\x1B\[[0-9;]*m//g' | _esc_stdin)"
}

note_set() { printf '%s' "$1" > "$NOTE_FILE"; }

note_html() {
  [ -s "$NOTE_FILE" ] || return 0
  printf '<blockquote><b>%s</b></blockquote>' "$(_rich_esc "$(cat "$NOTE_FILE")")"
  rm -f "$NOTE_FILE"
}

# Нижнее меню. Раздел, в котором находится экран, подсвечен.
site_nav() {
  local a="" b="" c="" d=""
  case "$1" in
    home) a=primary ;;
    servers) b=primary ;;
    domains) c=primary ;;
    more) d=primary ;;
  esac
  row "$(btn menu Обзор "$a")" "$(btn servers_menu Серверы "$b")" \
    "$(btn domains_menu Домены "$c")" "$(btn more_menu Ещё "$d")"
}

# Rich-HTML (Bot API 10.1) в обычный Telegram-HTML: kbd — кнопки строками, text — текст.
rich_parse() {
  printf '%s\n' "$2" | awk -v mode="$1" -v RSEP="$(printf '\036')" -v FSEP="$(printf '\037')" '
    function unesc(s) {
      gsub(/&quot;/, "\"", s); gsub(/&lt;/, "<", s); gsub(/&gt;/, ">", s); gsub(/&amp;/, "\\&", s)
      return s
    }
    function attr(a, name,   p, r, q) {
      p = index(a, " " name "=\"")
      if (!p) return ""
      r = substr(a, p + length(name) + 3)
      q = index(r, "\"")
      return substr(r, 1, q - 1)
    }
    { s = s $0 "\n" }
    END {
      out = ""; kb = ""
      while ((p = index(s, "<tg-button-row>")) > 0) {
        out = out substr(s, 1, p - 1)
        r = substr(s, p + 15)
        q = index(r, "</tg-button-row>")
        if (q) { row = substr(r, 1, q - 1); s = substr(r, q + 16) } else { row = r; s = "" }
        line = ""
        while ((b = index(row, "<tg-button")) > 0) {
          row = substr(row, b + 10)
          e = index(row, ">"); a = substr(row, 1, e - 1); row = substr(row, e + 1)
          c = index(row, "</tg-button>"); t = substr(row, 1, c - 1); row = substr(row, c + 12)
          ty = attr(a, "type")
          if (ty == "url") v = attr(a, "url"); else if (ty == "copy_text") v = attr(a, "text"); else v = attr(a, "data")
          line = line (line == "" ? "" : RSEP) ty FSEP unesc(v) FSEP unesc(t) FSEP attr(a, "style")
        }
        if (line != "") kb = kb line "\n"
      }
      out = out s
      if (mode == "kbd") { printf "%s", kb; exit }
      res = ""; tdn = 0; inh = 0; inpre = 0
      while ((p = index(out, "<")) > 0) {
        e = index(out, ">")
        if (e < p) break
        seg = substr(out, 1, p - 1)
        if (!inpre) gsub(/\n/, "", seg)
        res = res seg
        tag = substr(out, p, e - p + 1); out = substr(out, e + 1)
        name = tolower(tag); sub(/^<\/?/, "", name); sub(/[ \t\/>].*$/, "", name)
        cl = (substr(tag, 2, 1) == "/")
        if (name == "pre") inpre = !cl
        if (name ~ /^h[1-6]$/) { inh = !cl; res = res (cl ? "</b>\n" : "<b>") }
        else if (name == "br") res = res "\n"
        else if (name == "tr") { if (cl) res = res "\n"; else tdn = 0 }
        else if (name == "td" || name == "th") { if (cl) { tdn++; res = res (tdn == 1 ? ": " : "  ") } }
        else if (name == "li") res = res (cl ? "\n" : "• ")
        else if (name ~ /^(p|table|ul|ol|summary|div)$/) { if (cl) res = res "\n" }
        else if (name ~ /^(b|strong)$/) { if (!inh) res = res tag }
        else if (name ~ /^(i|em|u|ins|s|strike|del|code|pre|a|blockquote|tg-spoiler)$/) res = res tag ((cl && (name == "pre" || name == "blockquote")) ? "\n" : "")
      }
      if (!inpre) gsub(/\n/, "", out)
      res = res out
      gsub(/[ \t]+\n/, "\n", res)
      while (gsub(/\n\n\n/, "\n\n", res)) {}
      sub(/^\n+/, "", res); sub(/\n+$/, "", res)
      printf "%s", res
    }
  '
}

rich_plain_kbd() {
  rich_parse kbd "$1" | jq -Rnc '{inline_keyboard:[inputs | select(length > 0) | split("\u001e")
    | map(split("\u001f") as $f | {text:$f[2]}
      + (if $f[0] == "url" then {url:$f[1]}
         elif $f[0] == "copy_text" then {copy_text:{text:$f[1]}}
         else {callback_data:$f[1]} end)
      + (if ($f[3] // "") != "" then {style:$f[3]} else {} end))]}'
}

# Тот же экран обычным HTML. Нужен, если rich-сообщения не проходят или выключены (KOX_BOT_RICH=0).
plain_show() {
  local CHAT="$1" HTML="$2" MID="$3" TEXT KBD PAYLOAD RES DESC
  TEXT=$(rich_parse text "$HTML")
  [ -z "$TEXT" ] && TEXT="KOX Shield"
  KBD=$(rich_plain_kbd "$HTML")
  [ -z "$KBD" ] && KBD='{"inline_keyboard":[]}'
  if [ -n "$MID" ]; then
    PAYLOAD=$(jq -cn --argjson c "$CHAT" --arg m "$MID" --arg t "$TEXT" --argjson k "$KBD" \
      '{chat_id:$c,message_id:($m|tonumber),text:$t,parse_mode:"HTML",reply_markup:$k,link_preview_options:{is_disabled:true}}')
    RES=$(api_call "editMessageText" "$PAYLOAD")
    echo "$RES" | jq -e '.ok == true' >/dev/null 2>&1 && return 0
    DESC=$(echo "$RES" | jq -r '.description // ""')
    echo "$DESC" | grep -q 'not modified' && return 0
    log "plain edit mid=$MID: $DESC"
  fi
  PAYLOAD=$(jq -cn --argjson c "$CHAT" --arg t "$TEXT" --argjson k "$KBD" \
    '{chat_id:$c,text:$t,parse_mode:"HTML",reply_markup:$k,link_preview_options:{is_disabled:true}}')
  RES=$(api_call "sendMessage" "$PAYLOAD")
  if echo "$RES" | jq -e '.ok == true' >/dev/null 2>&1; then
    echo "$RES" | jq -r '.result.message_id // ""'
    return 0
  fi
  log "plain send: $(echo "$RES" | jq -r '.description // "?"')"
  return 1
}

rich_enabled() { [ "${KOX_BOT_RICH:-1}" != "0" ]; }

# Одно сообщение на весь пульт. Меняется содержимое, новое не шлётся и старое не удаляется.
rich_show() {
  local CHAT="$1" HTML="$2" MID PAYLOAD RES DESC NEW EDIT_MID
  MID=$(panel_load)
  EDIT_MID="$MID"
  if rich_enabled; then
    if [ -n "$MID" ]; then
      PAYLOAD=$(jq -cn --argjson c "$CHAT" --argjson m "$MID" --arg html "$HTML" \
        '{chat_id:$c,message_id:($m|tonumber),rich_message:{html:$html}}')
      RES=$(api_call "editMessageText" "$PAYLOAD")
      echo "$RES" | jq -e '.ok == true' >/dev/null 2>&1 && return 0
      DESC=$(echo "$RES" | jq -r '.description // ""')
      echo "$DESC" | grep -q 'not modified' && return 0
      [ -z "$RES" ] && { log "rich edit mid=$MID: нет ответа"; return 0; }
      echo "$DESC" | grep -q 'Too Many Requests' && { log "rich edit: $DESC"; return 0; }
      log "rich edit mid=$MID: $DESC"
      echo "$DESC" | grep -qi 'not found\|message to edit\|MESSAGE_ID' && EDIT_MID=""
    fi
    if [ -z "$EDIT_MID" ]; then
      PAYLOAD=$(jq -cn --argjson c "$CHAT" --arg html "$HTML" \
        '{chat_id:$c,rich_message:{html:$html}}')
      RES=$(api_call "sendRichMessage" "$PAYLOAD")
      if echo "$RES" | jq -e '.ok == true' >/dev/null 2>&1; then
        MID=$(echo "$RES" | jq -r '.result.message_id // ""')
        [ -n "$MID" ] && panel_save "$MID"
        return 0
      fi
      log "sendRichMessage: $(echo "$RES" | jq -r '.description // "?"'), шлю обычным HTML"
    fi
  fi
  NEW=$(plain_show "$CHAT" "$HTML" "$EDIT_MID") || return 0
  [ -n "$NEW" ] && panel_save "$NEW"
  return 0
}

# update_page ЧАТ РАЗДЕЛ ЗАГОЛОВОК СОДЕРЖИМОЕ [КНОПКИ]
# РАЗДЕЛ подсвечивает пункт меню: home, servers, domains, more; none — экран без меню.
update_page() {
  local CHAT="$1" TAB="$2" HTML
  HTML="<h2>$(_rich_esc "$3")</h2>
$(note_html)
${4}
${5:-}"
  [ "$TAB" != "none" ] && HTML="${HTML}
$(site_nav "$TAB")"
  rich_show "$CHAT" "$HTML"
}

# Долгая операция: без кнопок, чтобы посреди работы не нажать другое.
progress_page() { update_page "$1" none "$2" "$3"; }

# confirm_page ЧАТ РАЗДЕЛ ЗАГОЛОВОК ТЕКСТ ДЕЙСТВИЕ КНОПКА СТИЛЬ ОТМЕНА
confirm_page() {
  update_page "$1" "$2" "$3" "<p>$4</p>" \
    "$(row "$(btn "do_$5" "$6" "$7")" "$(btn "$8" Отмена)")"
}

# prompt_page ЧАТ ОЖИДАНИЕ ЗАГОЛОВОК ТЕКСТ ОТМЕНА
prompt_page() {
  printf '%s' "$2|$1" > "$WAIT_FILE"
  update_page "$1" domains "$3" "<p>$4</p>" "$(back_row "$5" Отмена)"
}

panel_save() { printf '%s' "$1" > "$PANEL_FILE"; }
panel_load() { cat "$PANEL_FILE" 2>/dev/null || echo ""; }

# Пульт переезжает вниз чата: старое сообщение удаляется, следующий экран придёт новым.
panel_reset() {
  local MID
  MID=$(panel_load)
  [ -n "$MID" ] && delete_msg "$1" "$MID"
  rm -f "$PANEL_FILE"
}

# Уведомление отдельным сообщением, без нижнего меню: rich_notice ЧАТ ЗАГОЛОВОК ТЕКСТ [КНОПКИ].
# Нажатие на его кнопку делает это сообщение пультом.
rich_notice() {
  local CHAT="$1" HTML PAYLOAD RES
  HTML="<h2>$(_rich_esc "$2")</h2>
${3}
${4:-}"
  if rich_enabled; then
    PAYLOAD=$(jq -cn --argjson c "$CHAT" --arg html "$HTML" \
      '{chat_id:$c,rich_message:{html:$html}}')
    RES=$(api_call "sendRichMessage" "$PAYLOAD")
    echo "$RES" | jq -e '.ok == true' >/dev/null 2>&1 && return 0
    log "rich notice: $(echo "$RES" | jq -r '.description // "?"'), шлю обычным HTML"
  fi
  plain_show "$CHAT" "$HTML" "" >/dev/null
}

# ── Register bot commands (shows "/" menu in Telegram input) ──────────────────
setup_commands() {
  local CMDS
  CMDS=$(jq -cn '[
    {"command":"dns", "description":"Защита DNS"},
    {"command":"menu",     "description":"Пульт"},
    {"command":"servers",  "description":"Серверы"},
    {"command":"status",   "description":"Диагностика"},
    {"command":"settings", "description":"Настройки"},
    {"command":"on",       "description":"Включить туннель"},
    {"command":"off",      "description":"Выключить туннель"},
    {"command":"update",   "description":"Обновить KOX"},
    {"command":"sub",      "description":"Задать ссылку подписки"},
    {"command":"help",     "description":"Помощь"}
  ]')
  local RES
  RES=$(api_call "setMyCommands" "{\"commands\":${CMDS}}")
  log "setMyCommands: $(echo "$RES" | jq -r '.ok')"
}

h_home() {
  local CHAT="$1" LABEL VPN XRAY HY="" ACT
  [ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null
  LABEL=$(bot_current_server_label)
  pgrep xray >/dev/null 2>&1 && XRAY="работает" || XRAY="остановлен"
  if [ "${KOX_PROTO:-vless}" = "hysteria2" ]; then
    pgrep -f hysteria >/dev/null 2>&1 && HY="работает" || HY="остановлен"
    HY="<tr><td>Hysteria</td><td>${HY}</td></tr>"
  fi
  if [ -f /tmp/kox-vpn-off ]; then
    VPN="выключен"
    ACT=$(btn do_on Включить success)
  else
    VPN="включён"
    ACT=$(btn confirm_off Выключить danger)
  fi
  update_page "$CHAT" home "KOX Shield" "<table>
<tr><td>Туннель</td><td><b>${VPN}</b></td></tr>
<tr><td>Сервер</td><td>$(_rich_esc "${LABEL:-—}")</td></tr>
<tr><td>Протокол</td><td>$(_rich_esc "${KOX_PROTO:-vless}")</td></tr>
<tr><td>Xray</td><td>${XRAY}</td></tr>
${HY}
</table>" "$(row "$ACT" "$(btn confirm_restart Перезапустить)")"
}

h_more() {
  update_page "$1" more "Ещё" "<p>KOX Shield v${KOX_VERSION}</p>" \
    "$(row "$(btn diag Диагностика)" "$(btn backup_menu Бэкапы)")
$(row "$(btn dns 'Защита DNS')")
$(row "$(btn settings Настройки)" "$(btn help Помощь)")"
}

# ── Handlers ──────────────────────────────────────────────────────────────────

h_diag() {
  local CHAT="$1" VPN XRAY PORT IPT SRV CONN ERRSIZE
  send_typing "$CHAT"
  [ -f /tmp/kox-vpn-off ] && VPN="выключен" || VPN="включён"
  pgrep xray >/dev/null 2>&1 && XRAY="работает" || XRAY="остановлен"
  netstat -tln 2>/dev/null | grep -q ':10808 ' && PORT="слушает" || PORT="закрыт"
  iptables -t nat -L XRAY_REDIRECT 2>/dev/null | grep -q REDIRECT && IPT="есть" || IPT="нет"
  SRV=$(bot_current_server_host)
  CONN=$(netstat -tn 2>/dev/null | grep ':10808' 2>/dev/null | wc -l | tr -d ' \n\r')
  case "$CONN" in ''|*[!0-9]*) CONN=0 ;; esac
  ERRSIZE=$(ls -lh "$ERRLOG" 2>/dev/null | awk '{print $5}')
  update_page "$CHAT" more "Диагностика" "<table>
<tr><td>Туннель</td><td>${VPN}</td></tr>
<tr><td>Адрес сервера</td><td><code>$(_rich_esc "${SRV:-—}")</code></td></tr>
<tr><td>Xray</td><td>${XRAY}</td></tr>
<tr><td>Порт 10808</td><td>${PORT}</td></tr>
<tr><td>Перехват трафика</td><td>${IPT}</td></tr>
<tr><td>Соединений</td><td>${CONN}</td></tr>
<tr><td>Журнал ошибок</td><td>$(_rich_esc "${ERRSIZE:-0}")</td></tr>
<tr><td>Версия</td><td>v${KOX_VERSION}</td></tr>
</table>" "$(row "$(btn doctor 'Проверить VPN и DNS')")
$(row "$(btn log 'Журнал Xray')" "$(btn watchdog_log Watchdog)")
$(row "$(btn test_config 'Проверить конфиг')" "$(btn do_fix_nat 'Починить NAT')")
$(row "$(btn clean_legacy 'Старые VPN')" "$(btn confirm_clearlog 'Очистить журналы' danger)")
$(back_row more_menu)"
}

h_servers_menu() {
  local CHAT="$1" SI PROTO PORT HY="" BODY KBD=""
  [ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null
  SI=$(kox_show_server_info "$KOXCONF" "$CONF")
  PROTO=$(printf '%s\n' "$SI" | sed -n 's/^PROTO=//p')
  PORT=$(printf '%s\n' "$SI" | sed -n 's/^PORT=//p')
  if [ "${PROTO:-vless}" = "hysteria2" ]; then
    pgrep -f hysteria >/dev/null 2>&1 && HY="работает" || HY="остановлен"
    HY="<tr><td>Hysteria</td><td>${HY}</td></tr>"
  fi
  BODY="<table>
<tr><td>Сейчас</td><td><b>$(_rich_esc "$(bot_current_server_label)")</b></td></tr>
<tr><td>Протокол</td><td>$(_rich_esc "${PROTO:-vless}") · $(_rich_esc "${PORT:-443}")</td></tr>
${HY}
<tr><td>Основной</td><td>$(_rich_esc "${KOX_PREFERRED_REMARK:-не задан}")</td></tr>
<tr><td>Резервный</td><td>$(_rich_esc "${KOX_BACKUP_REMARK:-не задан}")</td></tr>
</table>"
  if [ -n "${KOX_SUB_URL:-}" ]; then
    KBD="$(row "$(btn switch_list 'Сменить сервер' primary)")
$(row "$(btn failover_settings Failover)" "$(btn do_update_sub 'Обновить подписку')")
$(row "$(btn_copy "$KOX_SUB_URL" 'Скопировать подписку')")"
  else
    BODY="${BODY}
<p>Подписка не задана. Отправьте боту <code>/sub ссылка</code>.</p>"
  fi
  update_page "$CHAT" servers "Серверы" "$BODY" "$KBD"
}

# URL-decode %XX encoded string (handles UTF-8 / emoji, no python3 needed)
urldecode() {
  printf "%b" "$(printf '%s' "$1" | sed 's/+/ /g; s/%/\\x/g')"
}

# Fetch subscription, show servers with names + ping
h_switch_list() {
  local CHAT="$1" SUB_URL RAW DECODED SERVERS CURRENT_SRV N ROWS="" LABEL
  [ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null
  SUB_URL="${KOX_SUB_URL:-}"
  if [ -z "$SUB_URL" ]; then
    note_set "Подписка не задана: отправьте /sub и ссылку"
    h_servers_menu "$CHAT"
    return
  fi

  progress_page "$CHAT" "Серверы" "<p>Загружаю подписку и меряю пинг до каждого сервера. Это несколько секунд.</p>"

  RAW=$(tg_curl -fsSL --max-time 15 "$SUB_URL" 2>/dev/null)
  if [ -z "$RAW" ]; then
    note_set "Не удалось скачать подписку"
    h_servers_menu "$CHAT"
    return
  fi
  DECODED=$(printf '%s' "$RAW" | base64 -d 2>/dev/null || printf '%s' "$RAW")

  # Each line is a full vless:// (Reality) or hysteria2://|hy2:// (QUIC) URL
  SERVERS=$(printf '%s' "$DECODED" | grep -E "$KOX_URI_GREP")
  if [ -z "$SERVERS" ]; then
    note_set "В подписке нет серверов"
    h_servers_menu "$CHAT"
    return
  fi

  CURRENT_SRV="${KOX_SERVER:-}"
  [ -z "$CURRENT_SRV" ] && CURRENT_SRV=$(grep -m1 '"address"' "$CONF" 2>/dev/null | sed 's/.*"address": *"\([^"]*\)".*/\1/')

  # Build server list with ping — save to file for callback use
  printf '' > /tmp/kox-servers.txt
  local IDX=0
  printf '%s\n' "$SERVERS" | while IFS= read -r VLINE; do
    [ -z "$VLINE" ] && continue
    local HOST PORT REMARK ENCODED_REMARK
    HOST=$(uri_host "$VLINE")
    PORT=$(uri_port "$VLINE"); [ -z "$PORT" ] && PORT=443
    # Extract remark: everything after last '#' (avoid BusyBox grep \t\r\n issues)
    ENCODED_REMARK=$(printf '%s' "$VLINE" | sed 's/.*#//')
    REMARK=$(urldecode "$ENCODED_REMARK")
    [ -z "$REMARK" ] && REMARK="$HOST"
    # Measure ping (1 packet, 2s timeout)
    local PING_MS
    PING_MS=$(ping -c 1 -W 2 "$HOST" 2>/dev/null | grep 'time=' | sed 's/.*time=\([0-9.]*\).*/\1/' | head -1)
    [ -z "$PING_MS" ] && PING_MS="—"
    # Use TAB as delimiter (server names can contain '|' e.g. "Germany | Klever")
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${IDX}" "${HOST}" "${PORT}" "${REMARK}" "${PING_MS}" "${VLINE}" >> /tmp/kox-servers.txt
    IDX=$((IDX+1))
  done

  N=$(wc -l < /tmp/kox-servers.txt 2>/dev/null | tr -d ' ')
  if [ "${N:-0}" -eq 0 ]; then
    note_set "Не удалось разобрать серверы из подписки"
    h_servers_menu "$CHAT"
    return
  fi

  while IFS='	' read -r IDX HOST PORT REMARK PING_MS VLINE; do
    [ -z "$HOST" ] && continue
    if [ "$PING_MS" = "—" ]; then
      LABEL="${REMARK} · нет ответа"
    else
      LABEL="${REMARK} · $(printf '%s' "$PING_MS" | cut -d. -f1) мс"
    fi
    if [ "$HOST" = "$CURRENT_SRV" ]; then
      ROWS="${ROWS}$(row "$(btn srv_already_active "$LABEL" success)")
"
    else
      ROWS="${ROWS}$(row "$(btn "switch_srv_${IDX}" "$LABEL")")
"
    fi
  done < /tmp/kox-servers.txt

  update_page "$CHAT" servers "Сменить сервер" "<p>Зелёный — текущий. Пинг меряется с роутера.</p>" \
    "${ROWS}$(row "$(btn switch_list 'Обновить пинг')" "$(btn servers_menu Назад)")"
}

# Actually switch to the selected server (safe: backup + restore on failure)
h_do_switch() {
  local CHAT="$1" IDX="$2"
  local SRV_LINE VLESS_URL HOST PORT REMARK R RETRY SEL_PROTO CURRENT_SRV

  if [ ! -f /tmp/kox-servers.txt ]; then
    note_set "Список серверов устарел, откройте его заново"
    h_servers_menu "$CHAT"
    return
  fi

  # Format: IDX<TAB>HOST<TAB>PORT<TAB>REMARK<TAB>PING<TAB>VLESS_URL
  SRV_LINE=$(grep "^${IDX}	" /tmp/kox-servers.txt | head -1)
  if [ -z "$SRV_LINE" ]; then
    note_set "Сервер не найден, откройте список заново"
    h_servers_menu "$CHAT"
    return
  fi

  HOST=$(printf '%s' "$SRV_LINE"   | cut -f2)
  PORT=$(printf '%s' "$SRV_LINE"   | cut -f3)
  REMARK=$(printf '%s' "$SRV_LINE" | cut -f4)
  VLESS_URL=$(printf '%s' "$SRV_LINE" | cut -f6-)
  R="<p><b>$(_rich_esc "$REMARK")</b> · <code>$(_rich_esc "${HOST}:${PORT:-443}")</code></p>"
  RETRY="$(row "$(btn switch_list 'Выбрать другой' primary)" "$(btn servers_menu Назад)")"

  # Active protocol of the selected server (vless | hysteria2)
  SEL_PROTO=$(uri_proto "$VLESS_URL")

  # Check if already connected to this server (compare vs kox.conf KOX_SERVER,
  # because in hysteria mode config.json holds 127.0.0.1, not the real host).
  CURRENT_SRV=$(grep -m1 '^KOX_SERVER=' "$KOXCONF" 2>/dev/null | cut -d'"' -f2)
  [ -z "$CURRENT_SRV" ] && CURRENT_SRV=$(grep -m1 '"address"' "$CONF" 2>/dev/null | sed 's/.*"address": *"\([^"]*\)".*/\1/')
  if [ "$HOST" = "$CURRENT_SRV" ]; then
    note_set "Вы уже на этом сервере"
    h_servers_menu "$CHAT"
    return
  fi

  # Parse VLESS fields (only meaningful for vless; hysteria parsed inside helper)
  local UUID PARAMS SNI FLOW PBKEY SID FP SPX
  UUID=$(uri_userinfo "$VLESS_URL")
  PARAMS=$(printf '%s' "$VLESS_URL" | sed 's/.*?\(.*\)#.*/\1/; s/.*?\(.*\)/\1/')
  SNI=$(printf '%s' "$PARAMS"  | grep -o 'sni=[^&]*'  | cut -d= -f2)
  # IMPORTANT: flow may be ABSENT (server doesn't use Vision wrapper).
  FLOW=$(printf '%s' "$PARAMS" | grep -o 'flow=[^&]*' | cut -d= -f2)
  PBKEY=$(printf '%s' "$PARAMS" | grep -o 'pbk=[^&]*'  | cut -d= -f2)
  SID=$(printf '%s' "$PARAMS"   | grep -o 'sid=[^&]*'  | cut -d= -f2)
  FP=$(printf '%s' "$PARAMS"    | grep -o 'fp=[^&]*'   | cut -d= -f2)
  SPX=$(printf '%s' "$PARAMS"   | grep -o 'spx=[^&]*'  | cut -d= -f2)
  SPX=$(urldecode "${SPX:-/}")

  if [ -z "$HOST" ] || { [ "$SEL_PROTO" = "vless" ] && [ -z "$UUID" ]; }; then
    update_page "$CHAT" servers "Не удалось переключиться" \
      "${R}<p>Ссылку этого сервера не получилось разобрать.</p>" "$RETRY"
    return
  fi

  send_typing "$CHAT"
  progress_page "$CHAT" "Переключение" "${R}<p>Шаг 1 из 4 · проверяю, что сервер отвечает</p>"

  # ── Pre-flight: verify TCP+TLS reachability BEFORE touching the working tunnel ──
  # If the new server is offline/unreachable, abort here with no rollback needed.
  # NOTE: BusyBox `nc` has no -w/-z flags and `timeout` is missing — we use curl,
  # which has --connect-timeout and reliably returns exit 0 only on full TLS connect.
  PRE_OK=0
  if [ "$SEL_PROTO" = "vless" ]; then
    for i in 1 2 3; do
      if curl -s -o /dev/null -k --connect-timeout 3 --max-time 5 \
           "https://${HOST}:${PORT:-443}/" 2>/dev/null; then
        PRE_OK=1; break
      fi
      sleep 1
    done
  fi
  # Hysteria is UDP/QUIC (no TLS-over-TCP) — and as a fallback for vless,
  # verify the host is at least alive via ICMP.
  if [ "$PRE_OK" = "0" ]; then
    ping -c 1 -W 2 "$HOST" >/dev/null 2>&1 && PRE_OK=1
  fi

  if [ "$PRE_OK" = "0" ]; then
    update_page "$CHAT" servers "Сервер недоступен" \
      "${R}<p>Сервер не отвечает. Текущее подключение не тронуто, связь работает.</p>" "$RETRY"
    return
  fi

  progress_page "$CHAT" "Переключение" "${R}<p>Шаг 2 из 4 · сохраняю текущий конфиг и применяю новый</p>"

  # Backup current config and kox.conf
  cp "$CONF" /tmp/kox-config-backup.json 2>/dev/null
  cp "$KOXCONF" /tmp/kox-conf-backup 2>/dev/null

  # ── Step 1: rebuild the kox-proxy outbound (by tag) for the new protocol ──
  # CRITICAL: rebuild config.json BEFORE touching kox.conf so a failure leaves
  # both files consistent (still pointing at the old server). The transparent
  # inbounds + routing rules are preserved (we only swap the kox-proxy outbound).
  local APPLY_OK=1
  if [ "$SEL_PROTO" = "hysteria2" ]; then
    # Hysteria: write client.yaml, start local socks, point kox-proxy at it.
    # Set KOX_PROTO BEFORE start — S25hysteria init gates on it.
    kox_hysteria_write_conf "$VLESS_URL" || { note_set "Ошибка записи Hysteria"; h_home "$CHAT"; return 1; }
    conf_set KOX_PROTO hysteria2
    bot_hysteria_start
    bot_proxy_set_socks || APPLY_OK=0
  else
    # VLESS/Reality: native outbound; stop any running hysteria client.
    bot_hysteria_stop
    bot_proxy_set_vless "$HOST" "${PORT:-443}" "$UUID" "$FLOW" \
      "${SNI:-www.google.com}" "$PBKEY" "$SID" "${FP:-chrome}" "${SPX:-/}" || APPLY_OK=0
  fi

  if [ "$APPLY_OK" = "0" ] || ! jq -e . "$CONF" >/dev/null 2>&1; then
    # Roll back config + kox.conf to the known-good backup.
    cp /tmp/kox-config-backup.json "$CONF" 2>/dev/null
    cp /tmp/kox-conf-backup "$KOXCONF" 2>/dev/null
    update_page "$CHAT" servers "Не удалось переключиться" \
      "${R}<p>Новый конфиг не собрался, текущий сервер не изменён. Подробности: <code>kox log</code>.</p>" "$RETRY"
    return
  fi

  # ── Step 2: NOW update kox.conf (config.json already rebuilt) ─────────
  # note: FLOW may be EMPTY (don't default it!)
  conf_set KOX_PROTO "$SEL_PROTO"
  conf_set KOX_SERVER "$HOST"
  conf_set KOX_PORT "${PORT:-443}"
  conf_set KOX_UUID "$UUID"
  conf_set KOX_SNI "${SNI:-www.google.com}"
  conf_set KOX_FLOW "$FLOW"

  # ── Step 3: restart xray (kox-proxy front-end). ───────────────────────
  # NOTE: BusyBox on Keenetic does NOT have pkill, only killall/pidof/kill.
  killall xray 2>/dev/null
  sleep 2
  if [ -x "$XRAY_INIT" ]; then
    "$XRAY_INIT" start >/dev/null 2>&1
  else
    /opt/sbin/xray -config "$CONF" >> /opt/var/log/xray-err.log 2>&1 &
  fi

  progress_page "$CHAT" "Переключение" "${R}<p>Шаг 3 из 4 · перезапускаю Xray</p>"

  # Stage 1: wait for xray process + port 10808 to listen (up to 10 sec).
  XRAY_UP=0
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if pgrep xray >/dev/null 2>&1 && netstat -ln 2>/dev/null | grep -q ':10808 '; then
      XRAY_UP=1
      break
    fi
    sleep 1
  done

  progress_page "$CHAT" "Переключение" "${R}<p>Шаг 4 из 4 · проверяю туннель запросом к api.telegram.org</p>"

  # Stage 2: end-to-end VPN test — try to reach Telegram API through SOCKS proxy.
  # Trimmed to 4 attempts × 3s = ~12s max so user doesn't wait too long.
  TUNNEL_OK=0
  HTTP_CODE=000
  if [ "$XRAY_UP" = "1" ]; then
    for i in 1 2 3 4; do
      HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" \
        -x socks5h://127.0.0.1:10809 --max-time 3 \
        "https://api.telegram.org" 2>/dev/null)
      # Any 1xx/2xx/3xx/4xx/5xx == HTTP response received, tunnel works.
      case "$HTTP_CODE" in
        000|"") sleep 1 ;;
        *)      TUNNEL_OK=1; break ;;
      esac
    done
  fi

  if [ "$TUNNEL_OK" = "1" ]; then
    note_set "Подключено: ${REMARK}"
    bot_cache_server_label "$HOST" "$REMARK"
    h_home "$CHAT"
    return
  fi

  # Auto-revert: VPN test failed, restore the previous working config
  local FAIL_REASON ROLLBACK_STATUS
  if [ "$XRAY_UP" = "0" ]; then
    FAIL_REASON="Xray не запустился: порт 10808 не открылся"
  else
    FAIL_REASON="Туннель через новый сервер не работает"
  fi

  progress_page "$CHAT" "Откат" "${R}<p>${FAIL_REASON}. Возвращаю прежний сервер.</p>"

  cp /tmp/kox-config-backup.json "$CONF" 2>/dev/null
  cp /tmp/kox-conf-backup "$KOXCONF" 2>/dev/null
  # Restore hysteria client state to match the rolled-back config.
  PREV_PROTO=$(grep -m1 '^KOX_PROTO=' "$KOXCONF" 2>/dev/null | cut -d'"' -f2)
  if [ "$PREV_PROTO" = "hysteria2" ]; then
    bot_hysteria_start
  else
    bot_hysteria_stop
  fi
  killall xray 2>/dev/null; sleep 2
  if [ -x "$XRAY_INIT" ]; then
    "$XRAY_INIT" start >/dev/null 2>&1
  else
    /opt/sbin/xray -config "$CONF" >> /opt/var/log/xray-err.log 2>&1 &
  fi
  # Wait for rollback xray to come up
  for i in 1 2 3 4 5 6 7 8 9 10; do
    pgrep xray >/dev/null 2>&1 && netstat -ln 2>/dev/null | grep -q ':10808 ' && break
    sleep 1
  done
  # Verify rollback tunnel works (3 attempts × 3s = 9s)
  ROLLBACK_STATUS="туннель не отвечает, проверьте VPN вручную"
  for i in 1 2 3; do
    RC=$(curl -s -o /dev/null -w "%{http_code}" \
      -x socks5h://127.0.0.1:10809 --max-time 3 \
      "https://api.telegram.org" 2>/dev/null)
    case "$RC" in
      000|"") sleep 1 ;;
      *)      ROLLBACK_STATUS="связь восстановлена"; break ;;
    esac
  done

  update_page "$CHAT" servers "Переключение отменено" \
    "${R}<p>${FAIL_REASON}.</p><p>Вернул прежний сервер: ${ROLLBACK_STATUS}.</p>" "$RETRY"
}

h_on() {
  local CHAT="$1"
  rm -f /tmp/kox-vpn-off
  if type kox_apply_nat_rules >/dev/null 2>&1 && kox_apply_nat_rules; then
    note_set "Туннель включён"
  elif NAT=$(ls /opt/etc/ndm/netfilter.d/*nat.sh 2>/dev/null | head -1) && [ -n "$NAT" ] && sh "$NAT" 2>/dev/null; then
    sh "$NAT" ip6tables 2>/dev/null || true
    note_set "Туннель включён"
  else
    note_set "Не удалось применить правила iptables"
  fi
  h_home "$CHAT"
}

h_off() {
  local CHAT="$1"
  touch /tmp/kox-vpn-off
  iptables -t nat -F XRAY_REDIRECT 2>/dev/null || true
  iptables -t nat -D PREROUTING -i br0 -p tcp -j XRAY_REDIRECT 2>/dev/null || true
  iptables -t nat -D PREROUTING -i br0 -p udp --dport 443 -j XRAY_REDIRECT 2>/dev/null || true
  iptables -t mangle -D PREROUTING -i br0 -p udp --dport 443 -j DROP 2>/dev/null || true
  iptables -t nat -X XRAY_REDIRECT 2>/dev/null || true
  ip6tables -t nat -F XRAY_REDIRECT 2>/dev/null || true
  ip6tables -t nat -D PREROUTING -i br0 -p tcp -j XRAY_REDIRECT 2>/dev/null || true
  ip6tables -t mangle -D PREROUTING -i br0 -p udp --dport 443 -j DROP 2>/dev/null || true
  ip6tables -t nat -X XRAY_REDIRECT 2>/dev/null || true
  note_set "Туннель выключен, трафик идёт напрямую"
  h_home "$CHAT"
}

h_restart() {
  local CHAT="$1"
  send_typing "$CHAT"
  [ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null
  if [ "${KOX_PROTO:-vless}" = "hysteria2" ]; then
    bot_hysteria_start 2>/dev/null
  fi
  "$XRAY_INIT" restart >/dev/null 2>&1
  sleep 2
  if [ "${KOX_PROTO:-vless}" = "hysteria2" ] && ! pgrep -f hysteria >/dev/null 2>&1; then
    bot_hysteria_start 2>/dev/null
    sleep 1
  fi
  if pgrep xray >/dev/null 2>&1; then
    note_set "VPN перезапущен"
  else
    note_set "Xray не запустился. Причину ищите в Ещё → Диагностика → Журнал Xray"
  fi
  h_home "$CHAT"
}

h_test() {
  local CHAT="$1" RESULT
  send_typing "$CHAT"
  RESULT=$(/opt/sbin/xray -test -config "$CONF" 2>&1 | tail -3)
  if echo "$RESULT" | grep -q "Configuration OK"; then
    note_set "Конфиг Xray в порядке"
    h_diag "$CHAT"
  else
    update_page "$CHAT" more "Проверка конфига" "<p>Xray нашёл ошибку:</p>
$(pre_html "$RESULT")" "$(back_row diag)"
  fi
}

h_domains_menu() {
  local CHAT="$1" ND NI NC
  ND=$(grep '"domain:' "$CONF" 2>/dev/null | grep -vc 'kox-custom-marker')
  NI=$(grep -E '"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+"' "$CONF" 2>/dev/null | grep -vc '192\.0\.2\.255')
  NC=$(grep -vc '^$' "${KOX_LISTS_DIR}/kox-lists-loaded.conf" 2>/dev/null)
  update_page "$CHAT" domains "Домены" "<table>
<tr><td>Домены в туннеле</td><td><b>${ND:-0}</b></td></tr>
<tr><td>IP и подсети</td><td>${NI:-0}</td></tr>
<tr><td>Категории</td><td>${NC:-0}</td></tr>
</table>" "$(row "$(btn prompt_add Добавить primary)" "$(btn prompt_del Удалить)")
$(row "$(btn prompt_check Проверить)" "$(btn list Список)")
$(row "$(btn list_ip 'IP-адреса')" "$(btn listcats Категории)")"
}

h_list() {
  local CHAT="$1" COUNT DOMAINS NOTE=""
  send_typing "$CHAT"
  COUNT=$(grep '"domain:' "$CONF" 2>/dev/null | grep -vc 'kox-custom-marker')
  DOMAINS=$(grep '"domain:' "$CONF" 2>/dev/null | grep -v 'kox-custom-marker' | \
    sed 's/.*"domain:\([^"]*\)".*/\1/' | sort | head -50)
  [ "${COUNT:-0}" -gt 50 ] && NOTE="<p><i>Показаны первые 50 из ${COUNT}.</i></p>"
  update_page "$CHAT" domains "Домены в туннеле" "<p>Всего: <b>${COUNT:-0}</b></p>
$(pre_html "$DOMAINS")
${NOTE}" "$(back_row domains_menu)"
}

h_list_ip() {
  local CHAT="$1" IPS IPV6
  IPS=$(grep -E '"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+"' "$CONF" 2>/dev/null | \
    grep -v '192\.0\.2\.255' | sed 's/.*"\([0-9./]*\)".*/\1/')
  IPV6=$(grep -E '"[0-9a-f:]+/[0-9]+"' "$CONF" 2>/dev/null | \
    sed 's/.*"\([0-9a-f:./]*\)".*/\1/')
  update_page "$CHAT" domains "IP и подсети" "<p><b>IPv4</b></p>
$(pre_html "$IPS")
<p><b>IPv6</b></p>
$(pre_html "$IPV6")" "$(row "$(btn prompt_add_ip 'Добавить IP' primary)" "$(btn prompt_del_ip 'Удалить IP')")
$(back_row domains_menu)"
}

h_log() {
  local CHAT="$1" LOGS
  send_typing "$CHAT"
  LOGS=$(tail -25 "$ERRLOG" 2>/dev/null | grep -v "^$" | tail -c 3000)
  update_page "$CHAT" more "Журнал Xray" "$(pre_html "${LOGS:-Журнал пуст, ошибок нет}")" "$(back_row diag)"
}

h_backup() {
  local CHAT="$1" TS
  mkdir -p /opt/etc/xray/backups
  TS=$(date +%Y%m%d_%H%M%S)
  if cp "$CONF" "/opt/etc/xray/backups/config_${TS}.json"; then
    note_set "Бэкап создан: config_${TS}.json"
  else
    note_set "Не удалось создать бэкап"
  fi
  h_backup_menu "$CHAT"
}

h_clearlog() {
  local CHAT="$1"
  printf '' > "$ERRLOG" 2>/dev/null || true
  printf '' > "/opt/var/log/xray-acc.log" 2>/dev/null || true
  printf '' > "$BOT_LOG" 2>/dev/null || true
  note_set "Журналы очищены"
  h_diag "$CHAT"
}

h_add_domain() {
  local CHAT="$1" DOM="$2"
  if ! kox_validate_domain "$DOM"; then
    note_set "Некорректный домен: ${DOM}"
  elif grep -qF "\"domain:${DOM}\"" "$CONF" 2>/dev/null; then
    note_set "${DOM} уже в туннеле"
  elif grep -q "$DOMAIN_MARKER" "$CONF"; then
    _line=$(printf '          "domain:%s",' "$DOM")
    if kox_config_insert_line "$CONF" "$DOMAIN_MARKER" "$_line"; then
      "$XRAY_INIT" restart >/dev/null 2>&1
      note_set "${DOM} добавлен, Xray перезапущен"
    else
      note_set "${DOM} не записан: строка сломала бы конфиг"
    fi
  else
    note_set "В конфиге нет метки для своих доменов"
  fi
  h_domains_menu "$CHAT"
}

h_del_domain() {
  local CHAT="$1" DOM="$2"
  if grep -qF "\"domain:${DOM}\"" "$CONF" 2>/dev/null; then
    grep -vF "\"domain:${DOM}\"" "$CONF" > /tmp/kox-tmp.json && \
      mv /tmp/kox-tmp.json "$CONF"
    "$XRAY_INIT" restart >/dev/null 2>&1
    note_set "${DOM} удалён, Xray перезапущен"
  else
    note_set "${DOM} нет в туннеле"
  fi
  h_domains_menu "$CHAT"
}

h_check_domain() {
  local CHAT="$1" DOM="$2"
  if grep -qF "\"domain:${DOM}\"" "$CONF" 2>/dev/null; then
    note_set "${DOM} идёт через туннель"
  else
    note_set "${DOM} идёт напрямую"
  fi
  h_domains_menu "$CHAT"
}

h_add_ip() {
  local CHAT="$1" IP="$2"
  if ! kox_validate_ip_cidr "$IP"; then
    note_set "Некорректный IP или подсеть: ${IP}"
  elif grep -qF "\"${IP}\"" "$CONF" 2>/dev/null; then
    note_set "${IP} уже в туннеле"
  elif grep -q "$IP_MARKER" "$CONF"; then
    _line=$(printf '          "%s",' "$IP")
    if kox_config_insert_line "$CONF" "$IP_MARKER" "$_line"; then
      "$XRAY_INIT" restart >/dev/null 2>&1
      note_set "${IP} добавлен, Xray перезапущен"
    else
      note_set "${IP} не записан: строка сломала бы конфиг"
    fi
  else
    note_set "В конфиге нет метки для своих IP"
  fi
  h_list_ip "$CHAT"
}

h_del_ip() {
  local CHAT="$1" IP="$2"
  if ! kox_validate_ip_cidr "$IP"; then
    note_set "Некорректный IP или подсеть: ${IP}"
  elif grep -qF "\"${IP}\"" "$CONF" 2>/dev/null; then
    grep -vF "\"${IP}\"" "$CONF" > /tmp/kox-tmp.json && mv /tmp/kox-tmp.json "$CONF"
    "$XRAY_INIT" restart >/dev/null 2>&1
    note_set "${IP} удалён, Xray перезапущен"
  else
    note_set "${IP} нет в туннеле"
  fi
  h_list_ip "$CHAT"
}

h_fix_nat() {
  local CHAT="$1" OUT
  send_typing "$CHAT"
  OUT=$(/opt/bin/kox fix-nat 2>&1 | tail -8)
  update_page "$CHAT" more "Починка NAT" "<p>Правила перехвата для YouTube и QUIC пересобраны.</p>
$(pre_html "$OUT")" "$(back_row diag)"
}

h_switch_auto() {
  local CHAT="$1" OUT
  progress_page "$CHAT" "Проверка failover" "<p>Проверяю серверы из подписки, резервный первым.</p>"
  OUT=$(/opt/bin/kox switch-auto 2>&1 | tail -15)
  update_page "$CHAT" servers "Проверка failover" "$(pre_html "$OUT")" "$(back_row failover_settings)"
}

h_update_sub() {
  local CHAT="$1" OUT
  progress_page "$CHAT" "Подписка" "<p>Обновляю подписку…</p>"
  OUT=$(/opt/bin/kox update-sub 2>&1 | tail -10)
  update_page "$CHAT" servers "Подписка" "$(pre_html "$OUT")" "$(back_row servers_menu)"
}

h_watchdog_log() {
  local CHAT="$1" TAIL
  TAIL=$(tail -25 /opt/var/log/kox-watchdog.log 2>/dev/null)
  update_page "$CHAT" more "Журнал watchdog" "$(pre_html "${TAIL:-Журнал пуст}")" "$(back_row diag)"
}

h_restore_list() {
  local CHAT="$1" BDIR="/opt/etc/xray/backups" ROWS="" IDX=0 F LABEL
  printf '' > /tmp/kox-restore-list.txt
  ls -t "$BDIR"/config_*.json 2>/dev/null | head -5 | while IFS= read -r F; do
    [ -n "$F" ] && printf '%s\n' "$F" >> /tmp/kox-restore-list.txt
  done
  if [ ! -s /tmp/kox-restore-list.txt ]; then
    note_set "Бэкапов пока нет"
    h_backup_menu "$CHAT"
    return
  fi
  while IFS= read -r F; do
    LABEL=$(basename "$F" .json | sed 's/config_//; s/^\(....\)\(..\)\(..\)_\(..\)\(..\).*/\3.\2.\1 \4:\5/')
    ROWS="${ROWS}$(row "$(btn "restore_${IDX}" "$LABEL")")
"
    IDX=$((IDX+1))
  done < /tmp/kox-restore-list.txt
  update_page "$CHAT" more "Восстановить бэкап" "<p>Выберите копию. Xray перезапустится с ней.</p>" \
    "${ROWS}$(back_row backup_menu)"
}

h_do_restore() {
  local CHAT="$1" IDX="$2" F OUT
  F=$(sed -n "$((IDX+1))p" /tmp/kox-restore-list.txt 2>/dev/null)
  if [ -z "$F" ]; then
    note_set "Бэкап не найден, откройте список заново"
    h_backup_menu "$CHAT"
    return
  fi
  OUT=$(/opt/bin/kox restore "$F" 2>&1 | tail -8)
  rm -f /tmp/kox-restore-list.txt
  update_page "$CHAT" more "Конфиг восстановлен" "$(pre_html "$OUT")" "$(back_row backup_menu)"
}

h_help() {
  local CHAT="$1"
  update_page "$CHAT" more "Помощь" "<table>
<tr><td>Обзор</td><td>туннель: включить, выключить, перезапустить</td></tr>
<tr><td>Серверы</td><td>смена сервера, failover, подписка</td></tr>
<tr><td>Домены</td><td>что идёт через туннель: домены, IP, категории</td></tr>
<tr><td>Ещё</td><td>диагностика, бэкапы, настройки</td></tr>
</table>
<p>Команды: <code>/menu</code> <code>/servers</code> <code>/status</code> <code>/add домен</code> <code>/check домен</code> <code>/sub ссылка</code> <code>/update</code></p>
<p>Если после смены сервера туннель не заработал, бот сам вернёт прежний. Если Xray упал, watchdog снимает перехват, и интернет работает напрямую.</p>
<p><a href=\"https://t.me/PrivateProxyKox\">t.me/PrivateProxyKox</a></p>" "$(back_row more_menu)"
}

# ── List update notification helpers ──────────────────────────────────────────

# ── Conf helpers ──────────────────────────────────────────────────────────────

conf_get() { grep "^${1}=" "$KOXCONF" 2>/dev/null | sed 's/^[^=]*=//;s/^"//;s/"$//' ; }

conf_set() { kox_conf_set "$1" "$2" "$KOXCONF"; }

notify_allowed() {
  KEY_ON="$1"; KEY_SKIP="$2"
  [ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null
  VAL=$(conf_get "$KEY_ON"); [ "${VAL:-yes}" = "no" ] && return 1
  SKIP=$(conf_get "$KEY_SKIP"); NOW=$(date +%s 2>/dev/null || echo 0)
  [ "${SKIP:-0}" -gt "$NOW" ] 2>/dev/null && return 1
  return 0
}

lists_notify_allowed() { notify_allowed KOX_LIST_NOTIFY KOX_LIST_NOTIFY_SKIP_UNTIL; }
upgrade_notify_allowed() { notify_allowed KOX_UPGRADE_NOTIFY KOX_UPGRADE_NOTIFY_SKIP_UNTIL; }

snooze() {
  KEY="$1"; DAYS="$2"
  NOW=$(date +%s 2>/dev/null || echo 0)
  conf_set "$KEY" "$((NOW + DAYS * 86400))"
}

lists_set_snooze()   { snooze KOX_LIST_NOTIFY_SKIP_UNTIL "$1"; }
upgrade_set_snooze() { snooze KOX_UPGRADE_NOTIFY_SKIP_UNTIL "$1"; rm -f "$KOX_VER_NOTIFIED_FILE" 2>/dev/null || true; }

lists_disable_notify()   { conf_set KOX_LIST_NOTIFY no; }
upgrade_disable_notify() { conf_set KOX_UPGRADE_NOTIFY no; }
lists_enable_notify()    { conf_set KOX_LIST_NOTIFY yes; conf_set KOX_LIST_NOTIFY_SKIP_UNTIL 0; }
upgrade_enable_notify()  { conf_set KOX_UPGRADE_NOTIFY yes; conf_set KOX_UPGRADE_NOTIFY_SKIP_UNTIL 0; }

# ── KOX version update check ──────────────────────────────────────────────────

check_kox_update() {
  NOW=$(date +%s 2>/dev/null || echo 0)
  LAST=$(cat "$KOX_LASTCHECK_FILE" 2>/dev/null || echo 0)
  [ $((NOW - LAST)) -lt "$CHECK_INTERVAL" ] && return 0
  printf '%s' "$NOW" > "$KOX_LASTCHECK_FILE"

  [ -z "$ADMIN_ID" ] && return 0
  upgrade_notify_allowed || return 0

  _ver_tmp="/tmp/kox-bot-verchk.$$"
  REMOTE_VER=""
  if kox_fetch_repo_meta "VERSION" "$_ver_tmp" 12; then
    REMOTE_VER=$(tr -d '[:space:]' < "$_ver_tmp")
  fi
  rm -f "$_ver_tmp"
  [ -z "$REMOTE_VER" ] && return 0
  printf '%s' "$REMOTE_VER" | grep -qE '^[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]{2,6}$' || return 0

  LOCAL_VER="$KOX_VERSION"
  CUR_INT=$(printf '%s' "$LOCAL_VER" | tr -d '.'); REM_INT=$(printf '%s' "$REMOTE_VER" | tr -d '.')
  [ "$REM_INT" -le "$CUR_INT" ] 2>/dev/null && return 0

  # Only notify once per remote version — prevents re-sending every 6 hours
  # while an update is pending.  Cleared by upgrade_set_snooze() so the
  # reminder fires once after each snooze period expires.
  LAST_NOTIFIED=$(cat "$KOX_VER_NOTIFIED_FILE" 2>/dev/null | tr -d '[:space:]')
  [ "$LAST_NOTIFIED" = "$REMOTE_VER" ] && return 0

  # Fetch changelog: все версии между текущей и удалённой
  _cl_tmp="/tmp/kox-bot-cl.$$"
  CHANGELOG=""
  if kox_fetch_repo_meta "CHANGELOG.md" "$_cl_tmp" 12; then
    CHANGELOG=$(kox_changelog_between "$LOCAL_VER" "$REMOTE_VER" "$_cl_tmp" 40)
    [ -z "$CHANGELOG" ] && CHANGELOG=$(awk "/^## ${REMOTE_VER}/{found=1;next} found && /^## /{exit} found{print}" "$_cl_tmp" 2>/dev/null)
    CHANGELOG=$(printf '%s\n' "$CHANGELOG" | grep -v '^[[:space:]]*$' | head -12)
  fi
  rm -f "$_cl_tmp"

  # Auto-upgrade if enabled
  [ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null
  if [ "${KOX_AUTO_UPGRADE:-no}" = "yes" ]; then
    log "Auto-upgrading KOX to v${REMOTE_VER}..."
    rich_notice "$ADMIN_ID" "Обновляю KOX" \
      "<p>Ставлю <b>v${REMOTE_VER}</b> вместо v${KOX_VERSION}. Бот перезапустится через несколько секунд.</p>"
    sleep 2
    kox_guard_end
    /opt/bin/kox upgrade --force >/dev/null 2>&1 &
    return 0
  fi

  BODY="<table>
<tr><td>Сейчас</td><td>v${KOX_VERSION}</td></tr>
<tr><td>Новая</td><td><b>v${REMOTE_VER}</b></td></tr>
</table>"
  [ -n "$CHANGELOG" ] && BODY="${BODY}
$(changelog_html "$CHANGELOG")"

  rich_notice "$ADMIN_ID" "Доступно обновление KOX" "$BODY" \
    "$(row "$(btn kox_do_upgrade Обновить success)")
$(row "$(btn kox_snooze_upgrade_1 Завтра)" "$(btn kox_snooze_upgrade_30 'Через месяц')")
$(row "$(btn kox_upgrade_notify_off 'Не напоминать')")"
  printf '%s' "$REMOTE_VER" > "$KOX_VER_NOTIFIED_FILE"
  log "KOX upgrade notification sent for v${REMOTE_VER}"
}

# Изменения из CHANGELOG.md абзацами: версия, заголовок раздела, пункты.
changelog_html() {
  printf '%s\n' "$1" | _esc_stdin | sed 's/`\([^`]*\)`/<code>\1<\/code>/g' | awk '
    /^## /  { printf "<p><b>v%s</b></p>\n", $2; next }
    /^### / { sub(/^### */, ""); printf "<p><b>%s</b></p>\n", $0; next }
    /^[ \t]*$/ { next }
    { sub(/^[ \t]*-[ \t]*/, "• "); printf "<p>%s</p>\n", $0 }'
}

# Строки «  • <b>категория</b>: +домены» абзацами.
lines_html() { printf '%s\n' "$1" | sed 's/^[ \t]*//; /^$/d; s/.*/<p>&<\/p>/'; }

_lists_compute_diff() {
  # Compare loaded categories: find added AND removed domains
  # Outputs lines prefixed with ADD: or REM:
  LOADED=$(cat "${KOX_LISTS_DIR}/kox-lists-loaded.conf" 2>/dev/null || echo "")
  [ -z "$LOADED" ] && return 0
  printf '%s\n' "$LOADED" | while IFS= read -r S; do
    [ -z "$S" ] && continue
    LOCAL_FILE="${KOX_LISTS_DIR}/${S}.txt"
    NEW_FILE="/tmp/kox-newlist-${S}.txt"
    # Fetch remote file if not already fetched
    [ -f "$NEW_FILE" ] || kox_fetch_list_rel "${S}.txt" "$NEW_FILE" 10 || continue
    [ -f "$LOCAL_FILE" ] || continue

    # Find added: in new but not in old
    while IFS= read -r LINE; do
      case "$LINE" in '#'*|'') continue ;; esac
      grep -qxF "$LINE" "$LOCAL_FILE" 2>/dev/null || printf 'ADD:%s:%s\n' "$S" "$LINE"
    done < "$NEW_FILE"

    # Find removed: in old but not in new
    while IFS= read -r LINE; do
      case "$LINE" in '#'*|'') continue ;; esac
      grep -qxF "$LINE" "$NEW_FILE" 2>/dev/null || printf 'REM:%s:%s\n' "$S" "$LINE"
    done < "$LOCAL_FILE"
  done
}

check_lists_update() {
  NOW=$(date +%s 2>/dev/null || echo 0)
  LAST=$(cat "$LISTS_LASTCHECK_FILE" 2>/dev/null || echo 0)
  [ $((NOW - LAST)) -lt "$CHECK_INTERVAL" ] && return 0
  printf '%s' "$NOW" > "$LISTS_LASTCHECK_FILE"

  [ -z "$ADMIN_ID" ] && return 0

  LOCAL_VER=$(cat "${KOX_LISTS_DIR}/LISTS_VERSION" 2>/dev/null | tr -d '[:space:]')
  REMOTE_VER=$(kox_fetch_list_text "LISTS_VERSION" 10 2>/dev/null | tr -d '[:space:]')
  [ -z "$REMOTE_VER" ] && return 0
  printf '%s' "$REMOTE_VER" | grep -qE '^[0-9]' || return 0

  CUR_INT=$(printf '%s' "${LOCAL_VER:-0}" | tr -d '.'); REM_INT=$(printf '%s' "$REMOTE_VER" | tr -d '.')
  [ "$REM_INT" -le "${CUR_INT:-0}" ] 2>/dev/null && return 0

  # Load conf to check auto-update setting
  [ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null

  # Compute diff once (fetches remote files into /tmp/kox-newlist-*.txt)
  LOADED=$(cat "${KOX_LISTS_DIR}/kox-lists-loaded.conf" 2>/dev/null || echo "")
  DIFF_ALL=$(_lists_compute_diff)
  NEW_DOMAINS=$(printf '%s\n' "$DIFF_ALL" | grep '^ADD:' | \
    awk -F: '{cat=$2; dom=$3; a[cat]=a[cat]""dom", "} END{for(c in a){s=a[c]; sub(/, $/,"",s); printf "  • <b>%s</b>: +%s\n",c,s}}')
  REM_DOMAINS=$(printf '%s\n' "$DIFF_ALL" | grep '^REM:' | \
    awk -F: '{cat=$2; dom=$3; a[cat]=a[cat]""dom", "} END{for(c in a){s=a[c]; sub(/, $/,"",s); printf "  • <b>%s</b>: -%s\n",c,s}}')

  # Auto-update if enabled
  if [ "${KOX_AUTO_LIST_UPDATE:-no}" = "yes" ]; then
    log "Auto-updating lists to v${REMOTE_VER}..."
    mkdir -p "$KOX_LISTS_DIR"
    kox_fetch_list_rel "categories.json" "${KOX_LISTS_DIR}/categories.json" 10
    if [ -n "$LOADED" ]; then
      printf '%s\n' "$LOADED" | while IFS= read -r S; do
        [ -z "$S" ] && continue
        [ -f "/tmp/kox-newlist-${S}.txt" ] && cp "/tmp/kox-newlist-${S}.txt" "${KOX_LISTS_DIR}/${S}.txt"
      done
    fi
    printf '%s\n' "$REMOTE_VER" > "${KOX_LISTS_DIR}/LISTS_VERSION"
    BODY="<p>Версия <b>v${REMOTE_VER}</b>.</p>"
    [ -n "$NEW_DOMAINS" ] && BODY="${BODY}
<p><b>Добавлено</b></p>
$(lines_html "$NEW_DOMAINS")"
    [ -n "$REM_DOMAINS" ] && BODY="${BODY}
<p><b>Удалено</b></p>
$(lines_html "$REM_DOMAINS")"
    rich_notice "$ADMIN_ID" "Списки доменов обновлены" "${BODY}
<p>Применить изменения в Xray?</p>" "$(row "$(btn lists_apply_xray Применить success)")"
    return 0
  fi

  lists_notify_allowed || return 0

  BODY="<table>
<tr><td>Сейчас</td><td>$(_rich_esc "${LOCAL_VER:-нет}")</td></tr>
<tr><td>Новая</td><td><b>v${REMOTE_VER}</b></td></tr>
</table>"
  if [ -n "$NEW_DOMAINS" ] || [ -n "$REM_DOMAINS" ]; then
    [ -n "$NEW_DOMAINS" ] && BODY="${BODY}
<p><b>Добавятся</b></p>
$(lines_html "$NEW_DOMAINS")"
    [ -n "$REM_DOMAINS" ] && BODY="${BODY}
<p><b>Уберутся</b></p>
$(lines_html "$REM_DOMAINS")"
  elif [ -n "$LOADED" ]; then
    BODY="${BODY}
<p>Ваши категории: $(_rich_esc "$(printf '%s' "$LOADED" | tr '\n' ' ')")</p>"
  fi

  rich_notice "$ADMIN_ID" "Обновление списков доменов" "$BODY" \
    "$(row "$(btn lists_do_update Применить success)")
$(row "$(btn lists_snooze_1 Завтра)" "$(btn lists_snooze_30 'Через месяц')")
$(row "$(btn lists_disable_notify 'Не напоминать')")"
  log "Lists update notification sent for v${REMOTE_VER} (add=${NEW_DOMAINS:+yes} rem=${REM_DOMAINS:+yes})"
}

h_lists_update() {
  local CHAT="$1" REMOTE_VER LOADED UPDATE_OUT
  progress_page "$CHAT" "Списки доменов" "<p>Проверяю и загружаю обновления списков…</p>"
  REMOTE_VER=$(kox_fetch_list_text "LISTS_VERSION" 10 2>/dev/null | tr -d '[:space:]')
  if ! printf '%s' "$REMOTE_VER" | grep -qE '^[0-9][0-9.]*$'; then
    note_set "Нет связи с сервером списков"
    h_list_cats "$CHAT"
    return
  fi

  mkdir -p "$KOX_LISTS_DIR"
  kox_fetch_list_rel "categories.json" "${KOX_LISTS_DIR}/categories.json" 10

  LOADED=$(cat "${KOX_LISTS_DIR}/kox-lists-loaded.conf" 2>/dev/null || echo "")
  if [ -z "$LOADED" ]; then
    printf '%s\n' "$REMOTE_VER" > "${KOX_LISTS_DIR}/LISTS_VERSION"
    note_set "Индекс категорий обновлён до v${REMOTE_VER}. Загруженных категорий пока нет"
    h_list_cats "$CHAT"
    return
  fi

  # Apply update: use kox list-update for proper add/remove
  /opt/bin/kox list-update >/tmp/kox-list-update-out 2>&1
  printf '%s\n' "$REMOTE_VER" > "${KOX_LISTS_DIR}/LISTS_VERSION"
  UPDATE_OUT=$(sed 's/\x1b\[[0-9;]*m//g' /tmp/kox-list-update-out 2>/dev/null | \
    grep -E '✓|✗|Обновлено|Xray' | head -10)

  update_page "$CHAT" domains "Списки обновлены" "<p>Версия <b>v${REMOTE_VER}</b>, изменения применены к Xray.</p>
$(pre_html "${UPDATE_OUT:-без изменений}")" "$(back_row listcats)"
}

h_kox_do_upgrade() {
  local CHAT="$1" UPGRADE_LOCK="/tmp/kox-upgrading" _ver_tmp REMOTE_VER CUR_INT REM_INT UPGRADE_RC
  cb_toast "Проверяю версию…"

  # Prevent double-upgrade via lock file
  if [ -f "$UPGRADE_LOCK" ]; then
    note_set "Обновление уже идёт, бот скоро перезапустится"
    h_settings "$CHAT"
    return
  fi

  send_typing "$CHAT"
  _ver_tmp="/tmp/kox-bot-ver.$$"
  REMOTE_VER=""
  if kox_fetch_repo_meta "VERSION" "$_ver_tmp" 12; then
    REMOTE_VER=$(tr -d '[:space:]' < "$_ver_tmp")
  fi
  rm -f "$_ver_tmp"
  if ! printf '%s' "$REMOTE_VER" | grep -qE '^[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]{2,6}$'; then
    note_set "Нет связи с GitHub и зеркалом KOX"
    h_settings "$CHAT"
    return
  fi

  # CRITICAL: check if already up to date BEFORE doing anything
  # This handles replayed callbacks after bot restart
  CUR_INT=$(printf '%s' "$KOX_VERSION" | tr -d '.')
  REM_INT=$(printf '%s' "$REMOTE_VER" | tr -d '.')
  if [ "$REM_INT" -le "$CUR_INT" ] 2>/dev/null; then
    note_set "Установлена последняя версия v${KOX_VERSION}"
    h_settings "$CHAT"
    return
  fi

  printf '%s' "$$" > "$UPGRADE_LOCK"
  progress_page "$CHAT" "Обновление KOX" "<p>v${KOX_VERSION} → <b>v${REMOTE_VER}</b></p>
<p>Загружаю файлы. Бот перезапустится сам и покажет пульт.</p>"
  printf '%s' "$CHAT" > "$UPGRADE_PANEL_FILE"

  # Save current offset BEFORE triggering restart so callback isn't replayed
  printf '%s' "$((UPDATE_ID+1))" > "$OFFSET_FILE"

  # Run upgrade and redirect to log
  kox_guard_end
  /opt/bin/kox upgrade --force >> /opt/var/log/kox-bot.log 2>&1
  UPGRADE_RC=$?
  # Успешный kox upgrade убивает этот процесс и запускает новый бот.
  # Дошли сюда — обновление остановилось раньше перезапуска.
  sleep 12
  rm -f "$UPGRADE_LOCK" "$UPGRADE_PANEL_FILE"
  if [ "$UPGRADE_RC" -ne 0 ]; then
    update_page "$CHAT" more "Обновление не удалось" "<p>Осталась версия v${KOX_VERSION}.</p>
<p>Журнал: <code>tail -50 /opt/var/log/kox-bot.log</code>. Или по SSH: <code>kox upgrade</code>.</p>" "$(back_row settings)"
  fi
}

h_settings() {
  local CHAT="$1" U L NU NL
  [ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null
  [ "${KOX_AUTO_UPGRADE:-no}" = "yes" ] && U="вкл" || U="выкл"
  [ "${KOX_AUTO_LIST_UPDATE:-no}" = "yes" ] && L="вкл" || L="выкл"
  [ "${KOX_UPGRADE_NOTIFY:-yes}" = "yes" ] && NU="вкл" || NU="выкл"
  [ "${KOX_LIST_NOTIFY:-yes}" = "yes" ] && NL="вкл" || NL="выкл"
  update_page "$CHAT" more "Настройки" "<p>KOX Shield <b>v${KOX_VERSION}</b>. Нажмите на пункт, чтобы переключить.</p>" \
    "$(row "$(btn toggle_auto_upg "Автообновление KOX: ${U}")")
$(row "$(btn toggle_auto_lst "Автообновление списков: ${L}")")
$(row "$(btn toggle_notify_upg "Уведомления об обновлениях: ${NU}")")
$(row "$(btn toggle_notify_lst "Уведомления о списках: ${NL}")")
$(row "$(btn kox_do_upgrade 'Проверить обновление' primary)")
$(back_row more_menu)"
}

h_backup_menu() {
  local CHAT="$1" N LAST
  N=$(ls /opt/etc/xray/backups/config_*.json 2>/dev/null | wc -l | tr -d ' ')
  LAST=$(ls -t /opt/etc/xray/backups/config_*.json 2>/dev/null | head -1 | \
    sed 's/.*config_//; s/\.json$//; s/^\(....\)\(..\)\(..\)_\(..\)\(..\).*/\3.\2.\1 \4:\5/')
  update_page "$CHAT" more "Бэкапы" "<table>
<tr><td>Копий</td><td>${N:-0}</td></tr>
<tr><td>Последняя</td><td>$(_rich_esc "${LAST:-—}")</td></tr>
</table>
<p>Копия config.json перед экспериментами. Лежат в <code>/opt/etc/xray/backups</code>.</p>" \
    "$(row "$(btn do_backup Создать primary)" "$(btn restore_list Восстановить)")
$(back_row more_menu)"
}

# ── VPN Failover Settings ──────────────────────────────────────────────
h_failover_settings() {
  local CHAT="$1" FMIN FLABEL RET CLR=""
  [ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null
  FMIN="${KOX_FAILOVER_MINUTES:-10}"
  case "$FMIN" in
    0|999) FLABEL="выкл" ;;
    *) FLABEL="${FMIN} мин" ;;
  esac
  [ "${KOX_AUTO_RETURN:-yes}" = "yes" ] && RET="вкл" || RET="выкл"
  [ -n "${KOX_BACKUP_HOST:-}" ] && CLR=$(btn clear_backup 'Сбросить резервный' danger)

  update_page "$CHAT" servers "Failover" "<table>
<tr><td>Сейчас</td><td>$(_rich_esc "$(bot_current_server_label)")</td></tr>
<tr><td>Основной</td><td>$(_rich_esc "${KOX_PREFERRED_REMARK:-не задан}")</td></tr>
<tr><td>Резервный</td><td>$(_rich_esc "${KOX_BACKUP_REMARK:-не задан}")</td></tr>
<tr><td>Задержка</td><td>${FLABEL}</td></tr>
<tr><td>Автовозврат</td><td>${RET}</td></tr>
</table>
<p>Если связи нет дольше задержки, KOX переходит на резервный сервер. Автовозврат вернёт основной, когда он снова заработает.</p>" \
    "$(row "$(btn pref_pick_list Основной)" "$(btn backup_pick_list Резервный)")
$(row "$(btn failover_time_menu "Задержка: ${FLABEL}")" "$(btn toggle_auto_return "Автовозврат: ${RET}")")
$(row "$(btn confirm_switch_auto 'Проверить сейчас')" "$CLR")
$(back_row servers_menu)"
}

h_failover_pick_list() {
  local CHAT="$1" MODE="$2" TMP CB_PREFIX TITLE DESC MARK_SEL SUB_URL RAW DECODED ROWS=""
  [ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null
  case "$MODE" in
    backup)
      TMP="/tmp/kox-backup-servers.txt"
      CB_PREFIX="set_backup_"
      TITLE="Резервный сервер"
      DESC="На него KOX переключится первым, если основной не отвечает."
      MARK_SEL="${KOX_BACKUP_HOST:-}"
      ;;
    *)
      TMP="/tmp/kox-pref-servers.txt"
      CB_PREFIX="set_pref_"
      TITLE="Основной сервер"
      DESC="На него KOX возвращается, когда связь восстановится."
      MARK_SEL="${KOX_PREFERRED_HOST:-}"
      MODE="pref"
      ;;
  esac

  SUB_URL="${KOX_SUB_URL:-}"
  if [ -z "$SUB_URL" ]; then
    note_set "Подписка не задана: отправьте /sub и ссылку"
    h_failover_settings "$CHAT"
    return
  fi
  progress_page "$CHAT" "$TITLE" "<p>Загружаю список серверов…</p>"

  RAW=$(tg_curl -fsSL --max-time 15 "$SUB_URL" 2>/dev/null)
  if [ -z "$RAW" ]; then
    note_set "Не удалось скачать подписку"
    h_failover_settings "$CHAT"
    return
  fi
  DECODED=$(printf '%s' "$RAW" | base64 -d 2>/dev/null || printf '%s' "$RAW")

  printf '' > "$TMP"
  local IDX=0
  printf '%s\n' "$DECODED" | grep -E "$KOX_URI_GREP" | while IFS= read -r VLINE; do
    local HOST PORT ENC_REMARK
    HOST=$(uri_host "$VLINE")
    PORT=$(uri_port "$VLINE"); [ -z "$PORT" ] && PORT=443
    ENC_REMARK=$(printf '%s' "$VLINE" | sed 's/.*#//')
    printf '%s\t%s\t%s\t%s\n' "$IDX" "$HOST" "$PORT" "$ENC_REMARK" >> "$TMP"
    IDX=$((IDX+1))
  done

  if [ ! -s "$TMP" ]; then
    note_set "В подписке нет серверов"
    h_failover_settings "$CHAT"
    return
  fi

  while IFS='	' read -r IDX HOST PORT ENC_REMARK; do
    local REMARK ST=""
    REMARK=$(urldecode "$ENC_REMARK")
    [ -z "$REMARK" ] && REMARK="$HOST"
    [ "$HOST" = "$MARK_SEL" ] && ST=success
    ROWS="${ROWS}$(row "$(btn "${CB_PREFIX}${IDX}" "$REMARK" "$ST")")
"
  done < "$TMP"

  update_page "$CHAT" servers "$TITLE" "<p>${DESC} Зелёный — выбран сейчас.</p>" \
    "${ROWS}$(back_row failover_settings)"
}

h_set_failover_server() {
  local CHAT="$1" IDX="$2" MODE="$3"
  local TMP KEY_HOST KEY_PORT KEY_REMARK WHAT SRV_LINE HOST PORT ENC_REMARK REMARK
  case "$MODE" in
    backup)
      TMP="/tmp/kox-backup-servers.txt"
      KEY_HOST="KOX_BACKUP_HOST"; KEY_PORT="KOX_BACKUP_PORT"; KEY_REMARK="KOX_BACKUP_REMARK"
      WHAT="Резервный"
      ;;
    *)
      TMP="/tmp/kox-pref-servers.txt"
      KEY_HOST="KOX_PREFERRED_HOST"; KEY_PORT="KOX_PREFERRED_PORT"; KEY_REMARK="KOX_PREFERRED_REMARK"
      WHAT="Основной"
      MODE="pref"
      ;;
  esac

  [ ! -f "$TMP" ] && { h_failover_pick_list "$CHAT" "$MODE"; return; }
  SRV_LINE=$(grep "^${IDX}	" "$TMP" | head -1)
  if [ -z "$SRV_LINE" ]; then
    note_set "Сервер не найден, откройте список заново"
    h_failover_settings "$CHAT"
    return
  fi
  HOST=$(printf '%s' "$SRV_LINE" | cut -f2)
  PORT=$(printf '%s' "$SRV_LINE" | cut -f3)
  ENC_REMARK=$(printf '%s' "$SRV_LINE" | cut -f4)
  REMARK=$(urldecode "$ENC_REMARK")
  [ -z "$REMARK" ] && REMARK="$HOST"

  [ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null
  if [ "$MODE" = "backup" ] && [ -n "${KOX_PREFERRED_HOST:-}" ] && [ "$HOST" = "$KOX_PREFERRED_HOST" ]; then
    note_set "Резервный не может совпадать с основным"
    h_failover_settings "$CHAT"
    return
  fi
  if [ "$MODE" = "pref" ] && [ -n "${KOX_BACKUP_HOST:-}" ] && [ "$HOST" = "$KOX_BACKUP_HOST" ]; then
    note_set "Основной не может совпадать с резервным"
    h_failover_settings "$CHAT"
    return
  fi

  conf_set "$KEY_HOST"   "$HOST"
  conf_set "$KEY_PORT"   "${PORT:-443}"
  conf_set "$KEY_REMARK" "$REMARK"
  rm -f "$TMP"
  note_set "${WHAT} сервер: ${REMARK}"
  h_failover_settings "$CHAT"
}

h_clear_backup() {
  local CHAT="$1"
  conf_set KOX_BACKUP_HOST ""
  conf_set KOX_BACKUP_PORT ""
  conf_set KOX_BACKUP_REMARK ""
  cb_toast "Резервный сброшен"
  note_set "Резервный сервер сброшен"
  h_failover_settings "$CHAT"
}

h_failover_time_menu() {
  local CHAT="$1" CUR R="" ROWS="" n=0 m st
  [ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null
  CUR="${KOX_FAILOVER_MINUTES:-10}"
  for m in 1 2 3 5 10 15 20 30 60; do
    st=""
    [ "$m" = "$CUR" ] && st=primary
    R="${R}$(btn "set_ft_${m}" "${m} мин" "$st")"
    n=$((n+1))
    if [ "$n" -eq 3 ]; then
      ROWS="${ROWS}$(row "$R")
"
      R=""; n=0
    fi
  done
  update_page "$CHAT" servers "Задержка failover" "<p>Сколько минут ждать без связи, прежде чем перейти на резервный сервер.</p>
<p><i>Рекомендуем 5–10 минут: при 1–2 бывают ложные срабатывания.</i></p>" \
    "${ROWS}$(back_row failover_settings)"
}

h_set_failover_time() {
  local CHAT="$1" MINS="$2"
  case "$MINS" in ''|*[!0-9]*) h_failover_settings "$CHAT"; return ;; esac
  conf_set KOX_FAILOVER_MINUTES "$MINS"
  cb_toast "Задержка: ${MINS} мин"
  note_set "Задержка failover: ${MINS} мин"
  h_failover_settings "$CHAT"
}

h_toggle_auto_return() {
  local CHAT="$1"
  [ -f "$KOXCONF" ] && kox_conf_load "$KOXCONF" 2>/dev/null
  if [ "${KOX_AUTO_RETURN:-yes}" = "yes" ]; then
    conf_set KOX_AUTO_RETURN "no"
    cb_toast "Автовозврат выключен"
  else
    conf_set KOX_AUTO_RETURN "yes"
    cb_toast "Автовозврат включён"
  fi
  h_failover_settings "$CHAT"
}

h_clean_legacy() {
  local CHAT="$1"
  cb_toast "Проверяю роутер…"
  send_typing "$CHAT"

  # Run detection
  FOUND_KVAS=false;   [ -f /opt/etc/init.d/S96kvas ] || [ -f /opt/bin/kvas ] || [ -d /opt/apps/kvas ] && FOUND_KVAS=true
  FOUND_SS=false
  { [ -f /opt/etc/init.d/S22shadowsocks ] || pgrep -x ss-redir >/dev/null 2>&1; } && FOUND_SS=true
  FOUND_HABR=false
  { [ -f /opt/etc/ndm/netfilter.d/100-redirect.sh ] || [ -f /opt/etc/unblock.txt ] \
    || ipset list unblock >/dev/null 2>&1 \
    || iptables-save 2>/dev/null | grep -qE 'match-set unblock|:1082'; } && FOUND_HABR=true
  FOUND_SB=false;     { [ -f /opt/sbin/sing-box ] && pgrep -x sing-box >/dev/null 2>&1; } && FOUND_SB=true
  FOUND_IPT=false;    iptables-save 2>/dev/null | grep -qE 'match-set unblock|:108[02]|:1181' && FOUND_IPT=true

  SOCKS_IFACES=""
  if command -v ndmc >/dev/null 2>&1; then
    SOCKS_IFACES=$(ndmc -c 'show interface' 2>/dev/null | awk '
      /^Interface, name =/ { iface=$4; gsub(/"/, "", iface) }
      /type: Socks/         { print iface }
    ')
  fi

  REPORT=""
  $FOUND_KVAS && REPORT="${REPORT}<p>• Kvass (KVAS)</p>"
  $FOUND_SS   && REPORT="${REPORT}<p>• Shadowsocks (ss-redir)</p>"
  $FOUND_HABR && REPORT="${REPORT}<p>• Shadowsocks по инструкции с Хабра: ipset, порт 1082, DNS DNAT</p>"
  $FOUND_SB   && REPORT="${REPORT}<p>• sing-box</p>"
  $FOUND_IPT  && REPORT="${REPORT}<p>• Старые правила iptables (unblock, 1082)</p>"
  [ -n "$SOCKS_IFACES" ] && REPORT="${REPORT}<p>• SOCKS-интерфейсы Keenetic: $(_rich_esc "$(printf '%s' "$SOCKS_IFACES" | tr '\n' ' ')")</p>"

  if [ -z "$REPORT" ]; then
    note_set "Старых VPN-решений не найдено, роутер чистый"
    h_diag "$CHAT"
    return
  fi

  update_page "$CHAT" more "Старые VPN" "<p>На роутере нашлось:</p>
${REPORT}
<p>Удалить всё найденное и очистить правила?</p>" \
    "$(row "$(btn clean_legacy_confirm 'Удалить всё' danger)" "$(btn diag Отмена)")"
}

h_clean_legacy_confirm() {
  local CHAT="$1" OUT
  cb_toast "Удаляю…"
  progress_page "$CHAT" "Очистка" "<p>Удаляю старые VPN-решения и их правила…</p>"
  OUT=$(/opt/bin/kox clean-legacy --force 2>&1 | tail -10)
  update_page "$CHAT" more "Очистка завершена" "$(pre_html "$OUT")
<p>Рекомендуется перезагрузить роутер.</p>" "$(back_row diag)"
}

h_list_cats() {
  local CHAT="$1" CATS_FILE LOADED CATS_TEXT
  send_typing "$CHAT"
  CATS_FILE="${KOX_LISTS_DIR}/categories.json"
  if [ ! -f "$CATS_FILE" ]; then
    mkdir -p "$KOX_LISTS_DIR"
    kox_fetch_list_rel "categories.json" "$CATS_FILE" 10
  fi
  if [ ! -f "$CATS_FILE" ]; then
    note_set "Не удалось загрузить список категорий"
    h_domains_menu "$CHAT"
    return
  fi

  LOADED=$(cat "${KOX_LISTS_DIR}/kox-lists-loaded.conf" 2>/dev/null || echo "")
  CATS_TEXT=$(jq -r '.categories[] | "\(.emoji) \(.name) (\(.total)) — \(.slug)"' "$CATS_FILE" 2>/dev/null | \
    while IFS= read -r LINE; do
      SLUG=$(printf '%s' "$LINE" | awk -F' — ' '{print $NF}')
      if printf '%s' "$LOADED" | grep -qx "$SLUG"; then
        printf '✓ %s\n' "$LINE"
      else
        printf '  %s\n' "$LINE"
      fi
    done)

  update_page "$CHAT" domains "Категории" "<p>Галочка — категория уже на роутере.</p>
$(pre_html "$CATS_TEXT")" \
    "$(row "$(btn list_load_all 'Загрузить все' success)" "$(btn listupdate 'Обновить списки')")
$(back_row domains_menu)"
}

h_list_load_all() {
  local CHAT="$1" OUT
  cb_toast "Загружаю списки…"
  progress_page "$CHAT" "Категории" "<p>Загружаю все категории. Это 1–2 минуты.</p>"
  OUT=$(/opt/bin/kox list-load all 2>&1 | tail -12)
  update_page "$CHAT" domains "Списки загружены" "$(pre_html "$OUT")" "$(back_row listcats)"
}

# ── Main polling loop ─────────────────────────────────────────────────────────
# Register bot commands on start (shows "/" menu in Telegram)
setup_commands

# После kox upgrade старый бот убит вместе с замком обновления. Пульт показывает новый бот.
rm -f /tmp/kox-upgrading
if [ -s "$UPGRADE_PANEL_FILE" ]; then
  _up_chat=$(cat "$UPGRADE_PANEL_FILE")
  rm -f "$UPGRADE_PANEL_FILE"
  _wait=0
  while [ -e /opt/var/lib/kox-update/pending ] && [ "$_wait" -lt 20 ]; do
    sleep 1; _wait=$((_wait + 1))
  done
  if [ -e /opt/var/lib/kox-update/pending ]; then
    note_set "Обновление не подтверждено. Проверьте состояние KOX"
  else
    note_set "Активная версия KOX v${KOX_VERSION}"
  fi
  h_home "$_up_chat"
fi

OFFSET=0
[ -f "$OFFSET_FILE" ] && OFFSET=$(cat "$OFFSET_FILE" 2>/dev/null || echo 0)

while true; do
  # Reload config each cycle
  ADMIN_ID=""
  if [ -f "$KOXCONF" ]; then
    KOX_ADMIN_ID=""
    kox_conf_load "$KOXCONF" 2>/dev/null
    ADMIN_ID="${KOX_ADMIN_ID:-}"
    [ -n "$KOX_BOT_TOKEN" ] && API="https://api.telegram.org/bot${KOX_BOT_TOKEN}"
  fi

  RESPONSE=$(tg_curl -m 35 \
    "${API}/getUpdates?offset=${OFFSET}&timeout=30&allowed_updates=%5B%22message%22%2C%22callback_query%22%5D")

  # Check for KOX Shield and list updates (throttled internally)
  if kox_guard_begin; then
    check_kox_update
    check_lists_update
    kox_guard_end
  fi

  [ -z "$RESPONSE" ] && sleep 5 && continue

  if ! echo "$RESPONSE" | jq -e '.ok == true' >/dev/null 2>&1; then
    log "API error: $(echo "$RESPONSE" | jq -r '.description // "?"' 2>/dev/null)"
    sleep 15; continue
  fi

  COUNT=$(echo "$RESPONSE" | jq '.result | length' 2>/dev/null || echo 0)
  [ "$COUNT" = "0" ] && continue

  i=0
  while [ "$i" -lt "$COUNT" ]; do
    if ! kox_guard_begin; then sleep 1; break; fi
    UPDATE=$(echo "$RESPONSE" | jq ".result[$i]" 2>/dev/null)
    UPDATE_ID=$(echo "$UPDATE" | jq -r '.update_id')

    IS_CB=0; CB_ID=""; CB_DONE=0; MSG_ID=""; USER_MSG_ID=""
    if echo "$UPDATE" | jq -e '.callback_query' >/dev/null 2>&1; then
      CB_ID=$(echo "$UPDATE"   | jq -r '.callback_query.id')
      FROM_ID=$(echo "$UPDATE" | jq -r '.callback_query.from.id')
      CHAT_ID=$(echo "$UPDATE" | jq -r '.callback_query.message.chat.id')
      MSG_ID=$(echo "$UPDATE"  | jq -r '.callback_query.message.message_id // ""')
      TEXT=$(echo "$UPDATE"    | jq -r '.callback_query.data // ""')
      IS_CB=1
    elif echo "$UPDATE" | jq -e '.message' >/dev/null 2>&1; then
      FROM_ID=$(echo "$UPDATE"    | jq -r '.message.from.id')
      CHAT_ID=$(echo "$UPDATE"    | jq -r '.message.chat.id')
      TEXT=$(echo "$UPDATE"       | jq -r '.message.text // ""')
      USER_MSG_ID=$(echo "$UPDATE"| jq -r '.message.message_id')
    else
      kox_guard_end; i=$((i+1)); OFFSET=$((UPDATE_ID+1)); printf '%s' "$OFFSET" > "$OFFSET_FILE"; continue
    fi

    CHAT_TYPE=$(printf '%s' "$UPDATE" | jq -r '.callback_query.message.chat.type // .message.chat.type // ""')
    if ! kox_private_chat "$FROM_ID" "$CHAT_ID" "$CHAT_TYPE"; then
      kox_guard_end; i=$((i+1)); OFFSET=$((UPDATE_ID+1)); printf '%s' "$OFFSET" > "$OFFSET_FILE"; continue
    fi
    log "Private update CB=$IS_CB"

    # ── No admin: respond to everyone with their ID ────────────────────
    if [ -z "$ADMIN_ID" ]; then
      [ "$IS_CB" = "1" ] && answer_cb "$CB_ID" "Сначала назначьте администратора"
      [ -n "$USER_MSG_ID" ] && delete_msg "$CHAT_ID" "$USER_MSG_ID"
      update_page "$CHAT_ID" none "KOX Shield не настроен" "<p>Ваш Telegram ID: <code>${FROM_ID}</code></p>
<p>Выполните на роутере:</p>
<pre>kox admin set ${FROM_ID}</pre>
<p>После этого бот будет отвечать только вам.</p>"
      kox_guard_end; i=$((i+1)); OFFSET=$((UPDATE_ID+1)); printf '%s' "$OFFSET" > "$OFFSET_FILE"; continue
    fi

    # ── Admin-only ────────────────────────────────────────────────────────
    if [ "$FROM_ID" != "$ADMIN_ID" ]; then
      log "Ignored non-admin $FROM_ID"
      [ "$IS_CB" = "1" ] && answer_cb "$CB_ID" ""
      kox_guard_end; i=$((i+1)); OFFSET=$((UPDATE_ID+1)); printf '%s' "$OFFSET" > "$OFFSET_FILE"; continue
    fi

    if [ "$IS_CB" = "1" ]; then
      # Сообщение, по которому нажали, становится пультом. Прежний пульт убирается.
      PREV_PANEL=$(panel_load)
      [ -n "$PREV_PANEL" ] && [ -n "$MSG_ID" ] && [ "$PREV_PANEL" != "$MSG_ID" ] && \
        delete_msg "$CHAT_ID" "$PREV_PANEL"
      [ -n "$MSG_ID" ] && panel_save "$MSG_ID"
      # Ушли с экрана ввода — бот больше не ждёт домен.
      case "$TEXT" in prompt_*) ;; *) rm -f "$WAIT_FILE" ;; esac
      # Нажатия с всплывающим текстом отвечают сами, остальным сразу убираем часики.
      case "$TEXT" in
        srv_already_active|kox_*|lists_snooze_*|lists_disable_notify|clear_backup|set_ft_*|toggle_*|clean_legacy*|list_load_all) ;;
        *) cb_toast "" ;;
      esac
    else
      [ -n "$USER_MSG_ID" ] && delete_msg "$CHAT_ID" "$USER_MSG_ID"

      # ── Wait for domain/IP input ────────────────────────────────────────
      if [ -f "$WAIT_FILE" ]; then
        WAIT_DATA=$(cat "$WAIT_FILE")
        WAIT_CMD=$(printf '%s' "$WAIT_DATA" | cut -d'|' -f1)
        WAIT_CHAT=$(printf '%s' "$WAIT_DATA" | cut -d'|' -f2)
        if [ "$CHAT_ID" = "$WAIT_CHAT" ] && [ -n "$TEXT" ] \
            && ! printf '%s' "$TEXT" | grep -q '^/'; then
          rm -f "$WAIT_FILE"
          TEXT=$(printf '%s' "$TEXT" | tr -d ' \t\r' | tr 'A-Z' 'a-z')
          case "$WAIT_CMD" in
            add)    h_add_domain   "$CHAT_ID" "$TEXT" ;;
            del)    h_del_domain   "$CHAT_ID" "$TEXT" ;;
            check)  h_check_domain "$CHAT_ID" "$TEXT" ;;
            add_ip) h_add_ip       "$CHAT_ID" "$TEXT" ;;
            del_ip) h_del_ip       "$CHAT_ID" "$TEXT" ;;
          esac
          kox_guard_end; i=$((i+1)); OFFSET=$((UPDATE_ID+1)); printf '%s' "$OFFSET" > "$OFFSET_FILE"; continue
        fi
        rm -f "$WAIT_FILE"
      fi

      # Команда текстом: пульт приходит новым сообщением внизу чата.
      panel_reset "$CHAT_ID"
    fi

    # ── Command dispatch ──────────────────────────────────────────────────
    CMD=$(printf '%s' "$TEXT" | awk '{print $1}' | sed 's/@.*//')
    ARG=$(printf '%s' "$TEXT" | sed 's/^[^ ]* *//')
    [ "$ARG" = "$TEXT" ] && ARG=""

    case "$CMD" in
      # Обзор
      /dns|dns|dns_test|dns_auto|dns_direct|dns_vpn|dns_restore|dns_cloudflare|dns_google|dns_quad9)
        if [ -x /opt/etc/kox-dns.sh ]; then
          case "$CMD" in dns|/dns) action=status ;; *) action=${CMD#dns_} ;; esac
          OUT=$(/opt/etc/kox-dns.sh "$action" 2>&1 | head -c 1000)
          update_page "$CHAT_ID" more "Защита DNS" "$(pre_html "$OUT")" \
            "$(row "$(btn dns_test Проверить)" "$(btn dns_auto Авто)")
$(row "$(btn dns_direct DoH)" "$(btn dns_vpn VPN)")
$(row "$(btn dns_cloudflare Cloudflare)" "$(btn dns_google Google)" "$(btn dns_quad9 Quad9)")
$(row "$(btn dns_restore 'Штатный DNS')" "$(btn more Назад)")"
        else
          update_page "$CHAT_ID" more "Защита DNS" "<p>Установите модуль командой kox dns install</p>" "$(back_row more)"
        fi ;;
      /start|/menu|menu|status) h_home "$CHAT_ID" ;;
      do_on|/on)         h_on      "$CHAT_ID" ;;
      confirm_off)
        confirm_page "$CHAT_ID" home "Выключить туннель?" \
          "Трафик пойдёт напрямую, сайты из списков перестанут открываться через VPN." \
          off Выключить danger menu ;;
      do_off|/off)       h_off     "$CHAT_ID" ;;
      confirm_restart)
        confirm_page "$CHAT_ID" home "Перезапустить VPN?" \
          "Xray и Hysteria перезапустятся, связь пропадёт на 2–3 секунды." \
          restart Перезапустить primary menu ;;
      do_restart|/restart) h_restart "$CHAT_ID" ;;

      # Серверы
      /server|/servers|server|servers_menu) h_servers_menu "$CHAT_ID" ;;
      switch_list)       h_switch_list  "$CHAT_ID" ;;
      srv_already_active) cb_toast "Вы уже на этом сервере" ;;
      switch_srv_*)      h_do_switch "$CHAT_ID" "${CMD#switch_srv_}" ;;
      do_update_sub)     h_update_sub "$CHAT_ID" ;;
      failover_settings) h_failover_settings "$CHAT_ID" ;;
      pref_pick_list)    h_failover_pick_list "$CHAT_ID" pref ;;
      backup_pick_list)  h_failover_pick_list "$CHAT_ID" backup ;;
      set_pref_*)        h_set_failover_server "$CHAT_ID" "${CMD#set_pref_}" pref ;;
      set_backup_*)      h_set_failover_server "$CHAT_ID" "${CMD#set_backup_}" backup ;;
      clear_backup)      h_clear_backup "$CHAT_ID" ;;
      failover_time_menu) h_failover_time_menu "$CHAT_ID" ;;
      set_ft_*)          h_set_failover_time "$CHAT_ID" "${CMD#set_ft_}" ;;
      toggle_auto_return) h_toggle_auto_return "$CHAT_ID" ;;
      confirm_switch_auto)
        confirm_page "$CHAT_ID" servers "Проверить failover?" \
          "KOX перейдёт на первый рабочий сервер из подписки, резервный проверяется первым." \
          switch_auto Проверить primary failover_settings ;;
      do_switch_auto)    h_switch_auto "$CHAT_ID" ;;
      /sub)
        if [ -n "$ARG" ]; then
          conf_set KOX_SUB_URL "$ARG"
          note_set "Ссылка подписки сохранена"
        else
          note_set "Отправьте /sub и ссылку на подписку"
        fi
        h_servers_menu "$CHAT_ID" ;;

      # Домены
      domains_menu)      h_domains_menu "$CHAT_ID" ;;
      list|/list)        h_list    "$CHAT_ID" ;;
      list_ip)           h_list_ip "$CHAT_ID" ;;
      prompt_add)
        prompt_page "$CHAT_ID" add "Добавить домен" \
          "Отправьте домен сообщением, например <code>example.com</code>. Он пойдёт через туннель." domains_menu ;;
      prompt_del)
        prompt_page "$CHAT_ID" del "Удалить домен" \
          "Отправьте домен, который убрать из туннеля." domains_menu ;;
      prompt_check)
        prompt_page "$CHAT_ID" check "Проверить домен" \
          "Отправьте домен — покажу, идёт он через туннель или напрямую." domains_menu ;;
      prompt_add_ip)
        prompt_page "$CHAT_ID" add_ip "Добавить IP" \
          "Отправьте IP или подсеть, например <code>1.2.3.0/24</code>." list_ip ;;
      prompt_del_ip)
        prompt_page "$CHAT_ID" del_ip "Удалить IP" \
          "Отправьте IP или подсеть, которую убрать из туннеля." list_ip ;;
      add|/add)
        if [ -n "$ARG" ]; then h_add_domain "$CHAT_ID" "$ARG"
        else prompt_page "$CHAT_ID" add "Добавить домен" "Отправьте домен сообщением, например <code>example.com</code>." domains_menu; fi ;;
      del|/del)
        if [ -n "$ARG" ]; then h_del_domain "$CHAT_ID" "$ARG"
        else prompt_page "$CHAT_ID" del "Удалить домен" "Отправьте домен, который убрать из туннеля." domains_menu; fi ;;
      check|/check)
        if [ -n "$ARG" ]; then h_check_domain "$CHAT_ID" "$ARG"
        else prompt_page "$CHAT_ID" check "Проверить домен" "Отправьте домен — покажу, идёт он через туннель или напрямую." domains_menu; fi ;;
      /listcats|listcats) h_list_cats "$CHAT_ID" ;;
      list_load_all|lists_load_all) h_list_load_all "$CHAT_ID" ;;
      /listupdate|listupdate|lists_do_update) h_lists_update "$CHAT_ID" ;;
      lists_apply_xray)
        /opt/bin/kox list-update >/dev/null 2>&1 &
        note_set "Применяю списки, Xray перезапустится через несколько секунд"
        h_domains_menu "$CHAT_ID" ;;
      lists_snooze_1)
        lists_set_snooze 1
        cb_toast "Напомним завтра"
        h_home "$CHAT_ID" ;;
      lists_snooze_30)
        lists_set_snooze 30
        cb_toast "Напомним через месяц"
        h_home "$CHAT_ID" ;;
      lists_disable_notify)
        lists_disable_notify
        cb_toast "Уведомления о списках выключены"
        note_set "Включить снова: Ещё → Настройки"
        h_home "$CHAT_ID" ;;
      /listnotify)
        case "$ARG" in
          on)  lists_enable_notify;  note_set "Уведомления о списках включены" ;;
          off) lists_disable_notify; note_set "Уведомления о списках выключены" ;;
          *)   note_set "Используйте /listnotify on или /listnotify off" ;;
        esac
        h_settings "$CHAT_ID" ;;

      # Ещё
      more_menu|tools_menu) h_more "$CHAT_ID" ;;
      doctor|/doctor)
        send_typing "$CHAT_ID"
        OUT=$(kox_doctor 2>/dev/null)
        update_page "$CHAT_ID" more "Проверка KOX" "$(pre_html "$OUT")" "$(back_row diag)" ;;
      diag|status_full|stats|/status|/stats) h_diag "$CHAT_ID" ;;
      log|/log)          h_log "$CHAT_ID" ;;
      watchdog_log)      h_watchdog_log "$CHAT_ID" ;;
      test_config)       h_test "$CHAT_ID" ;;
      do_fix_nat)        h_fix_nat "$CHAT_ID" ;;
      clean_legacy)      h_clean_legacy "$CHAT_ID" ;;
      clean_legacy_confirm) h_clean_legacy_confirm "$CHAT_ID" ;;
      confirm_clearlog)
        confirm_page "$CHAT_ID" more "Очистить журналы?" \
          "Будут обнулены xray-err.log, xray-acc.log и kox-bot.log." \
          clearlog Очистить danger diag ;;
      do_clearlog)       h_clearlog "$CHAT_ID" ;;
      backup_menu)       h_backup_menu "$CHAT_ID" ;;
      do_backup)         h_backup "$CHAT_ID" ;;
      restore_list)      h_restore_list "$CHAT_ID" ;;
      restore_*)         h_do_restore "$CHAT_ID" "${CMD#restore_}" ;;
      /settings|settings|settings_advanced) h_settings "$CHAT_ID" ;;
      toggle_auto_upg)
        if [ "$(conf_get KOX_AUTO_UPGRADE)" = "yes" ]; then
          conf_set KOX_AUTO_UPGRADE no;  cb_toast "Автообновление KOX выключено"
        else
          conf_set KOX_AUTO_UPGRADE yes; cb_toast "Автообновление KOX включено"
        fi
        h_settings "$CHAT_ID" ;;
      toggle_auto_lst)
        if [ "$(conf_get KOX_AUTO_LIST_UPDATE)" = "yes" ]; then
          conf_set KOX_AUTO_LIST_UPDATE no;  cb_toast "Автообновление списков выключено"
        else
          conf_set KOX_AUTO_LIST_UPDATE yes; cb_toast "Автообновление списков включено"
        fi
        h_settings "$CHAT_ID" ;;
      toggle_notify_upg)
        if [ "$(conf_get KOX_UPGRADE_NOTIFY)" = "no" ]; then
          upgrade_enable_notify;  cb_toast "Уведомления об обновлениях включены"
        else
          upgrade_disable_notify; cb_toast "Уведомления об обновлениях выключены"
        fi
        h_settings "$CHAT_ID" ;;
      toggle_notify_lst)
        if [ "$(conf_get KOX_LIST_NOTIFY)" = "no" ]; then
          lists_enable_notify;  cb_toast "Уведомления о списках включены"
        else
          lists_disable_notify; cb_toast "Уведомления о списках выключены"
        fi
        h_settings "$CHAT_ID" ;;
      kox_do_upgrade|/update) h_kox_do_upgrade "$CHAT_ID" ;;
      kox_snooze_upgrade_1)
        upgrade_set_snooze 1
        cb_toast "Напомним завтра"
        h_home "$CHAT_ID" ;;
      kox_snooze_upgrade_30)
        upgrade_set_snooze 30
        cb_toast "Напомним через месяц"
        h_home "$CHAT_ID" ;;
      kox_upgrade_notify_off)
        upgrade_disable_notify
        cb_toast "Уведомления об обновлениях выключены"
        note_set "Включить снова: Ещё → Настройки"
        h_home "$CHAT_ID" ;;
      help|/help)        h_help "$CHAT_ID" ;;

      *)
        note_set "Не понял команду. Пользуйтесь кнопками или /help"
        h_home "$CHAT_ID" ;;
    esac

    [ "$IS_CB" = "1" ] && cb_toast ""
    kox_guard_end; i=$((i+1)); OFFSET=$((UPDATE_ID+1)); printf '%s' "$OFFSET" > "$OFFSET_FILE"
  done
done

#!/bin/sh
# KOX Shield Telegram Bot Daemon v3
# Bot API 9.4+: colored buttons, sticky menu, clean chat
# https://kox.nonamenebula.ru

KOX_VERSION="2026.12.21.36"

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
# Sticky message: one message per chat, always edited in-place
STICKY_FILE="/opt/etc/xray/.kox-bot-sticky"
# id сообщения-пульта: экраны меняются в нём, а не новыми сообщениями.
WIDGET_FILE="/opt/etc/xray/.kox-bot-widget"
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
trap "rm -f $LOCK_FILE $WAIT_FILE; exit 0" INT TERM EXIT

# ── Config ────────────────────────────────────────────────────────────────────
[ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
BOT_TOKEN="${KOX_BOT_TOKEN:-}"; ADMIN_ID="${KOX_ADMIN_ID:-}"
[ -z "$BOT_TOKEN" ] && exit 1
API="https://api.telegram.org/bot${BOT_TOKEN}"

log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$BOT_LOG"; }
log "Bot v3 started. Admin=${ADMIN_ID:-NONE}"

# Реальный VPN-сервер из kox.conf (в HY2 config.json address = 127.0.0.1).
bot_current_server_host() {
  if [ -f "$KOXCONF" ]; then
    # shellcheck disable=SC1090
    . "$KOXCONF" 2>/dev/null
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
  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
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

bot_failover_status_line() {
  local cur pref back back_rm pref_rm line
  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
  cur=$(bot_current_server_host)
  pref="${KOX_PREFERRED_HOST:-}"
  back="${KOX_BACKUP_HOST:-}"
  back_rm="${KOX_BACKUP_REMARK:-}"
  pref_rm="${KOX_PREFERRED_REMARK:-}"
  [ -z "$pref" ] && return 0
  if [ "$cur" = "$pref" ]; then
    line="✅ <b>Активен основной сервер</b>: ${pref_rm}"
  elif [ -n "$back" ] && [ "$cur" = "$back" ]; then
    line="⚠️ <b>Сейчас на резервном</b>: ${back_rm}
<code>${cur}</code>"
  elif [ "$cur" != "$pref" ]; then
    line="⚠️ <b>Активен другой сервер</b>: <code>${cur}</code>
(не основной ${pref_rm})"
  fi
  [ -n "$line" ] && printf '%s\n' "$line"
}

# ── Sticky message helpers ─────────────────────────────────────────────────────
sticky_save() { printf '%s' "$1" > "$STICKY_FILE"; }
sticky_load() { cat "$STICKY_FILE" 2>/dev/null || echo ""; }
sticky_clear() { rm -f "$STICKY_FILE"; }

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
    "$(jq -cn --arg i "$1" --arg t "${2:- }" '{callback_query_id:$i,text:$t}')" \
    > /dev/null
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

# Заголовок приложения. Фон карточек даёт сам Telegram вокруг цитаты и кнопок.
rich_banner() { :; }

# Текст экрана становится страницей: заголовок, таблица пар «поле: значение», абзацы.
rich_compose() {
  printf '%s\n' "$1" | awk '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function close_table() { if (table) { print "</table>"; table = 0 } }
    BEGIN { first = 1; table = 0; pre = 0 }
    {
      line = $0
      if (pre) {
        print line
        if (line ~ /<\/pre>/) pre = 0
        next
      }
      if (line ~ /<pre>/) {
        close_table()
        print line
        if (line !~ /<\/pre>/) pre = 1
        next
      }
      if (line ~ /^[ \t]*$/) { close_table(); next }
      if (first) {
        first = 0
        print "<h3>" line "</h3>"
        next
      }
      n = index(line, ":")
      if (n > 1 && n <= 48) {
        key = substr(line, 1, n - 1)
        if (length(key) <= 42 && key !~ /<code/ && key !~ /http/) {
          val = trim(substr(line, n + 1))
          if (!table) { print "<table>"; table = 1 }
          print "<tr><td>" key "</td><td>" val "</td></tr>"
          next
        }
      }
      close_table()
      if (line ~ /^<(table|blockquote|h[1-6]|ul|ol|details|tg-)/) print line
      else print "<p>" line "</p>"
    }
    END { close_table() }
  '
}

# Кнопки клавиатуры становятся кнопками внутри того же сообщения.
kbd_to_tg() {
  local KBD="$1" row n i btn text data style url copy st
  [ -z "$KBD" ] && return 0
  printf '%s' "$KBD" | jq -c '.inline_keyboard[]?' 2>/dev/null | while IFS= read -r row; do
    printf '<tg-button-row>'
    n=$(printf '%s' "$row" | jq 'length')
    i=0
    while [ "$i" -lt "$n" ]; do
      btn=$(printf '%s' "$row" | jq -c ".[$i]")
      text=$(printf '%s' "$btn" | jq -r '.text // ""' | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g')
      data=$(printf '%s' "$btn" | jq -r '.callback_data // empty')
      style=$(printf '%s' "$btn" | jq -r '.style // empty')
      url=$(printf '%s' "$btn" | jq -r '.url // empty')
      copy=$(printf '%s' "$btn" | jq -r '.copy_text.text // empty')
      if [ -n "$data" ]; then
        data=$(printf '%s' "$data" | sed 's/&/\&amp;/g; s/"/\&quot;/g; s/</\&lt;/g; s/>/\&gt;/g')
        st=""
        [ -n "$style" ] && st=" style=\"$style\""
        printf '<tg-button type="callback_data"%s data="%s">%s</tg-button>' "$st" "$data" "$text"
      elif [ -n "$copy" ]; then
        copy=$(printf '%s' "$copy" | sed 's/&/\&amp;/g; s/"/\&quot;/g; s/</\&lt;/g; s/>/\&gt;/g')
        printf '<tg-button type="copy_text" text="%s">%s</tg-button>' "$copy" "$text"
      elif [ -n "$url" ]; then
        url=$(printf '%s' "$url" | sed 's/&/\&amp;/g; s/"/\&quot;/g; s/</\&lt;/g; s/>/\&gt;/g')
        printf '<tg-button type="url" url="%s">%s</tg-button>' "$url" "$text"
      fi
      i=$((i + 1))
    done
    printf '</tg-button-row>\n'
  done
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
  MID=$(widget_load)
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
        [ -n "$MID" ] && widget_save "$MID"
        return 0
      fi
      log "sendRichMessage: $(echo "$RES" | jq -r '.description // "?"'), шлю обычным HTML"
    fi
  fi
  NEW=$(plain_show "$CHAT" "$HTML" "$EDIT_MID") || return 0
  [ -n "$NEW" ] && widget_save "$NEW"
  return 0
}

# Нижняя панель, как в приложении.
site_nav() {
  cat <<'EOF'
<tg-button-row>
<tg-button type="callback_data" style="primary" data="menu">Обзор</tg-button>
<tg-button type="callback_data" data="servers_menu">Серверы</tg-button>
</tg-button-row>
<tg-button-row>
<tg-button type="callback_data" data="domains_menu">Домены</tg-button>
<tg-button type="callback_data" data="more_menu">Ещё</tg-button>
</tg-button-row>
EOF
}

update_menu() {
  local CHAT="$1" TEXT="$2" KBD="${3:-{\"inline_keyboard\":[]}}"
  local HTML
  HTML="$(rich_banner)
$(rich_compose "$TEXT")
$(kbd_to_tg "$KBD")
$(site_nav)"
  rich_show "$CHAT" "$HTML"
}

# Страница сайта: шапка, заголовок, содержимое, действия, нижнее меню.
update_page() {
  local CHAT="$1" TITLE="$2" BODY="$3" KBD="${4:-{\"inline_keyboard\":[]}}"
  local HTML
  HTML="$(rich_banner)
<h2>${TITLE}</h2>
${BODY}
$(kbd_to_tg "$KBD")
$(site_nav)"
  rich_show "$CHAT" "$HTML"
}

# Уведомление отдельным сообщением. Пульт не подменяется, пока по нему не нажмут.
rich_notice() {
  local CHAT="$1" TEXT="$2" KBD="${3:-}"
  local HTML PAYLOAD RES
  HTML="$(rich_banner)
$(rich_compose "$TEXT")
$(kbd_to_tg "$KBD")
$(site_nav)"
  if rich_enabled; then
    PAYLOAD=$(jq -cn --argjson c "$CHAT" --arg html "$HTML" \
      '{chat_id:$c,rich_message:{html:$html}}')
    RES=$(api_call "sendRichMessage" "$PAYLOAD")
    echo "$RES" | jq -e '.ok == true' >/dev/null 2>&1 && return 0
    log "rich notice: $(echo "$RES" | jq -r '.description // "?"'), шлю обычным HTML"
  fi
  plain_show "$CHAT" "$HTML" "" >/dev/null
}

# Send informational message (long text, no keyboard) — separate from sticky
send_info() {
  local CHAT="$1" TEXT="$2"
  local PAYLOAD
  PAYLOAD=$(jq -cn --argjson c "$CHAT" --arg t "$TEXT" \
    '{chat_id:$c,text:$t,parse_mode:"HTML"}')
  api_call "sendMessage" "$PAYLOAD" > /dev/null
}

# ── Register bot commands (shows "/" menu in Telegram input) ──────────────────
setup_commands() {
  local CMDS
  CMDS=$(jq -cn '[
    {"command":"menu",     "description":"🔑 Главное меню"},
    {"command":"status",   "description":"📊 Статус VPN"},
    {"command":"settings", "description":"⚙️ Настройки и failover"},
    {"command":"on",       "description":"✅ Включить VPN"},
    {"command":"off",      "description":"❌ Выключить VPN"},
    {"command":"update",   "description":"⬆️ Обновить KOX Shield"},
    {"command":"sub",      "description":"🔗 URL подписки"},
    {"command":"help",     "description":"❓ Справка"}
  ]')
  local RES
  RES=$(api_call "setMyCommands" "{\"commands\":${CMDS}}")
  log "setMyCommands: $(echo "$RES" | jq -r '.ok')"
}

# ── Keyboard layouts (Bot API 9.4 colored buttons) ────────────────────────────
main_keyboard() {
  printf '%s' '{
    "inline_keyboard":[
      [{"text":"📊 Статус","callback_data":"status"},
       {"text":"🌐 Серверы →","callback_data":"servers_menu"}],
      [{"text":"✅ Вкл VPN","callback_data":"do_on"},
       {"text":"❌ Выкл VPN","callback_data":"confirm_off"}],
      [{"text":"🔄 Рестарт VPN","callback_data":"confirm_restart"}],
      [{"text":"📋 Домены и IP  →","callback_data":"domains_menu"},
       {"text":"🛠 Инструменты  →","callback_data":"tools_menu"}],
      [{"text":"⚙️ Настройки","callback_data":"settings"},
       {"text":"❓ Помощь","callback_data":"help"}]
    ]
  }'
}

domains_keyboard() {
  printf '%s' '{
    "inline_keyboard":[
      [{"text":"Список","callback_data":"list","style":"primary"},
       {"text":"IP","callback_data":"list_ip"}],
      [{"text":"Добавить","callback_data":"prompt_add"},
       {"text":"Удалить","callback_data":"prompt_del"}],
      [{"text":"Проверить","callback_data":"prompt_check"},
       {"text":"Категории","callback_data":"listcats"}],
      [{"text":"Добавить IP","callback_data":"prompt_add_ip"},
       {"text":"Удалить IP","callback_data":"prompt_del_ip"}]
    ]
  }'
}

tools_keyboard() {
  printf '%s' '{
    "inline_keyboard":[
      [{"text":"Логи","callback_data":"log","style":"primary"},
       {"text":"Watchdog","callback_data":"watchdog_log"}],
      [{"text":"Тест","callback_data":"test_config"},
       {"text":"NAT","callback_data":"do_fix_nat"}],
      [{"text":"Бэкапы","callback_data":"backup_menu"},
       {"text":"Очистить логи","callback_data":"confirm_clearlog","style":"danger"}]
    ]
  }'
}

confirm_keyboard() {
  printf '{"inline_keyboard":[[{"text":"✅ Да, подтверждаю","callback_data":"do_%s","style":"success"},{"text":"❌ Отмена","callback_data":"menu","style":"danger"}]]}' "$1"
}

back_keyboard() {
  printf '{"inline_keyboard":[[{"text":"◀️ Назад в меню","callback_data":"menu","style":"primary"}]]}'
}

widget_save() { printf '%s' "$1" > "$WIDGET_FILE"; }
widget_load() { cat "$WIDGET_FILE" 2>/dev/null || echo ""; }

# Короткое состояние карточки. Лимит chat_data — 1024 байта.
widget_state() {
  local VPN=1 SRV PROTO PORT XRAY NAT CONN
  [ -f /tmp/kox-vpn-off ] && VPN=0
  SRV=$(bot_current_server_host 2>/dev/null || true)
  [ -z "$SRV" ] && SRV="—"
  SRV=$(printf '%s' "$SRV" | tr '\n' ' ' | cut -c1-42)
  PROTO="${KOX_PROTO:-vless}"
  PORT="${KOX_PORT:-443}"
  pgrep xray >/dev/null 2>&1 && XRAY=1 || XRAY=0
  iptables -t nat -L XRAY_REDIRECT 2>/dev/null | grep -q REDIRECT && NAT=1 || NAT=0
  CONN=$(netstat -tn 2>/dev/null | grep ':10808' 2>/dev/null | wc -l | tr -d ' \n\r')
  case "$CONN" in ''|*[!0-9]*) CONN=0 ;; esac
  jq -cn --argjson vpn "$VPN" --arg srv "$SRV" --arg proto "$PROTO" --arg port "$PORT" \
    --argjson xray "$XRAY" --argjson nat "$NAT" --argjson conn "$CONN" --arg ver "$KOX_VERSION" \
    '{vpn:$vpn,srv:$srv,proto:$proto,port:$port,xray:$xray,nat:$nat,conn:$conn,ver:$ver}'
}

widget_refresh() {
  local CHAT="$1"
  rich_show "$CHAT" "$(rich_home_html)"
}

_rich_esc() { printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }

# Карточка главного экрана: HTML прямо в сообщении, кнопки внутри текста.
rich_home_html() {
  local DATA VPN SRV PROTO PORT XRAY NAT CONN VER VPN_L XRAY_L NAT_L
  DATA=$(widget_state)
  VPN=$(printf '%s' "$DATA" | jq -r '.vpn')
  SRV=$(printf '%s' "$DATA" | jq -r '.srv')
  PROTO=$(printf '%s' "$DATA" | jq -r '.proto')
  PORT=$(printf '%s' "$DATA" | jq -r '.port')
  XRAY=$(printf '%s' "$DATA" | jq -r '.xray')
  NAT=$(printf '%s' "$DATA" | jq -r '.nat')
  CONN=$(printf '%s' "$DATA" | jq -r '.conn')
  VER=$(printf '%s' "$DATA" | jq -r '.ver')
  if [ "$VPN" = "1" ]; then VPN_L="включён"; else VPN_L="выключен"; fi
  if [ "$XRAY" = "1" ]; then XRAY_L="работает"; else XRAY_L="остановлен"; fi
  if [ "$NAT" = "1" ]; then NAT_L="есть"; else NAT_L="нет"; fi
  SRV=$(_rich_esc "$SRV")
  PROTO=$(_rich_esc "$PROTO")
  LABEL=$(bot_current_server_label)
  LABEL=$(_rich_esc "$LABEL")
  NOTE=""
  if [ -f /tmp/kox-bot-note ]; then
    NOTE=$(_rich_esc "$(cat /tmp/kox-bot-note)")
    rm -f /tmp/kox-bot-note
  fi
  cat <<EOF
<h1>KOX</h1>
<blockquote>
<p><b>${VPN_L}</b></p>
<p>${LABEL}</p>
<p>${PROTO}</p>
</blockquote>
EOF
  [ -n "$NOTE" ] && printf '<p><b>%s</b></p>\n' "$NOTE"
  cat <<'EOF'
<tg-button-row>
<tg-button type="callback_data" style="success" data="do_on">Включить</tg-button>
<tg-button type="callback_data" style="danger" data="confirm_off">Выключить</tg-button>
</tg-button-row>
<tg-button-row>
<tg-button type="callback_data" data="confirm_restart">Рестарт</tg-button>
</tg-button-row>
EOF
  site_nav
}

h_widget_home() {
  local CHAT="$1"
  rich_show "$CHAT" "$(rich_home_html)"
}

# ── Handlers ──────────────────────────────────────────────────────────────────

h_status() {
  local CHAT="$1"
  send_typing "$CHAT"
  local XRAY_OK PORT_OK IPT_OK VPN_ST SRV CONN ERRSIZE IPT_TCP
  XRAY_OK=$(pgrep xray >/dev/null 2>&1 && echo "✅ запущен" || echo "❌ остановлен")
  PORT_OK=$(netstat -tlnp 2>/dev/null | grep -q 10808 && echo "✅" || echo "❌")
  IPT_OK=$(iptables -t nat -L XRAY_REDIRECT 2>/dev/null | grep -q REDIRECT && echo "✅" || echo "❌")
  VPN_ST=$([ -f /tmp/kox-vpn-off ] && echo "❌ ВЫКЛЮЧЕН" || echo "✅ ВКЛЮЧЕН")
  SRV=$(bot_current_server_host)
  CONN=$(netstat -tn 2>/dev/null | grep ':10808' 2>/dev/null | wc -l | tr -d ' \n\r')
  case "$CONN" in ''|*[!0-9]*) CONN=0 ;; esac
  ERRSIZE=$(ls -lh "$ERRLOG" 2>/dev/null | awk '{print $5}' || echo "—")
  IPT_TCP=$(iptables -t nat -vL XRAY_REDIRECT 2>/dev/null | grep "REDIRECT.*tcp" | awk '{print $1" pkts"}' | head -1)
  LABEL=$(bot_current_server_label)
  update_page "$CHAT" "Статус" "<table>
<tr><td>Туннель</td><td>${VPN_ST}</td></tr>
<tr><td>Сервер</td><td><b>$(_rich_esc "$LABEL")</b></td></tr>
<tr><td>Адрес</td><td><code>$(_rich_esc "${SRV:-—}")</code></td></tr>
<tr><td>Xray</td><td>${XRAY_OK}</td></tr>
<tr><td>Порт 10808</td><td>${PORT_OK}</td></tr>
<tr><td>iptables</td><td>${IPT_OK}</td></tr>
<tr><td>Соединения</td><td>${CONN}</td></tr>
<tr><td>NAT TCP</td><td><code>$(_rich_esc "${IPT_TCP:-—}")</code></td></tr>
<tr><td>Журнал ошибок</td><td><code>$(_rich_esc "${ERRSIZE:-—}")</code></td></tr>
</table>" "$(back_keyboard)"
}

h_servers_menu() {
  local CHAT="$1"
  local SUB_URL KBD _si _proto _srv _port _auth _sni _flow _hy
  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
  SUB_URL="${KOX_SUB_URL:-}"
  _si=$(kox_show_server_info "$KOXCONF" "$CONF")
  _proto=$(printf '%s\n' "$_si" | sed -n 's/^PROTO=//p')
  _srv=$(printf '%s\n' "$_si" | sed -n 's/^SRV=//p')
  _port=$(printf '%s\n' "$_si" | sed -n 's/^PORT=//p')
  _auth=$(printf '%s\n' "$_si" | sed -n 's/^AUTH=//p')
  _sni=$(printf '%s\n' "$_si" | sed -n 's/^SNI=//p')
  _flow=$(printf '%s\n' "$_si" | sed -n 's/^FLOW=//p')
  _hy=""
  if [ "${_proto:-vless}" = "hysteria2" ]; then
    pgrep -f hysteria >/dev/null 2>&1 && _hy="✅ HY2-клиент запущен" || _hy="❌ HY2-клиент не запущен"
  fi

  if [ -n "$SUB_URL" ]; then
    KBD=$(jq -cn --arg sub "$SUB_URL" '{
      "inline_keyboard":[
        [{"text":"Сменить","callback_data":"switch_list","style":"primary"}],
        [{"text":"Failover","callback_data":"failover_settings"},{"text":"Обновить подписку","callback_data":"do_update_sub"}],
        [{"text":"Копировать ссылку","copy_text":{"text":$sub}}]
      ]
    }')
  else
    KBD='{"inline_keyboard":[[{"text":"◀️ Главное меню","callback_data":"menu"}]]}'
  fi

  BODY="<blockquote>
<p><b>$(_rich_esc "$(bot_current_server_label)")</b></p>
<p>$(_rich_esc "${_proto:-vless}") · $(_rich_esc "${_port:-443}")</p>
</blockquote>"
  [ -n "$_hy" ] && BODY="${BODY}
<p>${_hy}</p>"
  update_page "$CHAT" "Серверы" "$BODY" "$KBD"
}

# URL-decode %XX encoded string (handles UTF-8 / emoji, no python3 needed)
urldecode() {
  printf "%b" "$(printf '%s' "$1" | sed 's/+/ /g; s/%/\\x/g')"
}

# Fetch subscription, show servers with names + ping
h_switch_list() {
  local CHAT="$1"
  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
  local SUB_URL="${KOX_SUB_URL:-}"

  if [ -z "$SUB_URL" ]; then
    update_menu "$CHAT" "❌ <b>URL подписки не задан</b>

Задайте его через команду:
<code>/sub https://kox.nonamenebula.ru/c/TOKEN</code>" "$(back_keyboard)"
    return
  fi

  # Show loading message immediately
  update_menu "$CHAT" "⏳ <b>Загружаю список серверов...</b>

Измеряю пинг до каждого сервера, подождите ~5 сек."

  local RAW DECODED
  RAW=$(tg_curl -fsSL --max-time 15 "$SUB_URL" 2>/dev/null)
  if [ -z "$RAW" ]; then
    update_menu "$CHAT" "❌ Не удалось получить подписку

URL: <code>${SUB_URL}</code>" "$(back_keyboard)"
    return
  fi

  DECODED=$(printf '%s' "$RAW" | base64 -d 2>/dev/null || printf '%s' "$RAW")

  local SERVERS
  # Each line is a full vless:// (Reality) or hysteria2://|hy2:// (QUIC) URL
  SERVERS=$(printf '%s' "$DECODED" | grep -E "$KOX_URI_GREP")
  if [ -z "$SERVERS" ]; then
    update_menu "$CHAT" "❌ Серверы не найдены в подписке." "$(back_keyboard)"
    return
  fi

  local CURRENT_SRV
  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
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

  local N
  N=$(wc -l < /tmp/kox-servers.txt 2>/dev/null | tr -d ' ')
  if [ "${N:-0}" -eq 0 ]; then
    update_menu "$CHAT" "❌ Не удалось разобрать серверы из подписки." "$(back_keyboard)"
    return
  fi

  # Build keyboard + info text (TAB-separated file)
  local ROWS="" INFO_TEXT=""
  while IFS='	' read -r IDX HOST PORT REMARK PING_MS VLINE; do
    [ -z "$HOST" ] && continue
    local MARK="" PING_ICON=""
    [ "$HOST" = "$CURRENT_SRV" ] && MARK="✅ "
    # Ping icon by latency
    case "$PING_MS" in
      —) PING_ICON="⚫" ;;
      *)
        local P_INT
        P_INT=$(printf '%s' "$PING_MS" | cut -d. -f1)
        if   [ "$P_INT" -lt 50  ] 2>/dev/null; then PING_ICON="🟢"
        elif [ "$P_INT" -lt 120 ] 2>/dev/null; then PING_ICON="🟡"
        elif [ "$P_INT" -lt 250 ] 2>/dev/null; then PING_ICON="🟠"
        else PING_ICON="🔴"
        fi
        ;;
    esac
    local BTN_LABEL="${MARK}${REMARK}  ${PING_ICON} ${PING_MS} ms"
    # Sanitize for JSON string: escape backslashes and double-quotes
    BTN_LABEL=$(printf '%s' "$BTN_LABEL" | sed 's/\\/\\\\/g; s/"/\\"/g')
    if [ "$HOST" = "$CURRENT_SRV" ]; then
      ROWS="${ROWS},[{\"text\":\"${BTN_LABEL}\",\"callback_data\":\"srv_already_active\",\"style\":\"success\"}]"
    else
      ROWS="${ROWS},[{\"text\":\"${BTN_LABEL}\",\"callback_data\":\"switch_srv_${IDX}\"}]"
    fi
  done < /tmp/kox-servers.txt

  local KBD
  KBD="{\"inline_keyboard\":[${ROWS#,},[{\"text\":\"Обновить\",\"callback_data\":\"switch_list\"}]]}"

  update_page "$CHAT" "Серверы" "<p>Зелёная кнопка — текущий.</p>" "$KBD"
}

# Actually switch to the selected server (safe: backup + restore on failure)
h_do_switch() {
  local CHAT="$1" IDX="$2"

  if [ ! -f /tmp/kox-servers.txt ]; then
    update_menu "$CHAT" "❌ Список серверов устарел. Нажмите «Сменить сервер» снова." "$(back_keyboard)"
    return
  fi

  # Format: IDX<TAB>HOST<TAB>PORT<TAB>REMARK<TAB>PING<TAB>VLESS_URL
  local SRV_LINE
  SRV_LINE=$(grep "^${IDX}	" /tmp/kox-servers.txt | head -1)
  if [ -z "$SRV_LINE" ]; then
    update_menu "$CHAT" "❌ Сервер #${IDX} не найден. Нажмите «Сменить сервер» снова." "$(back_keyboard)"
    return
  fi

  local VLESS_URL HOST PORT REMARK
  HOST=$(printf '%s' "$SRV_LINE"   | cut -f2)
  PORT=$(printf '%s' "$SRV_LINE"   | cut -f3)
  REMARK=$(printf '%s' "$SRV_LINE" | cut -f4)
  VLESS_URL=$(printf '%s' "$SRV_LINE" | cut -f6-)

  # Active protocol of the selected server (vless | hysteria2)
  local SEL_PROTO
  SEL_PROTO=$(uri_proto "$VLESS_URL")

  # Check if already connected to this server (compare vs kox.conf KOX_SERVER,
  # because in hysteria mode config.json holds 127.0.0.1, not the real host).
  local CURRENT_SRV
  CURRENT_SRV=$(grep -m1 '^KOX_SERVER=' "$KOXCONF" 2>/dev/null | cut -d'"' -f2)
  [ -z "$CURRENT_SRV" ] && CURRENT_SRV=$(grep -m1 '"address"' "$CONF" 2>/dev/null | sed 's/.*"address": *"\([^"]*\)".*/\1/')
  if [ "$HOST" = "$CURRENT_SRV" ]; then
    [ -n "$CB_ID" ] && api_call "answerCallbackQuery" \
      "{\"callback_query_id\":\"${CB_ID}\",\"text\":\"✅ Уже подключено к этому серверу\"}" >/dev/null 2>&1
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
    update_menu "$CHAT" "❌ Не удалось разобрать ссылку сервера #${IDX}" "$(back_keyboard)"
    return
  fi

  send_typing "$CHAT"
  update_menu "$CHAT" "🔍 <b>Шаг 1/4 — проверяю доступность сервера</b>

<b>${REMARK}</b>
<code>${HOST}:${PORT:-443}</code>

Проверяю что порт ${PORT:-443} открыт..."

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
    update_menu "$CHAT" "❌ <b>Сервер недоступен — переключение отменено</b>

<b>${REMARK}</b>
<code>${HOST}:${PORT:-443}</code>

Сервер не отвечает на TCP/ICMP пинги.
Текущий VPN не тронут — связь сохранена.

Попробуйте другой сервер из списка." \
      "$(main_keyboard)"
    return
  fi

  update_menu "$CHAT" "📦 <b>Шаг 2/4 — применяю новый конфиг</b>

<b>${REMARK}</b>
<code>${HOST}:${PORT:-443}</code>

✓ Сервер доступен
Создаю резервную копию текущего конфига..."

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
    kox_hysteria_write_conf "$VLESS_URL"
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
    update_menu "$CHAT" "❌ <b>Ошибка генерации конфига (jq)</b>

Переключение отменено — текущий сервер не изменён.
Попробуйте снова или проверьте лог: <code>kox log</code>" \
      "$(main_keyboard)"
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

  update_menu "$CHAT" "🚀 <b>Шаг 3/4 — перезапускаю Xray</b>

<b>${REMARK}</b>
<code>${HOST}:${PORT:-443}</code>"

  # Stage 1: wait for xray process + port 10808 to listen (up to 10 sec).
  XRAY_UP=0
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if pgrep xray >/dev/null 2>&1 && netstat -ln 2>/dev/null | grep -q ':10808 '; then
      XRAY_UP=1
      break
    fi
    sleep 1
  done

  update_menu "$CHAT" "🌐 <b>Шаг 4/4 — тестирую VPN-туннель</b>

<b>${REMARK}</b>
<code>${HOST}:${PORT:-443}</code>

Делаю реальный запрос через Xray к api.telegram.org..."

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
    printf '%s' "Подключено: ${REMARK}" > /tmp/kox-bot-note
    bot_cache_server_label "$HOST" "$REMARK"
    h_widget_home "$CHAT"
  else
    # Auto-revert: VPN test failed, restore the previous working config
    local FAIL_REASON
    if [ "$XRAY_UP" = "0" ]; then
      FAIL_REASON="Xray не запустился (порт 10808 не открылся)"
    else
      FAIL_REASON="Reality-туннель не работает (xray не может достучаться до сервера)"
    fi

    update_menu "$CHAT" "⏪ <b>Тест провален — откатываю конфиг</b>

<b>Причина:</b> ${FAIL_REASON}

Восстанавливаю предыдущий рабочий сервер..."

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
    ROLLBACK_STATUS="⚠ туннель не отвечает — проверьте VPN вручную"
    for i in 1 2 3; do
      RC=$(curl -s -o /dev/null -w "%{http_code}" \
        -x socks5h://127.0.0.1:10809 --max-time 3 \
        "https://api.telegram.org" 2>/dev/null)
      case "$RC" in
        000|"") sleep 1 ;;
        *)      ROLLBACK_STATUS="✓ туннель восстановлен (HTTP $RC)"; break ;;
      esac
    done

    update_menu "$CHAT" "❌ <b>Переключение отменено</b>

<b>Причина:</b> ${FAIL_REASON}

Восстановлен предыдущий конфиг:
${ROLLBACK_STATUS}

Попробуйте другой сервер из списка." \
      "$(main_keyboard)"
  fi
}

h_on() {
  local CHAT="$1"
  rm -f /tmp/kox-vpn-off
  if type kox_apply_nat_rules >/dev/null 2>&1 && kox_apply_nat_rules; then
    printf '%s' "Туннель включён" > /tmp/kox-bot-note
    h_widget_home "$CHAT"
  elif NAT=$(ls /opt/etc/ndm/netfilter.d/*nat.sh 2>/dev/null | head -1) && [ -n "$NAT" ] && sh "$NAT" 2>/dev/null; then
    sh "$NAT" ip6tables 2>/dev/null || true
    printf '%s' "Туннель включён" > /tmp/kox-bot-note
    h_widget_home "$CHAT"
  else
    update_menu "$CHAT" "❌ Ошибка применения iptables правил"
  fi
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
  printf '%s' "Туннель выключен, трафик идёт напрямую" > /tmp/kox-bot-note
  h_widget_home "$CHAT"
}

h_restart() {
  local CHAT="$1"
  send_typing "$CHAT"
  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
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
    printf '%s' "VPN перезапущен" > /tmp/kox-bot-note
    h_widget_home "$CHAT"
  else
    update_menu "$CHAT" "❌ <b>Xray не запустился!</b>
Нажмите 📝 Логи для диагностики."
  fi
}

h_test() {
  local CHAT="$1"
  send_typing "$CHAT"
  local RESULT
  RESULT=$(/opt/sbin/xray -test -config "$CONF" 2>&1 | tail -3)
  if echo "$RESULT" | grep -q "Configuration OK"; then
    update_menu "$CHAT" "🔧 <b>Тест конфига</b>

✅ Конфигурация корректна"
  else
    update_menu "$CHAT" "🔧 <b>Тест конфига</b>

❌ Ошибка:
<code>${RESULT}</code>"
  fi
}

h_list() {
  local CHAT="$1"
  send_typing "$CHAT"
  local COUNT
  COUNT=$(grep '"domain:' "$CONF" 2>/dev/null | grep -v 'kox-custom-marker' | wc -l | tr -d ' ')
  local DOMAINS
  DOMAINS=$(grep '"domain:' "$CONF" 2>/dev/null | grep -v 'kox-custom-marker' | \
    sed 's/.*"domain:\([^"]*\)".*/\1/' | sort | head -50)
  local NOTE=""
  [ "$COUNT" -gt 50 ] && NOTE="<p><i>первые 50 из ${COUNT}</i></p>"
  DOMAINS=$(printf '%s' "$DOMAINS" | sed 's/&/\&amp;/g; s/</\&lt;/g')
  update_page "$CHAT" "Домены в туннеле" "<p>Всего: <b>${COUNT}</b></p>
<pre>${DOMAINS}</pre>
${NOTE}" "$(domains_keyboard)"
}

h_list_ip() {
  local CHAT="$1"
  local IPS IPV6
  IPS=$(grep -E '"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+"' "$CONF" 2>/dev/null | \
    grep -v '192\.0\.2\.255' | sed 's/.*"\([0-9./]*\)".*/\1/')
  IPV6=$(grep -E '"[0-9a-f:]+/[0-9]+"' "$CONF" 2>/dev/null | \
    sed 's/.*"\([0-9a-f:./]*\)".*/\1/')
  IPS=$(printf '%s' "${IPS:-пусто}" | sed 's/&/\&amp;/g; s/</\&lt;/g')
  IPV6=$(printf '%s' "${IPV6:-пусто}" | sed 's/&/\&amp;/g; s/</\&lt;/g')
  update_page "$CHAT" "IP и подсети" "<p><b>IPv4</b></p>
<pre>${IPS}</pre>
<p><b>IPv6</b></p>
<pre>${IPV6}</pre>" "$(domains_keyboard)"
}

h_log() {
  local CHAT="$1"
  send_typing "$CHAT"
  local LOGS
  LOGS=$(tail -25 "$ERRLOG" 2>/dev/null | grep -v "^$" | tail -c 3000)
  [ -z "$LOGS" ] && LOGS="Лог пуст — ошибок нет"
  LOGS=$(printf '%s' "$LOGS" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g')
  update_page "$CHAT" "Журнал Xray" "<pre>${LOGS}</pre>" \
    "$(printf '{"inline_keyboard":[[{"text":"◀️ Инструменты","callback_data":"tools_menu"}]]}')"
}

h_stats() {
  local CHAT="$1"
  send_typing "$CHAT"
  local CONN ERRSIZE ACCSIZE IPT_TCP IPT_UDP
  CONN=$(netstat -tn 2>/dev/null | grep ':10808' 2>/dev/null | wc -l | tr -d ' \n\r')
  case "$CONN" in ''|*[!0-9]*) CONN=0 ;; esac
  ERRSIZE=$(ls -lh "$ERRLOG" 2>/dev/null | awk '{print $5}' || echo "0B")
  ACCSIZE=$(ls -lh /opt/var/log/xray-acc.log 2>/dev/null | awk '{print $5}' || echo "0B")
  IPT_TCP=$(iptables -t nat -vL XRAY_REDIRECT 2>/dev/null | \
    grep "REDIRECT.*tcp" | awk '{print $1" пак / "$2}')
  IPT_UDP=$(iptables -t nat -vL XRAY_REDIRECT 2>/dev/null | \
    grep "REDIRECT.*udp" | awk '{print $1" пак / "$2}')
  update_menu "$CHAT" "📈 <b>Статистика трафика:</b>

Соединений через Xray: <code>${CONN}</code>

iptables TCP: <code>${IPT_TCP:-?}</code>
iptables UDP: <code>${IPT_UDP:-?}</code>

err.log:  <code>${ERRSIZE}</code>
acc.log:  <code>${ACCSIZE}</code>"
}

h_backup() {
  local CHAT="$1"
  send_typing "$CHAT"
  mkdir -p /opt/etc/xray/backups
  local TS
  TS=$(date +%Y%m%d_%H%M%S)
  cp "$CONF" "/opt/etc/xray/backups/config_${TS}.json"
  update_menu "$CHAT" "💾 <b>Бэкап создан</b>

<code>config_${TS}.json</code>" \
    "$(printf '{"inline_keyboard":[[{"text":"◀️ Бэкапы","callback_data":"backup_menu"}]]}')"
}

h_clearlog() {
  local CHAT="$1"
  printf '' > "$ERRLOG" 2>/dev/null || true
  printf '' > "/opt/var/log/xray-acc.log" 2>/dev/null || true
  printf '' > "$BOT_LOG" 2>/dev/null || true
  update_menu "$CHAT" "🗑️ <b>Логи очищены</b>

xray-err.log, xray-acc.log, kox-bot.log обнулены."
}

h_add_domain() {
  local CHAT="$1" DOM="$2"
  kox_validate_domain "$DOM" || {
    update_menu "$CHAT" "❌ Некорректный домен: <code>${DOM}</code>"
    return
  }
  if grep -qF "\"domain:${DOM}\"" "$CONF" 2>/dev/null; then
    update_menu "$CHAT" "⚠️ Домен <code>${DOM}</code> уже в списке"
  elif grep -q "$DOMAIN_MARKER" "$CONF"; then
    _line=$(printf '          "domain:%s",' "$DOM")
    if ! kox_config_insert_line "$CONF" "$DOMAIN_MARKER" "$_line"; then
      update_menu "$CHAT" "❌ <code>${DOM}</code> не записан: строка сломала бы конфиг"
      return
    fi
    "$XRAY_INIT" restart >/dev/null 2>&1
    update_menu "$CHAT" "✅ <code>${DOM}</code> добавлен, Xray перезапущен"
  else
    update_menu "$CHAT" "❌ Маркер не найден в конфиге"
  fi
}

h_del_domain() {
  local CHAT="$1" DOM="$2"
  if grep -qF "\"domain:${DOM}\"" "$CONF" 2>/dev/null; then
    grep -vF "\"domain:${DOM}\"" "$CONF" > /tmp/kox-tmp.json && \
      mv /tmp/kox-tmp.json "$CONF"
    "$XRAY_INIT" restart >/dev/null 2>&1
    update_menu "$CHAT" "✅ <code>${DOM}</code> удалён, Xray перезапущен"
  else
    update_menu "$CHAT" "⚠️ Домен <code>${DOM}</code> не найден"
  fi
}

h_check_domain() {
  local CHAT="$1" DOM="$2"
  if grep -qF "\"domain:${DOM}\"" "$CONF" 2>/dev/null; then
    update_menu "$CHAT" "✅ <code>${DOM}</code> → через туннель VPN"
  else
    update_menu "$CHAT" "ℹ️ <code>${DOM}</code> → прямое соединение"
  fi
}

h_add_ip() {
  local CHAT="$1" IP="$2"
  kox_validate_ip_cidr "$IP" || {
    update_menu "$CHAT" "❌ Некорректный IP/CIDR: <code>${IP}</code>"
    return
  }
  if grep -qF "\"${IP}\"" "$CONF" 2>/dev/null; then
    update_menu "$CHAT" "⚠️ IP <code>${IP}</code> уже в конфиге"
  elif grep -q "$IP_MARKER" "$CONF"; then
    _line=$(printf '          "%s",' "$IP")
    if ! kox_config_insert_line "$CONF" "$IP_MARKER" "$_line"; then
      update_menu "$CHAT" "❌ IP <code>${IP}</code> не записан: строка сломала бы конфиг"
      return
    fi
    "$XRAY_INIT" restart >/dev/null 2>&1
    update_menu "$CHAT" "✅ IP <code>${IP}</code> добавлен, Xray перезапущен"
  else
    update_menu "$CHAT" "❌ IP маркер не найден в конфиге"
  fi
}

h_del_ip() {
  local CHAT="$1" IP="$2"
  kox_validate_ip_cidr "$IP" || {
    update_menu "$CHAT" "❌ Некорректный IP/CIDR: <code>${IP}</code>"
    return
  }
  if grep -qF "\"${IP}\"" "$CONF" 2>/dev/null; then
    grep -vF "\"${IP}\"" "$CONF" > /tmp/kox-tmp.json && mv /tmp/kox-tmp.json "$CONF"
    "$XRAY_INIT" restart >/dev/null 2>&1
    update_menu "$CHAT" "✅ IP <code>${IP}</code> удалён, Xray перезапущен"
  else
    update_menu "$CHAT" "⚠️ IP <code>${IP}</code> не найден"
  fi
}

h_fix_nat() {
  local CHAT="$1"
  send_typing "$CHAT"
  OUT=$(/opt/bin/kox fix-nat 2>&1 | sed 's/\x1B\[[0-9;]*m//g' | tail -8)
  update_menu "$CHAT" "🔧 <b>Fix NAT (YouTube / QUIC)</b>

<pre>$(printf '%s' "$OUT")</pre>" "$(tools_back_keyboard)"
}

h_switch_auto() {
  local CHAT="$1"
  send_typing "$CHAT"
  update_menu "$CHAT" "⏳ <b>Auto-failover...</b>

Проверяю серверы из подписки (резервный — первым, если задан)."
  OUT=$(/opt/bin/kox switch-auto 2>&1 | sed 's/\x1B\[[0-9;]*m//g' | tail -15)
  update_menu "$CHAT" "🔀 <b>Auto-failover</b>

<pre>$(printf '%s' "$OUT")</pre>" \
    "$(printf '{"inline_keyboard":[[{"text":"◀️ Инструменты","callback_data":"tools_menu"}]]}')"
}

h_update_sub() {
  local CHAT="$1"
  send_typing "$CHAT"
  OUT=$(/opt/bin/kox update-sub 2>&1 | sed 's/\x1B\[[0-9;]*m//g' | tail -10)
  update_menu "$CHAT" "🔄 <b>Обновление подписки</b>

<pre>$(printf '%s' "$OUT")</pre>" \
    "$(printf '{"inline_keyboard":[[{"text":"◀️ Инструменты","callback_data":"tools_menu"}]]}')"
}

h_watchdog_log() {
  local CHAT="$1"
  local WDLOG="/opt/var/log/kox-watchdog.log"
  local TAIL
  TAIL=$(tail -25 "$WDLOG" 2>/dev/null || echo "(лог пуст)")
  update_menu "$CHAT" "🐕 <b>Watchdog log</b> (последние 25 строк)

<pre>$(printf '%s' "$TAIL" | sed 's/&/\&amp;/g; s/</\&lt;/g')</pre>" \
    "$(printf '{"inline_keyboard":[[{"text":"◀️ Инструменты","callback_data":"tools_menu"}]]}')"
}

h_restore_list() {
  local CHAT="$1"
  local BDIR="/opt/etc/xray/backups"
  printf '' > /tmp/kox-restore-list.txt
  ls -t "$BDIR"/config_*.json 2>/dev/null | head -5 | while IFS= read -r F; do
    [ -n "$F" ] && printf '%s\n' "$F" >> /tmp/kox-restore-list.txt
  done
  if [ ! -s /tmp/kox-restore-list.txt ]; then
    update_menu "$CHAT" "📂 <b>Бэкапы не найдены</b>

Сначала создайте: 💾 Бэкап" \
      "$(printf '{"inline_keyboard":[[{"text":"◀️ Бэкапы","callback_data":"backup_menu"}]]}')"
    return
  fi
  local ROWS="" IDX=0
  while IFS= read -r F; do
    local LABEL
    LABEL=$(basename "$F" .json | sed 's/config_//')
    ROWS="${ROWS},[{\"text\":\"📂 ${LABEL}\",\"callback_data\":\"restore_${IDX}\"}]"
    IDX=$((IDX+1))
  done < /tmp/kox-restore-list.txt
  KBD="{\"inline_keyboard\":[${ROWS#,},[{\"text\":\"◀️ Бэкапы\",\"callback_data\":\"backup_menu\"}]]}"
  update_menu "$CHAT" "📂 <b>Восстановить конфиг из бэкапа</b>

Выберите файл (после восстановления Xray перезапустится):" "$KBD"
}

h_do_restore() {
  local CHAT="$1" IDX="$2"
  local F
  F=$(sed -n "$((IDX+1))p" /tmp/kox-restore-list.txt 2>/dev/null)
  [ -z "$F" ] && { update_menu "$CHAT" "❌ Бэкап не найден" "$(back_keyboard)"; return; }
  OUT=$(/opt/bin/kox restore "$F" 2>&1 | sed 's/\x1B\[[0-9;]*m//g' | tail -8)
  rm -f /tmp/kox-restore-list.txt
  update_menu "$CHAT" "📂 <b>Конфиг восстановлен</b>

<pre>$(printf '%s' "$OUT")</pre>" \
    "$(printf '{"inline_keyboard":[[{"text":"◀️ Бэкапы","callback_data":"backup_menu"}]]}')"
}

tools_back_keyboard() {
  printf '{"inline_keyboard":[[{"text":"◀️ Инструменты","callback_data":"tools_menu"}]]}'
}

h_help() {
  local CHAT="$1"
  update_page "$CHAT" "Помощь" "<table>
<tr><td>Статус</td><td>туннель, Xray, сервер</td></tr>
<tr><td>Серверы</td><td>смена, failover, подписка</td></tr>
<tr><td>Домены</td><td>списки, категории, IP</td></tr>
<tr><td>Инструменты</td><td>логи, бэкапы, NAT</td></tr>
<tr><td>Настройки</td><td>основной и резервный сервер</td></tr>
</table>
<p>Команды: <code>/menu</code> <code>/update</code> <code>/sub</code> <code>/settings</code></p>
<p>Если Xray не поднялся после смены сервера, возвращается предыдущий. Если Xray упал, watchdog снимает перехват и интернет остаётся.</p>
<p><a href=\"https://t.me/PrivateProxyKox\">t.me/PrivateProxyKox</a></p>" "$(back_keyboard)"
}

# ── List update notification helpers ──────────────────────────────────────────

# ── Conf helpers ──────────────────────────────────────────────────────────────

conf_get() { grep "^${1}=" "$KOXCONF" 2>/dev/null | sed 's/^[^=]*=//;s/^"//;s/"$//' ; }

conf_set() {
  KEY="$1"; VAL="$2"
  touch "$KOXCONF"
  if grep -q "^${KEY}=" "$KOXCONF" 2>/dev/null; then
    sed -i "s|^${KEY}=.*|${KEY}=\"${VAL}\"|" "$KOXCONF"
  else
    printf '%s="%s"\n' "$KEY" "$VAL" >> "$KOXCONF"
  fi
}

notify_allowed() {
  KEY_ON="$1"; KEY_SKIP="$2"
  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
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
  printf '%s' "$REMOTE_VER" | grep -qE '^[0-9]{4}\.[0-9]{2}\.[0-9]{2}' || return 0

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
  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
  if [ "${KOX_AUTO_UPGRADE:-no}" = "yes" ]; then
    log "Auto-upgrading KOX to v${REMOTE_VER}..."
    rich_notice "$ADMIN_ID" "🔄 <b>KOX Shield обновляется автоматически</b>

Устанавливается версия: <b>v${REMOTE_VER}</b>
Текущая: <code>v${KOX_VERSION}</code>

Бот перезапустится через несколько секунд..."
    sleep 2
    /opt/bin/kox upgrade --force >/dev/null 2>&1 &
    return 0
  fi

  MSG="🔔 <b>Обновление KOX Shield!</b>

Доступна версия: <b>v${REMOTE_VER}</b>
Текущая: <code>v${KOX_VERSION}</code>"

  [ -n "$CHANGELOG" ] && MSG="${MSG}

📋 <b>Изменения v${LOCAL_VER} → v${REMOTE_VER}:</b>
$(printf '%s\n' "$CHANGELOG" | awk '
  /^## / { printf "\n• <b>v%s</b>\n", $2; next }
  /^[[:space:]]*$/ { next }
  { print "  " $0 }
')"

  MSG="${MSG}

Обновить KOX Shield?"

  KBD='{"inline_keyboard":[[
    {"text":"✅ Обновить сейчас","callback_data":"kox_do_upgrade","style":"success"},
    {"text":"⏰ Не напоминать сегодня","callback_data":"kox_snooze_upgrade_1"}
  ],[
    {"text":"📅 Не напоминать месяц","callback_data":"kox_snooze_upgrade_30"},
    {"text":"🔕 Отключить","callback_data":"kox_upgrade_notify_off","style":"danger"}
  ]]}'

  rich_notice "$ADMIN_ID" "$MSG" "$KBD"
  printf '%s' "$REMOTE_VER" > "$KOX_VER_NOTIFIED_FILE"
  log "KOX upgrade notification sent for v${REMOTE_VER}"
}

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

_diff_to_msg() {
  # Takes diff lines, formats into human-readable message
  # $1 = prefix to use (e.g. "added" or "removed")
  DIFF="$1"; TYPE="$2"; ICON="$3"
  printf '%s' "$DIFF" | grep "^${TYPE}:" | \
    awk -F: -v icon="$ICON" '
      {cat=$2; dom=$3}
      cat != prev { if(prev!="") printf "\n"; printf "  %s <b>%s</b>: ", icon, cat; prev=cat }
      { printf dom", " }
      END { if(prev!="") printf "\n" }
    ' | sed 's/, *$//'
}

_lists_get_new_domains() {
  _lists_compute_diff | grep '^ADD:' | \
    awk -F: '{cat=$2; dom=$3; line[cat]=line[cat] dom", "} END{for(c in line){s=line[c]; sub(/, $/,"",s); print "  • <b>"c"</b>: +"s}}'
}

_lists_get_removed_domains() {
  _lists_compute_diff | grep '^REM:' | \
    awk -F: '{cat=$2; dom=$3; line[cat]=line[cat] dom", "} END{for(c in line){s=line[c]; sub(/, $/,"",s); print "  • <b>"c"</b>: -"s}}'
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
  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null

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
    MSG="✅ <b>Списки доменов обновлены автоматически!</b>

Версия: <code>v${REMOTE_VER}</code>"
    [ -n "$NEW_DOMAINS" ] && MSG="${MSG}

➕ <b>Добавлено в туннель:</b>
${NEW_DOMAINS}"
    [ -n "$REM_DOMAINS" ] && MSG="${MSG}

➖ <b>Удалено из туннелей:</b>
${REM_DOMAINS}"
    MSG="${MSG}

Применить изменения на Xray?"
    KBD='{"inline_keyboard":[[{"text":"⚡ Применить сейчас","callback_data":"lists_apply_xray","style":"success"}]]}'
    rich_notice "$ADMIN_ID" "$MSG" "$KBD"
    return 0
  fi

  lists_notify_allowed || return 0

  HAS_DIFF=0
  [ -n "$NEW_DOMAINS" ] && HAS_DIFF=1
  [ -n "$REM_DOMAINS" ] && HAS_DIFF=1

  MSG="🔔 <b>Обновление списков доменов!</b>

Версия: <code>v${REMOTE_VER}</code> (текущая: <code>${LOCAL_VER:-нет}</code>)"

  if [ "$HAS_DIFF" -eq 1 ]; then
    [ -n "$NEW_DOMAINS" ] && MSG="${MSG}

➕ <b>Добавляются домены:</b>
${NEW_DOMAINS}"
    [ -n "$REM_DOMAINS" ] && MSG="${MSG}

➖ <b>Удаляются домены:</b>
${REM_DOMAINS}

Применить эти изменения у вас тоже?"
  elif [ -n "$LOADED" ]; then
    MSG="${MSG}

📂 Ваши категории: $(printf '%s' "$LOADED" | tr '\n' ' ')

Обновить списки?"
  else
    MSG="${MSG}

Обновить индекс категорий?"
  fi

  KBD='{"inline_keyboard":[[
    {"text":"✅ Применить изменения","callback_data":"lists_do_update","style":"success"},
    {"text":"⏰ Не сегодня","callback_data":"lists_snooze_1"}
  ],[
    {"text":"📅 Не этот месяц","callback_data":"lists_snooze_30"},
    {"text":"🔕 Отключить","callback_data":"lists_disable_notify","style":"danger"}
  ]]}'

  rich_notice "$ADMIN_ID" "$MSG" "$KBD"
  log "Lists update notification sent for v${REMOTE_VER} (add=${NEW_DOMAINS:+yes} rem=${REM_DOMAINS:+yes})"
}

h_lists_update() {
  local CHAT="$1"
  send_typing "$CHAT"
  REMOTE_VER=$(kox_fetch_list_text "LISTS_VERSION" 10 2>/dev/null | tr -d '[:space:]')
  [ -z "$REMOTE_VER" ] && update_menu "$CHAT" "❌ Нет подключения к серверу списков" && return

  mkdir -p "$KOX_LISTS_DIR"
  kox_fetch_list_rel "categories.json" "${KOX_LISTS_DIR}/categories.json" 10

  LOADED=$(cat "${KOX_LISTS_DIR}/kox-lists-loaded.conf" 2>/dev/null || echo "")
  if [ -z "$LOADED" ]; then
    printf '%s\n' "$REMOTE_VER" > "${KOX_LISTS_DIR}/LISTS_VERSION"
    update_menu "$CHAT" "✅ <b>Индекс категорий обновлён</b>

Версия: <code>v${REMOTE_VER}</code>
Загруженных категорий нет — выберите нужные." \
      '{"inline_keyboard":[[{"text":"📋 Загрузить категории","callback_data":"listcats","style":"primary"}]]}'
    return
  fi

  # Apply update: use kox list-update for proper add/remove
  /opt/bin/kox list-update >/tmp/kox-list-update-out 2>&1
  printf '%s\n' "$REMOTE_VER" > "${KOX_LISTS_DIR}/LISTS_VERSION"
  UPDATE_OUT=$(cat /tmp/kox-list-update-out 2>/dev/null | \
    sed 's/\x1b\[[0-9;]*m//g' | grep -E '✓|✗|Обновлено|Xray' | head -10)

  update_menu "$CHAT" "✅ <b>Списки обновлены до v${REMOTE_VER}</b>

${UPDATE_OUT}

Изменения применены к Xray."
}

h_kox_do_upgrade() {
  local CHAT="$1"

  # Dismiss callback spinner immediately
  [ -n "$CB_ID" ] && api_call "answerCallbackQuery" \
    "{\"callback_query_id\":\"${CB_ID}\",\"text\":\"Проверяю версию...\"}" >/dev/null 2>&1

  # Prevent double-upgrade via lock file
  UPGRADE_LOCK="/tmp/kox-upgrading"
  if [ -f "$UPGRADE_LOCK" ]; then
    update_menu "$CHAT" "⏳ <b>Обновление уже выполняется...</b>

Подождите, бот скоро перезапустится."
    return
  fi

  send_typing "$CHAT"
  _ver_tmp="/tmp/kox-bot-ver.$$"
  REMOTE_VER=""
  if kox_fetch_repo_meta "VERSION" "$_ver_tmp" 12; then
    REMOTE_VER=$(tr -d '[:space:]' < "$_ver_tmp")
  fi
  rm -f "$_ver_tmp"
  [ -z "$REMOTE_VER" ] && update_menu "$CHAT" "❌ Нет подключения (GitHub / зеркало KOX)" && return

  # CRITICAL: check if already up to date BEFORE doing anything
  # This handles replayed callbacks after bot restart
  CUR_INT=$(printf '%s' "$KOX_VERSION" | tr -d '.')
  REM_INT=$(printf '%s' "$REMOTE_VER" | tr -d '.')
  if [ "$REM_INT" -le "$CUR_INT" ] 2>/dev/null; then
    update_menu "$CHAT" "✅ <b>KOX Shield уже актуален!</b>

Версия: <code>v${KOX_VERSION}</code>
Обновление не требуется." "$(main_keyboard)"
    return
  fi

  # Set lock
  printf '%s' "$$" > "$UPGRADE_LOCK"

  LOADED_CNT=$(cat "${KOX_LISTS_DIR}/kox-lists-loaded.conf" 2>/dev/null | grep -v '^$' | wc -l | tr -d ' ')

  update_menu "$CHAT" "⏳ <b>Обновление KOX Shield v${KOX_VERSION} → v${REMOTE_VER}</b>

Загружаю файлы с GitHub...
Бот перезапустится через несколько секунд."

  # Save current offset BEFORE triggering restart so callback isn't replayed
  printf '%s' "$((UPDATE_ID+1))" > "$OFFSET_FILE"

  # Run upgrade and redirect to log
  /opt/bin/kox upgrade --force >> /opt/var/log/kox-bot.log 2>&1
  UPGRADE_RC=$?
  # Allow time for pkill to terminate this process during restart.
  # If we're still alive after this, the upgrade did NOT call kill on us — meaning
  # either the script failed early, or the new bot was already started normally
  # (in which case our parent kox-cli already pkill'd us; we should never get here).
  sleep 12

  # If we reach here, the upgrade likely failed before reaching restart
  rm -f "$UPGRADE_LOCK"
  if [ "$UPGRADE_RC" -ne 0 ]; then
    update_menu "$CHAT" "⚠️ <b>Обновление завершилось с ошибкой.</b>

Проверьте лог: <code>tail -50 /opt/var/log/kox-bot.log</code>
Или попробуйте вручную: <code>kox upgrade</code> в SSH.

Текущая версия: <code>v${KOX_VERSION}</code>"
  fi
  # If RC=0, the new bot is already running — silently exit
}

h_settings() {
  local CHAT="$1"
  update_page "$CHAT" "Настройки" "<table>
<tr><td>Failover</td><td>основной и резервный сервер</td></tr>
<tr><td>Расширенные</td><td>автообновление и уведомления</td></tr>
</table>" \
    '{"inline_keyboard":[
      [{"text":"Failover","callback_data":"failover_settings","style":"primary"}],
      [{"text":"Расширенные","callback_data":"settings_advanced"}],
      [{"text":"Проверить legacy VPN","callback_data":"clean_legacy"}],
      [{"text":"Главное меню","callback_data":"menu"}]
    ]}'
}

h_settings_advanced() {
  local CHAT="$1"
  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null

  AUTO_UPG="${KOX_AUTO_UPGRADE:-no}";   [ "$AUTO_UPG" = "yes" ] && ICON_UPG="✅ Вкл" || ICON_UPG="❌ Выкл"
  AUTO_LST="${KOX_AUTO_LIST_UPDATE:-no}"; [ "$AUTO_LST" = "yes" ] && ICON_LST="✅ Вкл" || ICON_LST="❌ Выкл"
  NTFY_UPG="${KOX_UPGRADE_NOTIFY:-yes}"; [ "$NTFY_UPG" = "yes" ] && ICON_NUPG="🔔 Вкл" || ICON_NUPG="🔕 Выкл"
  NTFY_LST="${KOX_LIST_NOTIFY:-yes}";    [ "$NTFY_LST" = "yes" ] && ICON_NLST="🔔 Вкл" || ICON_NLST="🔕 Выкл"

  MSG="Автообновление KOX: ${ICON_UPG}
Автообновление списков: ${ICON_LST}
Уведомления KOX: ${ICON_NUPG}
Уведомления списков: ${ICON_NLST}"

  KBD=$(jq -cn \
    --arg iu "$ICON_UPG" --arg il "$ICON_LST" \
    --arg inu "$ICON_NUPG" --arg inl "$ICON_NLST" \
    '{"inline_keyboard":[
      [{"text":("🔄 Автообн. KOX: "+$iu),"callback_data":"toggle_auto_upg"}],
      [{"text":("📋 Автообн. списков: "+$il),"callback_data":"toggle_auto_lst"}],
      [{"text":($inu+" уведомл. KOX"),"callback_data":"toggle_notify_upg"},
       {"text":($inl+" уведомл. списков"),"callback_data":"toggle_notify_lst"}],
      [{"text":"◀️ Назад","callback_data":"settings"}]
    ]}')

  update_page "$CHAT" "Расширенные" "<table>
<tr><td>Автообновление KOX</td><td>${ICON_UPG}</td></tr>
<tr><td>Автообновление списков</td><td>${ICON_LST}</td></tr>
<tr><td>Уведомления KOX</td><td>${ICON_NUPG}</td></tr>
<tr><td>Уведомления списков</td><td>${ICON_NLST}</td></tr>
</table>" "$KBD"
}

h_backup_menu() {
  local CHAT="$1"
  update_menu "$CHAT" "💾 <b>Бэкапы конфигурации</b>

Сохраняют config.json и kox.conf перед экспериментами." \
    '{"inline_keyboard":[
      [{"text":"💾 Создать бэкап","callback_data":"do_backup"}],
      [{"text":"📂 Восстановить","callback_data":"restore_list"}],
      [{"text":"◀️ Инструменты","callback_data":"tools_menu"}]
    ]}'
}

# ── VPN Failover Settings ──────────────────────────────────────────────
h_failover_settings() {
  local CHAT="$1"
  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null

  local PREF_REMARK="${KOX_PREFERRED_REMARK:-не задан}"
  local PREF_HOST="${KOX_PREFERRED_HOST:-}"
  local BACK_REMARK="${KOX_BACKUP_REMARK:-не задан}"
  local BACK_HOST="${KOX_BACKUP_HOST:-}"
  local FMIN="${KOX_FAILOVER_MINUTES:-10}"
  local AUTORET="${KOX_AUTO_RETURN:-yes}"
  [ "$AUTORET" = "yes" ] && ICON_RET="✅ Вкл" || ICON_RET="❌ Выкл"

  KBD=$(jq -cn \
    --arg ir "$ICON_RET" --arg fm "$FMIN" \
    '{"inline_keyboard":[
      [{"text":"Выбрать основной","callback_data":"pref_pick_list","style":"primary"}],
      [{"text":"Выбрать резервный","callback_data":"backup_pick_list"}],
      [{"text":"Сбросить резервный","callback_data":"clear_backup","style":"danger"}],
      [{"text":"Тест auto-failover","callback_data":"confirm_switch_auto"}],
      [{"text":("Задержка: "+$fm+" мин"),"callback_data":"failover_time_menu"}],
      [{"text":("Автовозврат: "+$ir),"callback_data":"toggle_auto_return"}],
      [{"text":"Назад","callback_data":"settings"}]
    ]}')

  update_page "$CHAT" "Failover" "<table>
<tr><td>Сейчас</td><td>$(_rich_esc "$(bot_current_server_label)")</td></tr>
<tr><td>Основной</td><td>$(_rich_esc "$PREF_REMARK")</td></tr>
<tr><td>Резервный</td><td>$(_rich_esc "$BACK_REMARK")</td></tr>
<tr><td>Задержка</td><td>${FMIN} мин</td></tr>
<tr><td>Автовозврат</td><td>${ICON_RET}</td></tr>
</table>
<p>Если основной молчит дольше задержки, трафик уходит на резервный.</p>" "$KBD"
}

h_failover_pick_list() {
  local CHAT="$1" MODE="$2"
  local TMP CB_PREFIX TITLE DESC MARK_SEL
  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
  case "$MODE" in
    backup)
      TMP="/tmp/kox-backup-servers.txt"
      CB_PREFIX="set_backup_"
      TITLE="🛡 <b>Выберите резервный сервер</b>"
      DESC="При сбое VPN watchdog и auto-failover переключатся <b>сначала</b> на этот сервер."
      MARK_SEL="${KOX_BACKUP_HOST:-}"
      ;;
    *)
      TMP="/tmp/kox-pref-servers.txt"
      CB_PREFIX="set_pref_"
      TITLE="⭐ <b>Выберите основной сервер</b>"
      DESC="Это сервер, на который бот вернётся автоматически после восстановления связи."
      MARK_SEL="${KOX_PREFERRED_HOST:-}"
      MODE="pref"
      ;;
  esac

  local SUB_URL="${KOX_SUB_URL:-}"
  [ -z "$SUB_URL" ] && {
    update_menu "$CHAT" "❌ URL подписки не задан. Используйте /sub URL" "$(back_keyboard)"
    return
  }
  update_menu "$CHAT" "⏳ <b>Загружаю список серверов...</b>"

  local RAW DECODED
  RAW=$(tg_curl -fsSL --max-time 15 "$SUB_URL" 2>/dev/null)
  [ -z "$RAW" ] && { update_menu "$CHAT" "❌ Не удалось получить подписку" "$(back_keyboard)"; return; }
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

  [ ! -s "$TMP" ] && { update_menu "$CHAT" "❌ Серверы не найдены" "$(back_keyboard)"; return; }

  local ROWS=""
  while IFS='	' read -r IDX HOST PORT ENC_REMARK; do
    local REMARK MARK
    REMARK=$(urldecode "$ENC_REMARK")
    [ -z "$REMARK" ] && REMARK="$HOST"
    [ "$HOST" = "$MARK_SEL" ] && MARK="✓ " || MARK=""
    ROWS="${ROWS},[{\"text\":\"${MARK}${REMARK}\",\"callback_data\":\"${CB_PREFIX}${IDX}\"}]"
  done < "$TMP"

  KBD="{\"inline_keyboard\":[${ROWS#,},[{\"text\":\"◀️ Назад\",\"callback_data\":\"failover_settings\"}]]}"
  update_menu "$CHAT" "${TITLE}

${DESC}" "$KBD"
}

h_pref_pick_list() {
  h_failover_pick_list "$1" pref
}

h_backup_pick_list() {
  h_failover_pick_list "$1" backup
}

h_set_preferred() {
  h_set_failover_server "$1" "$2" pref
}

h_set_backup() {
  h_set_failover_server "$1" "$2" backup
}

h_set_failover_server() {
  local CHAT="$1" IDX="$2" MODE="$3"
  local TMP KEY_HOST KEY_PORT KEY_REMARK ICON OK_TITLE
  case "$MODE" in
    backup)
      TMP="/tmp/kox-backup-servers.txt"
      KEY_HOST="KOX_BACKUP_HOST"; KEY_PORT="KOX_BACKUP_PORT"; KEY_REMARK="KOX_BACKUP_REMARK"
      ICON="🛡"; OK_TITLE="Резервный сервер установлен!"
      ;;
    *)
      TMP="/tmp/kox-pref-servers.txt"
      KEY_HOST="KOX_PREFERRED_HOST"; KEY_PORT="KOX_PREFERRED_PORT"; KEY_REMARK="KOX_PREFERRED_REMARK"
      ICON="⭐"; OK_TITLE="Основной сервер установлен!"
      MODE="pref"
      ;;
  esac

  [ ! -f "$TMP" ] && { h_failover_pick_list "$CHAT" "$MODE"; return; }
  local SRV_LINE
  SRV_LINE=$(grep "^${IDX}	" "$TMP" | head -1)
  [ -z "$SRV_LINE" ] && { update_menu "$CHAT" "❌ Сервер не найден" "$(back_keyboard)"; return; }
  local HOST ENC_REMARK REMARK PORT
  HOST=$(printf '%s' "$SRV_LINE" | cut -f2)
  PORT=$(printf '%s' "$SRV_LINE" | cut -f3)
  ENC_REMARK=$(printf '%s' "$SRV_LINE" | cut -f4)
  REMARK=$(urldecode "$ENC_REMARK")
  [ -z "$REMARK" ] && REMARK="$HOST"

  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
  if [ "$MODE" = "backup" ] && [ -n "${KOX_PREFERRED_HOST:-}" ] && [ "$HOST" = "$KOX_PREFERRED_HOST" ]; then
    update_menu "$CHAT" "⚠️ Резервный сервер не может совпадать с основным.

Выберите другой сервер." \
      "$(printf '{"inline_keyboard":[[{"text":"◀️ Назад","callback_data":"backup_pick_list"}]]}')"
    return
  fi
  if [ "$MODE" = "pref" ] && [ -n "${KOX_BACKUP_HOST:-}" ] && [ "$HOST" = "$KOX_BACKUP_HOST" ]; then
    update_menu "$CHAT" "⚠️ Основной сервер не может совпадать с резервным.

Выберите другой сервер." \
      "$(printf '{"inline_keyboard":[[{"text":"◀️ Назад","callback_data":"pref_pick_list"}]]}')"
    return
  fi

  conf_set "$KEY_HOST"   "$HOST"
  conf_set "$KEY_PORT"   "${PORT:-443}"
  conf_set "$KEY_REMARK" "$REMARK"
  rm -f "$TMP"

  update_menu "$CHAT" "${ICON} <b>${OK_TITLE}</b>

<b>${REMARK}</b>
<code>${HOST}</code>" \
    "$(printf '{"inline_keyboard":[[{"text":"◀️ Настройки failover","callback_data":"failover_settings"}]]}')"
}

h_clear_backup() {
  local CHAT="$1"
  conf_set KOX_BACKUP_HOST ""
  conf_set KOX_BACKUP_PORT ""
  conf_set KOX_BACKUP_REMARK ""
  answer_cb "$CB_ID" "Резервный сброшен"
  h_failover_settings "$CHAT"
}

h_failover_time_menu() {
  local CHAT="$1"
  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
  local CUR="${KOX_FAILOVER_MINUTES:-10}"
  KBD=$(jq -cn --arg c "$CUR" '{"inline_keyboard":[
    [{"text":"1 мин","callback_data":"set_ft_1"},
     {"text":"2 мин","callback_data":"set_ft_2"},
     {"text":"3 мин","callback_data":"set_ft_3"}],
    [{"text":"5 мин","callback_data":"set_ft_5"},
     {"text":"10 мин","callback_data":"set_ft_10"},
     {"text":"15 мин","callback_data":"set_ft_15"}],
    [{"text":"20 мин","callback_data":"set_ft_20"},
     {"text":"30 мин","callback_data":"set_ft_30"},
     {"text":"60 мин","callback_data":"set_ft_60"}],
    [{"text":"◀️ Назад","callback_data":"failover_settings"}]
  ]}')
  update_menu "$CHAT" "⏱ <b>Задержка переключения на резервный сервер</b>

Текущее значение: <b>${CUR} мин</b>

Через сколько минут без VPN-туннеля автоматически переключиться на другой сервер?

<i>Рекомендуем 5–10 мин. При 1–2 мин возможны ложные срабатывания.</i>" "$KBD"
}

h_set_failover_time() {
  local CHAT="$1" MINS="$2"
  conf_set KOX_FAILOVER_MINUTES "$MINS"
  answer_cb "$CB_ID" "Задержка: ${MINS} мин ✅"
  h_failover_settings "$CHAT"
}

h_toggle_auto_return() {
  local CHAT="$1"
  [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
  local CUR="${KOX_AUTO_RETURN:-yes}"
  if [ "$CUR" = "yes" ]; then
    conf_set KOX_AUTO_RETURN "no"
    answer_cb "$CB_ID" "Автовозврат выключен"
  else
    conf_set KOX_AUTO_RETURN "yes"
    answer_cb "$CB_ID" "Автовозврат включён ✅"
  fi
  h_failover_settings "$CHAT"
}

h_clean_legacy() {
  local CHAT="$1"
  answer_cb "$CB_ID" "Сканирую роутер..."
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

  FOUND_ANY=false
  REPORT=""
  $FOUND_KVAS  && FOUND_ANY=true && REPORT="${REPORT}❌ Kvass (KVAS)\n"
  $FOUND_SS    && FOUND_ANY=true && REPORT="${REPORT}❌ Shadowsocks (ss-redir)\n"
  $FOUND_HABR  && FOUND_ANY=true && REPORT="${REPORT}❌ Habr SS: ipset/1082/DNS DNAT\n"
  $FOUND_SB    && FOUND_ANY=true && REPORT="${REPORT}❌ sing-box\n"
  $FOUND_IPT   && FOUND_ANY=true && REPORT="${REPORT}❌ Старые iptables (unblock/1082)\n"
  [ -n "$SOCKS_IFACES" ] && FOUND_ANY=true && REPORT="${REPORT}❌ SOCKS-интерфейсы Keenetic: $(printf '%s' "$SOCKS_IFACES" | tr '\n' ' ')\n"

  if ! $FOUND_ANY; then
    update_menu "$CHAT" "✅ <b>Роутер чистый!</b>

Устаревших VPN-решений (Kvass, Shadowsocks, SOCKS) не найдено."
    return
  fi

  KBD='{"inline_keyboard":[[
    {"text":"🗑 Удалить всё найденное","callback_data":"clean_legacy_confirm"},
    {"text":"❌ Отмена","callback_data":"settings"}
  ]]}'

  update_menu "$CHAT" "🔍 <b>Найдено устаревшее ПО:</b>

$(printf '%b' "$REPORT")
Удалить всё и очистить правила?" "$KBD"
}

h_clean_legacy_confirm() {
  local CHAT="$1"
  answer_cb "$CB_ID" "Удаляю..."
  update_menu "$CHAT" "⏳ <b>Выполняю очистку...</b>"

  OUT=$(/opt/bin/kox clean-legacy --force 2>&1 | tail -20)

  update_menu "$CHAT" "✅ <b>Очистка завершена!</b>

<pre>$(printf '%s' "$OUT" | sed 's/\x1B\[[0-9;]*m//g' | tail -10)</pre>

Рекомендуется перезагрузить роутер."
}

h_list_cats() {
  local CHAT="$1"
  send_typing "$CHAT"
  CATS_FILE="${KOX_LISTS_DIR}/categories.json"
  if [ ! -f "$CATS_FILE" ]; then
    mkdir -p "$KOX_LISTS_DIR"
    kox_fetch_list_rel "categories.json" "$CATS_FILE" 10
  fi
  [ ! -f "$CATS_FILE" ] && update_menu "$CHAT" "❌ Не удалось загрузить список категорий" && return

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

  CATS_TEXT=$(printf '%s' "$CATS_TEXT" | sed 's/&/\&amp;/g; s/</\&lt;/g')
  update_page "$CHAT" "Категории" "<p>✓ уже стоит на роутере</p>
<pre>${CATS_TEXT}</pre>" \
    '{"inline_keyboard":[
      [{"text":"Загрузить все","callback_data":"list_load_all","style":"success"}],
      [{"text":"Домены","callback_data":"domains_menu"}]
    ]}'
}

h_list_load_all() {
  local CHAT="$1"
  answer_cb "$CB_ID" "Загружаю списки..."
  update_menu "$CHAT" "⏳ <b>Загружаю все категории...</b>

Это может занять 1–2 минуты."
  OUT=$(/opt/bin/kox list-load all 2>&1 | sed 's/\x1B\[[0-9;]*m//g' | tail -12)
  update_menu "$CHAT" "✅ <b>Списки загружены</b>

<pre>$(printf '%s' "$OUT")</pre>" \
    "$(printf '{"inline_keyboard":[[{"text":"◀️ Домены","callback_data":"domains_menu"}]]}')"
}

# ── Main polling loop ─────────────────────────────────────────────────────────
# Register bot commands on start (shows "/" menu in Telegram)
setup_commands

OFFSET=0
[ -f "$OFFSET_FILE" ] && OFFSET=$(cat "$OFFSET_FILE" 2>/dev/null || echo 0)

while true; do
  # Reload config each cycle
  if [ -f "$KOXCONF" ]; then
    . "$KOXCONF" 2>/dev/null
    ADMIN_ID="${KOX_ADMIN_ID:-}"
    [ -n "$KOX_BOT_TOKEN" ] && API="https://api.telegram.org/bot${KOX_BOT_TOKEN}"
  fi

  RESPONSE=$(tg_curl -m 35 \
    "${API}/getUpdates?offset=${OFFSET}&timeout=30&allowed_updates=%5B%22message%22%2C%22callback_query%22%2C%22widget_query%22%5D")

  # Check for KOX Shield and list updates (throttled internally)
  check_kox_update
  check_lists_update

  [ -z "$RESPONSE" ] && sleep 5 && continue

  if ! echo "$RESPONSE" | jq -e '.ok == true' >/dev/null 2>&1; then
    log "API error: $(echo "$RESPONSE" | jq -r '.description // "?"' 2>/dev/null)"
    sleep 15; continue
  fi

  COUNT=$(echo "$RESPONSE" | jq '.result | length' 2>/dev/null || echo 0)
  [ "$COUNT" = "0" ] && continue

  i=0
  while [ "$i" -lt "$COUNT" ]; do
    UPDATE=$(echo "$RESPONSE" | jq ".result[$i]" 2>/dev/null)
    UPDATE_ID=$(echo "$UPDATE" | jq -r '.update_id')

    IS_CB=0; IS_WQ=0; CB_ID=""; MSG_ID=""; USER_MSG_ID=""
    if echo "$UPDATE" | jq -e '.widget_query' >/dev/null 2>&1; then
      CB_ID=$(echo "$UPDATE"  | jq -r '.widget_query.id')
      FROM_ID=$(echo "$UPDATE" | jq -r '.widget_query.from.id')
      CHAT_ID=$(echo "$UPDATE" | jq -r '.widget_query.chat.id // ""')
      MSG_ID=$(echo "$UPDATE" | jq -r '.widget_query.message_id // ""')
      TEXT=$(echo "$UPDATE"   | jq -r '.widget_query.data // ""')
      IS_WQ=1
      [ -n "$MSG_ID" ] && widget_save "$MSG_ID"
    elif echo "$UPDATE" | jq -e '.callback_query' >/dev/null 2>&1; then
      CB_ID=$(echo "$UPDATE"   | jq -r '.callback_query.id')
      FROM_ID=$(echo "$UPDATE" | jq -r '.callback_query.from.id')
      CHAT_ID=$(echo "$UPDATE" | jq -r '.callback_query.message.chat.id')
      MSG_ID=$(echo "$UPDATE"  | jq -r '.callback_query.message.message_id')
      TEXT=$(echo "$UPDATE"    | jq -r '.callback_query.data // ""')
      IS_CB=1
      # Меняем то сообщение, по которому нажали, а не карточку выше по чату.
      [ -n "$MSG_ID" ] && widget_save "$MSG_ID"
    elif echo "$UPDATE" | jq -e '.message' >/dev/null 2>&1; then
      FROM_ID=$(echo "$UPDATE"    | jq -r '.message.from.id')
      CHAT_ID=$(echo "$UPDATE"    | jq -r '.message.chat.id')
      TEXT=$(echo "$UPDATE"       | jq -r '.message.text // ""')
      USER_MSG_ID=$(echo "$UPDATE"| jq -r '.message.message_id')
    else
      i=$((i+1)); OFFSET=$((UPDATE_ID+1)); printf '%s' "$OFFSET" > "$OFFSET_FILE"; continue
    fi

    log "From=$FROM_ID CB=$IS_CB mid=${MSG_ID:-—} '$(printf '%s' "$TEXT" | cut -c1-40)'"

    # ── No admin: respond to everyone with their ID ────────────────────
    if [ -z "$ADMIN_ID" ]; then
      if [ "$IS_WQ" = "1" ]; then
        api_call "answerWidgetQuery" "$(jq -cn --arg i "$CB_ID" '{widget_query_id:$i,data:"denied"}')" >/dev/null
      fi
      [ "$IS_CB" = "1" ] && answer_cb "$CB_ID" "Настройте администратора"
      # Delete user message for clean chat
      [ -n "$USER_MSG_ID" ] && delete_msg "$CHAT_ID" "$USER_MSG_ID"
      sticky_clear
      update_menu "$CHAT_ID" "⚠️ <b>KOX Shield Bot не настроен</b>

Ваш Telegram ID: <code>${FROM_ID}</code>

Введите на роутере:
<code>kox admin set ${FROM_ID}</code>

После этого бот будет отвечать только вам." \
        '{"inline_keyboard":[]}'
      i=$((i+1)); OFFSET=$((UPDATE_ID+1)); printf '%s' "$OFFSET" > "$OFFSET_FILE"; continue
    fi

    # ── Admin-only ────────────────────────────────────────────────────────
    if [ "$FROM_ID" != "$ADMIN_ID" ]; then
      log "Ignored non-admin $FROM_ID"
      if [ "$IS_WQ" = "1" ]; then
        api_call "answerWidgetQuery" "$(jq -cn --arg i "$CB_ID" '{widget_query_id:$i,data:"denied"}')" >/dev/null
      fi
      i=$((i+1)); OFFSET=$((UPDATE_ID+1)); printf '%s' "$OFFSET" > "$OFFSET_FILE"; continue
    fi

    # Виджету нужно ответить сразу, долгую работу делаем после.
    if [ "$IS_WQ" = "1" ]; then
      api_call "answerWidgetQuery" "$(jq -cn --arg i "$CB_ID" '{widget_query_id:$i,data:"ok"}')" >/dev/null
      if [ "$TEXT" = "status" ] || [ "$TEXT" = "ping" ]; then
        widget_refresh "$CHAT_ID"
        i=$((i+1)); OFFSET=$((UPDATE_ID+1)); printf '%s' "$OFFSET" > "$OFFSET_FILE"; continue
      fi
    fi

    # ── ACK callback ──────────────────────────────────────────────────────
    [ "$IS_CB" = "1" ] && answer_cb "$CB_ID" "⏳"

    # ── Delete user text messages for clean chat ──────────────────────────
    [ "$IS_CB" = "0" ] && [ -n "$USER_MSG_ID" ] && delete_msg "$CHAT_ID" "$USER_MSG_ID"

    # ── Wait for domain/IP input ──────────────────────────────────────────
    if [ "$IS_CB" = "0" ] && [ -f "$WAIT_FILE" ]; then
      WAIT_DATA=$(cat "$WAIT_FILE")
      WAIT_CMD=$(printf '%s' "$WAIT_DATA" | cut -d'|' -f1)
      WAIT_CHAT=$(printf '%s' "$WAIT_DATA" | cut -d'|' -f2)
      if [ "$CHAT_ID" = "$WAIT_CHAT" ] && [ -n "$TEXT" ] \
          && ! printf '%s' "$TEXT" | grep -q '^/'; then
        rm -f "$WAIT_FILE"
        case "$WAIT_CMD" in
          add)    h_add_domain   "$CHAT_ID" "$TEXT" ;;
          del)    h_del_domain   "$CHAT_ID" "$TEXT" ;;
          check)  h_check_domain "$CHAT_ID" "$TEXT" ;;
          add_ip) h_add_ip       "$CHAT_ID" "$TEXT" ;;
          del_ip) h_del_ip       "$CHAT_ID" "$TEXT" ;;
        esac
        i=$((i+1)); OFFSET=$((UPDATE_ID+1)); printf '%s' "$OFFSET" > "$OFFSET_FILE"; continue
      fi
    fi

    # ── Command dispatch ──────────────────────────────────────────────────
    CMD=$(printf '%s' "$TEXT" | awk '{print $1}')
    ARG=$(printf '%s' "$TEXT" | sed 's/^[^ ]* *//')

    case "$CMD" in
      # Navigation — /start always sends a FRESH message (clears stale sticky)
      /start)
        sticky_clear
        h_widget_home "$CHAT_ID" fresh
        ;;
      /menu|menu)
        rm -f "$WAIT_FILE"
        h_widget_home "$CHAT_ID"
        ;;

      # Info
      status)            h_widget_home  "$CHAT_ID" ;;
      status_full|/status) h_status     "$CHAT_ID" ;;
      server|/server)    h_servers_menu "$CHAT_ID" ;;
      servers_menu)      h_servers_menu "$CHAT_ID" ;;
      switch_list)       h_switch_list  "$CHAT_ID" ;;
      stats|/stats)      h_stats        "$CHAT_ID" ;;
      test_config)       h_test         "$CHAT_ID" ;;

      # VPN control
      do_on)             h_on      "$CHAT_ID" ;;
      confirm_off)
        update_menu "$CHAT_ID" \
          "⚠️ <b>Выключить VPN?</b>

Трафик пойдёт напрямую, сайты с умным шифрованием станут недоступны." \
          "$(confirm_keyboard off)"
        ;;
      do_off)            h_off     "$CHAT_ID" ;;
      /on)               h_on      "$CHAT_ID" ;;
      /off)              h_off     "$CHAT_ID" ;;

      confirm_restart)
        update_menu "$CHAT_ID" \
          "⚠️ <b>Перезапустить VPN?</b>

Xray + Hysteria2 (если активен) — перерыв ~2–3 сек." \
          "$(confirm_keyboard restart)"
        ;;
      do_restart)        h_restart "$CHAT_ID" ;;
      /restart)          h_restart "$CHAT_ID" ;;

      # Domains
      list|/list)        h_list       "$CHAT_ID" ;;
      list_ip)           h_list_ip    "$CHAT_ID" ;;
      log|/log)          h_log        "$CHAT_ID" ;;

      prompt_add)
        printf '%s' "add|${CHAT_ID}" > "$WAIT_FILE"
        update_menu "$CHAT_ID" \
          "➕ <b>Добавить домен в туннель</b>

Введите домен (например: <code>example.com</code>):" \
          "$(back_keyboard)"
        ;;
      prompt_del)
        printf '%s' "del|${CHAT_ID}" > "$WAIT_FILE"
        update_menu "$CHAT_ID" "➖ <b>Удалить домен</b>

Введите домен для удаления из туннеля:" "$(back_keyboard)"
        ;;
      prompt_check)
        printf '%s' "check|${CHAT_ID}" > "$WAIT_FILE"
        update_menu "$CHAT_ID" "🔍 <b>Проверить маршрут</b>

Введите домен для проверки:" "$(back_keyboard)"
        ;;
      prompt_add_ip)
        printf '%s' "add_ip|${CHAT_ID}" > "$WAIT_FILE"
        update_menu "$CHAT_ID" \
          "➕ <b>Добавить IP/подсеть</b>

Введите IP или CIDR (например: <code>1.2.3.0/24</code>):" \
          "$(back_keyboard)"
        ;;
      prompt_del_ip)
        printf '%s' "del_ip|${CHAT_ID}" > "$WAIT_FILE"
        update_menu "$CHAT_ID" \
          "➖ <b>Удалить IP/подсеть</b>

Введите IP или CIDR для удаления:" \
          "$(back_keyboard)"
        ;;

      add|/add)
        if [ -n "$ARG" ]; then h_add_domain "$CHAT_ID" "$ARG"
        else
          printf '%s' "add|${CHAT_ID}" > "$WAIT_FILE"
          update_menu "$CHAT_ID" "➕ Введите домен для добавления:" "$(back_keyboard)"
        fi ;;
      del|/del)
        if [ -n "$ARG" ]; then h_del_domain "$CHAT_ID" "$ARG"
        else
          printf '%s' "del|${CHAT_ID}" > "$WAIT_FILE"
          update_menu "$CHAT_ID" "➖ Введите домен для удаления:" "$(back_keyboard)"
        fi ;;
      check|/check)
        if [ -n "$ARG" ]; then h_check_domain "$CHAT_ID" "$ARG"
        else
          printf '%s' "check|${CHAT_ID}" > "$WAIT_FILE"
          update_menu "$CHAT_ID" "🔍 Введите домен для проверки:" "$(back_keyboard)"
        fi ;;

      # Submenus
      domains_menu)
        update_page "$CHAT_ID" "Домены" "" "$(domains_keyboard)" ;;
      tools_menu)
        update_page "$CHAT_ID" "Инструменты" "" "$(tools_keyboard)" ;;
      more_menu)
        update_page "$CHAT_ID" "Ещё" "" \
          '{"inline_keyboard":[
            [{"text":"Статус","callback_data":"status_full","style":"primary"},{"text":"Настройки","callback_data":"settings"}],
            [{"text":"Инструменты","callback_data":"tools_menu"},{"text":"Помощь","callback_data":"help"}]
          ]}' ;;

      # Settings screen
      /settings|settings)    h_settings          "$CHAT_ID" ;;
      settings_advanced)     h_settings_advanced "$CHAT_ID" ;;
      backup_menu)           h_backup_menu       "$CHAT_ID" ;;
      failover_settings)     h_failover_settings "$CHAT_ID" ;;
      pref_pick_list)        h_pref_pick_list    "$CHAT_ID" ;;
      backup_pick_list)      h_backup_pick_list  "$CHAT_ID" ;;
      clear_backup)          h_clear_backup      "$CHAT_ID" ;;
      failover_time_menu)    h_failover_time_menu "$CHAT_ID" ;;
      toggle_auto_return)    h_toggle_auto_return "$CHAT_ID" ;;
      set_pref_*)
        PREF_IDX=$(printf '%s' "$CMD" | sed 's/set_pref_//')
        h_set_preferred "$CHAT_ID" "$PREF_IDX" ;;
      set_backup_*)
        BACK_IDX=$(printf '%s' "$CMD" | sed 's/set_backup_//')
        h_set_backup "$CHAT_ID" "$BACK_IDX" ;;
      set_ft_*)
        FT_MINS=$(printf '%s' "$CMD" | sed 's/set_ft_//')
        h_set_failover_time "$CHAT_ID" "$FT_MINS" ;;

      toggle_auto_upg)
        [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
        if [ "${KOX_AUTO_UPGRADE:-no}" = "yes" ]; then conf_set KOX_AUTO_UPGRADE no
        else conf_set KOX_AUTO_UPGRADE yes; fi
        h_settings_advanced "$CHAT_ID" ;;
      toggle_auto_lst)
        [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
        if [ "${KOX_AUTO_LIST_UPDATE:-no}" = "yes" ]; then conf_set KOX_AUTO_LIST_UPDATE no
        else conf_set KOX_AUTO_LIST_UPDATE yes; fi
        h_settings_advanced "$CHAT_ID" ;;
      toggle_notify_upg)
        [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
        if [ "${KOX_UPGRADE_NOTIFY:-yes}" = "yes" ]; then upgrade_disable_notify
        else upgrade_enable_notify; fi
        h_settings_advanced "$CHAT_ID" ;;
      toggle_notify_lst)
        [ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
        if [ "${KOX_LIST_NOTIFY:-yes}" = "yes" ]; then lists_disable_notify
        else lists_enable_notify; fi
        h_settings_advanced "$CHAT_ID" ;;

      # Server switching
      srv_already_active)
        [ -n "$CB_ID" ] && api_call "answerCallbackQuery" \
          "{\"callback_query_id\":\"${CB_ID}\",\"text\":\"✅ Уже подключено к этому серверу\"}" >/dev/null 2>&1
        ;;
      switch_srv_*)
        SRV_IDX=$(printf '%s' "$CMD" | sed 's/switch_srv_//')
        h_do_switch "$CHAT_ID" "$SRV_IDX"
        ;;

      # Set subscription URL manually
      /sub)
        if [ -n "$ARG" ]; then
          conf_set KOX_SUB_URL "$ARG"
          update_menu "$CHAT_ID" "✅ <b>URL подписки сохранён:</b>
<code>${ARG}</code>

Теперь доступно переключение серверов." "$(main_keyboard)"
        else
          update_menu "$CHAT_ID" "Использование: <code>/sub https://...</code>" "$(back_keyboard)"
        fi
        ;;

      # Legacy cleanup
      clean_legacy)         h_clean_legacy "$CHAT_ID" ;;
      clean_legacy_confirm) h_clean_legacy_confirm "$CHAT_ID" ;;

      # KOX upgrade notification callbacks
      kox_do_upgrade)  h_kox_do_upgrade "$CHAT_ID" ;;
      kox_snooze_upgrade_1)
        upgrade_set_snooze 1
        api_call "answerCallbackQuery" "{\"callback_query_id\":\"${CB_ID}\",\"text\":\"⏰ Напомним завтра\"}" >/dev/null 2>&1
        update_menu "$CHAT_ID" "⏰ <b>Напомним об обновлении KOX завтра</b>" ;;
      kox_snooze_upgrade_30)
        upgrade_set_snooze 30
        api_call "answerCallbackQuery" "{\"callback_query_id\":\"${CB_ID}\",\"text\":\"📅 Напомним через месяц\"}" >/dev/null 2>&1
        update_menu "$CHAT_ID" "📅 <b>Отложено на 30 дней</b>" ;;
      kox_upgrade_notify_off)
        upgrade_disable_notify
        api_call "answerCallbackQuery" "{\"callback_query_id\":\"${CB_ID}\",\"text\":\"🔕 Уведомления отключены\"}" >/dev/null 2>&1
        update_menu "$CHAT_ID" "🔕 <b>Уведомления об обновлении KOX отключены</b>

Включить: <code>/settings</code> → Уведомления KOX" ;;

      # Lists management
      /listcats|listcats) h_list_cats "$CHAT_ID" ;;
      list_load_all)       h_list_load_all "$CHAT_ID" ;;
      /listupdate|listupdate) h_lists_update "$CHAT_ID" ;;

      lists_do_update)
        h_lists_update "$CHAT_ID" ;;
      lists_apply_xray)
        send_typing "$CHAT_ID"
        /opt/bin/kox list-update >/dev/null 2>&1 &
        update_menu "$CHAT_ID" "⚡ <b>Применяю обновления...</b>

Xray перезапустится через несколько секунд." ;;

      lists_load_all)
        send_typing "$CHAT_ID"
        update_menu "$CHAT_ID" "⏳ <b>Загружаю все категории...</b>

Это займёт ~30 секунд..."
        /opt/bin/kox list-load all >> /opt/var/log/kox-bot.log 2>&1 &
        sleep 5
        LOADED=$(cat "${KOX_LISTS_DIR}/kox-lists-loaded.conf" 2>/dev/null | grep -v '^$' | wc -l | tr -d ' ')
        update_menu "$CHAT_ID" "✅ <b>Загружено ${LOADED} категорий!</b>

Все домены добавлены в туннель. Xray перезапущен." ;;
      lists_snooze_1)
        lists_set_snooze 1
        api_call "answerCallbackQuery" "{\"callback_query_id\":\"${CB_ID}\",\"text\":\"⏰ Напомним завтра\"}" >/dev/null 2>&1
        update_menu "$CHAT_ID" "⏰ <b>Отложено на 1 день</b>" ;;
      lists_snooze_30)
        lists_set_snooze 30
        api_call "answerCallbackQuery" "{\"callback_query_id\":\"${CB_ID}\",\"text\":\"📅 Напомним через месяц\"}" >/dev/null 2>&1
        update_menu "$CHAT_ID" "📅 <b>Отложено на 30 дней</b>" ;;
      lists_disable_notify)
        lists_disable_notify
        api_call "answerCallbackQuery" "{\"callback_query_id\":\"${CB_ID}\",\"text\":\"🔕 Уведомления отключены\"}" >/dev/null 2>&1
        update_menu "$CHAT_ID" "🔕 <b>Уведомления о списках отключены</b>

Включить: <code>/settings</code>" ;;
      /listnotify)
        if [ "$ARG" = "on" ]; then lists_enable_notify
          update_menu "$CHAT_ID" "🔔 <b>Уведомления о списках включены</b>"
        elif [ "$ARG" = "off" ]; then lists_disable_notify
          update_menu "$CHAT_ID" "🔕 <b>Уведомления о списках отключены</b>"
        else
          update_menu "$CHAT_ID" "Использование: <code>/listnotify on</code> или <code>/listnotify off</code>"
        fi ;;

      # Maintenance
      do_backup)         h_backup   "$CHAT_ID" ;;
      do_fix_nat)        h_fix_nat  "$CHAT_ID" ;;
      do_update_sub)     h_update_sub "$CHAT_ID" ;;
      watchdog_log)      h_watchdog_log "$CHAT_ID" ;;
      restore_list)      h_restore_list "$CHAT_ID" ;;
      confirm_switch_auto)
        update_menu "$CHAT_ID" \
          "⚠️ <b>Запустить auto-failover?</b>

Текущий сервер будет заменён на первый рабочий (резервный — если задан в настройках)." \
          "$(confirm_keyboard switch_auto)"
        ;;
      do_switch_auto)    h_switch_auto "$CHAT_ID" ;;
      restore_*)
        REST_IDX=$(printf '%s' "$CMD" | sed 's/restore_//')
        h_do_restore "$CHAT_ID" "$REST_IDX" ;;
      confirm_clearlog)
        update_menu "$CHAT_ID" \
          "⚠️ <b>Очистить все логи?</b>

Будут обнулены: xray-err.log, xray-acc.log, kox-bot.log" \
          "$(confirm_keyboard clearlog)"
        ;;
      do_clearlog)       h_clearlog "$CHAT_ID" ;;

      help|/help)        h_help     "$CHAT_ID" ;;

      # Update now (direct command without waiting for notification)
      /update)
        sticky_clear
        h_kox_do_upgrade "$CHAT_ID"
        ;;

      # "Back to menu" from confirm/prompt screens
      menu)
        rm -f "$WAIT_FILE"
        h_widget_home "$CHAT_ID"
        ;;

      *)
        update_menu "$CHAT_ID" "❓ Используйте кнопки меню:" "$(main_keyboard)"
        ;;
    esac

    i=$((i+1)); OFFSET=$((UPDATE_ID+1)); printf '%s' "$OFFSET" > "$OFFSET_FILE"
  done
done

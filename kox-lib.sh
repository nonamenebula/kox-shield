#!/bin/sh
# KOX Shield — shared library (URI, validation, kox.conf helpers)
# Sourced by: kox-cli.sh, kox-bot.sh, kox-watchdog.sh

KOX_URI_GREP='^(vless|hysteria2|hy2)://'
KOX_RELAY_HOST="${KOX_RELAY_HOST:-kox.nonamenebula.ru}"
KOX_CDN_IP="${KOX_CDN_IP:-85.193.85.99}"
KOX_CDN="${KOX_CDN:-https://kox.nonamenebula.ru/static/kox-shield}"
GITHUB_RAW="${GITHUB_RAW:-https://raw.githubusercontent.com/nonamenebula/kox-shield/main}"
KOX_LISTS_CDN="${KOX_LISTS_CDN:-${KOX_CDN}/lists}"
GITHUB_LISTS="${GITHUB_LISTS:-${GITHUB_RAW}/lists}"

# Скачать URL → файл (IPv4, CA bundle). Для скриптов и списков доменов.
kox_fetch_url_to_file() {
  _url="$1"
  _dest="$2"
  _max="${3:-30}"
  _curl=""
  if [ -x /opt/bin/curl ]; then _curl=/opt/bin/curl
  elif command -v curl >/dev/null 2>&1; then _curl=curl
  fi
  _ca="${CURL_CA_BUNDLE:-}"
  [ -z "$_ca" ] && [ -f /opt/etc/ssl/certs/ca-certificates.crt ] && _ca=/opt/etc/ssl/certs/ca-certificates.crt

  _try_curl() {
    [ -n "$_curl" ] || return 1
    if [ -n "$_ca" ] && "$_curl" -fsSL -4 --max-time "$_max" --cacert "$_ca" "$1" -o "$_dest" 2>/dev/null && [ -s "$_dest" ]; then
      return 0
    fi
    if "$_curl" -fsSL -4 --max-time "$_max" "$1" -o "$_dest" 2>/dev/null && [ -s "$_dest" ]; then
      return 0
    fi
    if "$_curl" -fsSL --max-time "$_max" "$1" -o "$_dest" 2>/dev/null && [ -s "$_dest" ]; then
      return 0
    fi
    return 1
  }

  _try_wget() {
    case "$1" in
      https://*) return 1 ;;
    esac
    if [ -x /opt/bin/wget ]; then
      /opt/bin/wget -qO "$_dest" -4 -T "$_max" "$1" 2>/dev/null && [ -s "$_dest" ] && return 0
    fi
    return 1
  }

  _try_cdn_ip() {
    case "$_url" in
      https://kox.nonamenebula.ru/*|http://kox.nonamenebula.ru/*)
        _path=${_url#*kox.nonamenebula.ru}
        ;;
      *) return 1 ;;
    esac
    [ -n "$_curl" ] || return 1
    if [ -n "$_ca" ] && "$_curl" -fsSL -4 --max-time "$_max" --cacert "$_ca" \
        -H "Host: kox.nonamenebula.ru" --resolve "kox.nonamenebula.ru:443:${KOX_CDN_IP}" \
        "https://kox.nonamenebula.ru${_path}" -o "$_dest" 2>/dev/null && [ -s "$_dest" ]; then
      return 0
    fi
    return 1
  }

  _try_curl "$_url" && return 0
  _try_cdn_ip && return 0
  _try_wget "$_url" && return 0
  return 1
}

# Файл из lists/ (categories.json, youtube.txt, LISTS_VERSION, …).
# Сначала CDN (без кэша raw.githubusercontent.com), затем GitHub.
kox_fetch_list_rel() {
  _rel="$1"
  _dest="$2"
  _max="${3:-25}"
  kox_fetch_url_to_file "${KOX_LISTS_CDN}/${_rel}" "$_dest" "$_max" && return 0
  kox_fetch_url_to_file "${GITHUB_LISTS}/${_rel}" "$_dest" "$_max" && return 0
  return 1
}

kox_fetch_list_text() {
  _rel="$1"
  _max="${2:-15}"
  _tmp="/tmp/kox-list-fetch.$$"
  if kox_fetch_list_rel "$_rel" "$_tmp" "$_max"; then
    cat "$_tmp"
    rm -f "$_tmp"
    return 0
  fi
  rm -f "$_tmp"
  return 1
}

# Файл из корня репозитория (kox-cli.sh, VERSION, …).
# Сначала GitHub, при недоступности — зеркало KOX CDN.
kox_fetch_repo_file() {
  _rel="$1"
  _dest="$2"
  _max="${3:-30}"
  kox_fetch_url_to_file "${GITHUB_RAW}/${_rel}" "$_dest" "$_max" && return 0
  kox_fetch_url_to_file "${KOX_CDN}/${_rel}" "$_dest" "$_max" && return 0
  return 1
}

# VERSION / CHANGELOG — сначала CDN (быстро), затем GitHub (короткий таймаут).
kox_fetch_repo_meta() {
  _rel="$1"
  _dest="$2"
  _max="${3:-12}"
  kox_fetch_url_to_file "${KOX_CDN}/${_rel}" "$_dest" "$_max" && return 0
  kox_fetch_url_to_file "${GITHUB_RAW}/${_rel}" "$_dest" 8 && return 0
  return 1
}

# Скрипты при kox upgrade — CDN первым (быстро), GitHub fallback 6 с.
kox_fetch_repo_upgrade() {
  _rel="$1"
  _dest="$2"
  kox_fetch_url_to_file "${KOX_CDN}/${_rel}" "$_dest" 12 && return 0
  kox_fetch_url_to_file "${GITHUB_RAW}/${_rel}" "$_dest" 6 && return 0
  return 1
}

# curl + ca-certificates (BusyBox wget не умеет https://).
kox_ensure_https_tools() {
  if [ -x /opt/bin/opkg ]; then
    command -v curl >/dev/null 2>&1 || [ -x /opt/bin/curl ] || \
      /opt/bin/opkg install curl >/dev/null 2>&1
    /opt/bin/opkg list-installed 2>/dev/null | grep -q '^ca-certificates ' || \
      /opt/bin/opkg install ca-certificates >/dev/null 2>&1
  fi
  if [ -f /opt/etc/ssl/certs/ca-certificates.crt ]; then
    export CURL_CA_BUNDLE=/opt/etc/ssl/certs/ca-certificates.crt
  fi
}

KOX_BYPASS_IPS_FILE="${KOX_BYPASS_IPS_FILE:-/opt/etc/xray/bypass-ips.txt}"
KOX_BYPASS_IPS_AUTO="${KOX_BYPASS_IPS_AUTO:-/opt/etc/xray/bypass-ips.auto}"
KOX_BYPASS_IPS_SUB="${KOX_BYPASS_IPS_SUB:-/opt/etc/xray/bypass-ips.sub}"
KOX_BYPASS_SUB_STAMP="${KOX_BYPASS_SUB_STAMP:-/tmp/kox-bypass-sub.stamp}"
KOX_BYPASS_SUB_INTERVAL="${KOX_BYPASS_SUB_INTERVAL:-900}"
KOX_BYPASS_LAN_FILE="${KOX_BYPASS_LAN_FILE:-/opt/etc/xray/bypass-lan.txt}"
KOX_BYPASS_MARKER="192.0.2.254/32"

# Активен ли QUIC-блок (UDP/443 → DROP на LAN).
kox_quic_block_active() {
  iptables -t mangle -C PREROUTING -i br0 -j KOX_QUIC 2>/dev/null && return 0
  iptables -t mangle -C PREROUTING -i br0 -p udp --dport 443 -j DROP 2>/dev/null && return 0
  ip6tables -t mangle -C PREROUTING -i br0 -j KOX_QUIC 2>/dev/null && return 0
  ip6tables -t mangle -C PREROUTING -i br0 -p udp --dport 443 -j DROP 2>/dev/null && return 0
  return 1
}

# Отдельный UDP-вход 10810 (TPROXY). TCP 10808 не трогаем — иначе ноут зависает.
kox_xray_ensure_udp_inbound() {
  _conf="${1:-/opt/etc/xray/config.json}"
  [ -f "$_conf" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  _need=0
  jq -e '.inbounds[] | select(.tag=="kox-tproxy-udp" and .port==10810 and .streamSettings.sockopt.tproxy=="tproxy")' "$_conf" >/dev/null 2>&1 || _need=1
  jq -e '.routing.rules[] | select(.inboundTag != null and (.inboundTag | index("kox-tproxy-udp")) and .outboundTag=="kox-proxy")' "$_conf" >/dev/null 2>&1 || _need=1
  jq -e '.inbounds[] | select(.port==10808 or .tag=="kox-transparent") | .streamSettings.sockopt.tproxy' "$_conf" >/dev/null 2>&1 && _need=1
  [ "$_need" = "0" ] && return 0
  _tmp="${_conf}.udp.$$"
  jq '
    (.inbounds[] | select(.port==10808 or .tag=="kox-transparent")) |= (del(.streamSettings))
    | .inbounds |= (map(select(.tag != "kox-tproxy-udp")) + [{
        tag: "kox-tproxy-udp",
        listen: "0.0.0.0",
        port: 10810,
        protocol: "dokodemo-door",
        settings: {network: "udp", followRedirect: true},
        streamSettings: {sockopt: {tproxy: "tproxy"}},
        sniffing: {enabled: true, destOverride: ["quic"]}
      }])
    | .routing.rules |= (
        map(select(.inboundTag == null or (.inboundTag | index("kox-tproxy-udp") | not)))
        | . as $rules
        | (
            $rules
            | to_entries
            | map(select(.value.network=="udp" and (.value.port|not) and (.value.inboundTag|not)))
            | .[0].key
          ) as $i
        | if $i != null then
            $rules[:$i] + [{"type":"field","inboundTag":["kox-tproxy-udp"],"outboundTag":"kox-proxy"}] + $rules[$i:]
          else
            $rules + [{"type":"field","inboundTag":["kox-tproxy-udp"],"outboundTag":"kox-proxy"}]
          end
      )
  ' "$_conf" > "$_tmp" 2>/dev/null || { rm -f "$_tmp"; return 1; }
  jq -e . "$_tmp" >/dev/null 2>&1 || { rm -f "$_tmp"; return 1; }
  mv "$_tmp" "$_conf"
  return 2
}

# TCP-вход 10811: весь трафик выбранного LAN-адреса в туннель.
# Загрузки игр PS (домены ниже) с этого входа идут напрямую, с российского адреса.
kox_xray_ensure_full_inbound() {
  _conf="${1:-/opt/etc/xray/config.json}"
  [ -f "$_conf" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  _need=0
  jq -e '.inbounds[] | select(.tag=="kox-full" and .port==10811)' "$_conf" >/dev/null 2>&1 || _need=1
  jq -e '.routing.rules[] | select(.inboundTag != null and (.inboundTag | index("kox-full")) and .outboundTag=="kox-proxy")' "$_conf" >/dev/null 2>&1 || _need=1
  jq -e '.routing.rules[] | select(.inboundTag != null and (.inboundTag | index("kox-full")) and .outboundTag=="direct" and (.domain[]? | index("dl.playstation.net")))' "$_conf" >/dev/null 2>&1 || _need=1
  [ "$_need" = "0" ] && return 0
  _tmp="${_conf}.full.$$"
  jq '
    .inbounds |= (map(select(.tag != "kox-full")) + [{
        tag: "kox-full",
        listen: "0.0.0.0",
        port: 10811,
        protocol: "dokodemo-door",
        settings: {network: "tcp", followRedirect: true},
        sniffing: {enabled: true, destOverride: ["http","tls"]}
      }])
    | .routing.rules |= (
        map(select(.inboundTag == null or (.inboundTag | index("kox-full") | not)))
        | . as $rules
        | (
            $rules
            | to_entries
            | map(select(.value.outboundTag=="direct" and .value.ip != null and (.value.inboundTag | not)))
            | .[-1].key
          ) as $i
        | [
            {"type":"field","inboundTag":["kox-full"],"domain":["domain:dl.playstation.net","domain:update.playstation.net","domain:psndl.net"],"outboundTag":"direct"},
            {"type":"field","inboundTag":["kox-full"],"outboundTag":"kox-proxy"}
          ] as $full
        | if $i != null then
            $rules[:($i + 1)] + $full + $rules[($i + 1):]
          else
            $full + $rules
          end
      )
  ' "$_conf" > "$_tmp" 2>/dev/null || { rm -f "$_tmp"; return 1; }
  jq -e . "$_tmp" >/dev/null 2>&1 || { rm -f "$_tmp"; return 1; }
  mv "$_tmp" "$_conf"
  return 2
}

kox_udp_tproxy_active() {
  iptables -t mangle -C PREROUTING -i br0 -j KOX_UDP 2>/dev/null || return 1
  iptables -t mangle -L KOX_UDP -n 2>/dev/null | grep -q TPROXY
}

# Игровые TCP-порты → kox-proxy. Только Supercell 9339.
# CODM лобби/матч по UDP должен идти напрямую (иначе таймаут, нет игроков).
KOX_GAME_TCP_PORTS="9339"
kox_xray_ensure_game_ports() {
  _conf="${1:-/opt/etc/xray/config.json}"
  [ -f "$_conf" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  jq -e --arg p "$KOX_GAME_TCP_PORTS" \
    '.routing.rules[] | select((.port|tostring)==$p and .outboundTag=="kox-proxy")' \
    "$_conf" >/dev/null 2>&1 && return 0
  _tmp="${_conf}.game.$$"
  jq --arg p "$KOX_GAME_TCP_PORTS" '
    .routing.rules |= (
      map(select((.port|tostring) != "9339" and (.port|tostring) != $p
        and (.port|tostring) != "9339,65010,65050"))
      | . as $rules
      | (
          $rules
          | to_entries
          | map(select(.value.network=="tcp" and (.value.port|not) and (.value.inboundTag|not)))
          | .[0].key
        ) as $i
      | if $i != null then
          $rules[:$i] + [{"type":"field","network":"tcp","port":$p,"outboundTag":"kox-proxy"}] + $rules[$i:]
        else
          $rules + [{"type":"field","network":"tcp","port":$p,"outboundTag":"kox-proxy"}]
        end
    )
  ' "$_conf" > "$_tmp" 2>/dev/null || { rm -f "$_tmp"; return 1; }
  jq -e . "$_tmp" >/dev/null 2>&1 || { rm -f "$_tmp"; return 1; }
  mv "$_tmp" "$_conf"
  return 2
}

# Скачать и установить 99-kox-nat.sh (CDN / GitHub).
kox_install_nat_script() {
  _dest="/opt/etc/ndm/netfilter.d/99-kox-nat.sh"
  mkdir -p /opt/etc/ndm/netfilter.d
  if kox_fetch_repo_upgrade "99-kox-nat.sh" "$_dest" 12 && [ -s "$_dest" ]; then
    chmod +x "$_dest"
    return 0
  fi
  return 1
}

# Есть ли REDIRECT на 10808 в XRAY_REDIRECT (иначе WiFi-клиенты без VPN).
kox_nat_redirect_ok() {
  iptables -w -t nat -L XRAY_REDIRECT -n 2>/dev/null | grep -q 'redir ports 10808' \
    && iptables -w -t nat -C PREROUTING -i br0 -p tcp -j XRAY_REDIRECT >/dev/null 2>&1
}

# switch-auto включён? (0 или >=999 = выкл)
kox_failover_enabled() {
  _fm="${1:-}"
  if [ -z "$_fm" ] && [ -f /opt/etc/xray/kox.conf ]; then
    # shellcheck disable=SC1091
    kox_conf_load /opt/etc/xray/kox.conf 2>/dev/null
    _fm="${KOX_FAILOVER_MINUTES:-10}"
  fi
  _fm="${_fm:-10}"
  case "$_fm" in
    0|off|OFF|disabled|DISABLED) return 1 ;;
  esac
  [ "$_fm" -ge 999 ] 2>/dev/null && return 1
  return 0
}

# Применить NAT + QUIC-блок (IPv4 и IPv6), с проверкой REDIRECT.
# Dedicated loopback SOCKS for DoH in VLESS mode, never the selective 10809.
kox_xray_ensure_dns_inbound() {
  local conf tmp
  conf=$1
  [ -x /opt/sbin/kox-dnsd ] || return 0
  jq -e '.inbounds[] | select(.tag=="kox-dns-vpn" or .port==10812)' "$conf" >/dev/null 2>&1 && return 0
  tmp="$conf.dns.$$.json"
  jq '(.inbounds += [{"tag":"kox-dns-vpn","listen":"127.0.0.1","port":10812,"protocol":"socks","settings":{"auth":"noauth","udp":false}}])
    | .routing.rules |= ([{"type":"field","inboundTag":["kox-dns-vpn"],"outboundTag":"kox-proxy"}] + .)' "$conf" > "$tmp" &&
    /opt/sbin/xray -test -config "$tmp" >/dev/null 2>&1 &&
    mv "$tmp" "$conf" && return 2
  rm -f "$tmp"
  return 1
}

kox_apply_nat_rules() {
  _nat="/opt/etc/ndm/netfilter.d/99-kox-nat.sh"
  [ -f "$_nat" ] || return 1
  _xray_need=0
  kox_xray_ensure_dns_inbound /opt/etc/xray/config.json
  [ "$?" = "2" ] && _xray_need=1
  if type kox_xray_ensure_udp_inbound >/dev/null 2>&1; then
    kox_xray_ensure_udp_inbound /opt/etc/xray/config.json
    [ "$?" = "2" ] && _xray_need=1
  fi
  if type kox_xray_ensure_full_inbound >/dev/null 2>&1; then
    kox_xray_ensure_full_inbound /opt/etc/xray/config.json
    [ "$?" = "2" ] && _xray_need=1
  fi
  if type kox_xray_ensure_game_ports >/dev/null 2>&1; then
    kox_xray_ensure_game_ports /opt/etc/xray/config.json
    [ "$?" = "2" ] && _xray_need=1
  fi
  if [ "$_xray_need" = "1" ]; then
    ulimit -n 65535 2>/dev/null || true
    /opt/etc/init.d/S24xray restart >/dev/null 2>&1 || true
    _w=0
    while [ "$_w" -lt 12 ]; do
      netstat -ln 2>/dev/null | grep -q ':10808 ' && break
      sleep 1
      _w=$((_w + 1))
    done
  fi
  _try=0
  while [ "$_try" -lt 3 ]; do
    sh "$_nat" 2>/dev/null || true
    sh "$_nat" ip6tables 2>/dev/null || true
    kox_nat_redirect_ok && return 0
    _try=$((_try + 1))
    sleep 1
  done
  return 1
}

# Снять NAT Xray + QUIC-блок (при падении Xray / kox off).
kox_iptables_remove_quic_block() {
  iptables  -t mangle -D PREROUTING -i br0 -j KOX_QUIC 2>/dev/null || true
  iptables  -t mangle -F KOX_QUIC 2>/dev/null || true
  iptables  -t mangle -X KOX_QUIC 2>/dev/null || true
  iptables  -t mangle -D PREROUTING -i br0 -p udp --dport 443 -j DROP 2>/dev/null || true
  iptables  -t mangle -D PREROUTING -i br0 -j KOX_UDP 2>/dev/null || true
  iptables  -t mangle -D PREROUTING -i br0 -p udp -m socket -j KOX_DIVERT 2>/dev/null || true
  iptables  -t mangle -F KOX_UDP 2>/dev/null || true
  iptables  -t mangle -X KOX_UDP 2>/dev/null || true
  iptables  -t mangle -F KOX_DIVERT 2>/dev/null || true
  iptables  -t mangle -X KOX_DIVERT 2>/dev/null || true
  ip6tables -t mangle -D PREROUTING -i br0 -j KOX_QUIC 2>/dev/null || true
  ip6tables -t mangle -F KOX_QUIC 2>/dev/null || true
  ip6tables -t mangle -X KOX_QUIC 2>/dev/null || true
  ip6tables -t mangle -D PREROUTING -i br0 -p udp --dport 443 -j DROP 2>/dev/null || true
  ip rule del fwmark 0x2c0c lookup 252 2>/dev/null || true
  ip route flush table 252 2>/dev/null || true
  ip -6 rule del fwmark 0x2c0c lookup 252 2>/dev/null || true
  ip -6 route flush table 252 2>/dev/null || true
}

kox_iptables_remove_xray_nat() {
  _lanf="/opt/etc/xray/bypass-lan.txt"
  if [ -f "$_lanf" ]; then
    while IFS= read -r _lan _rest; do
      case "$_lan" in ''|'#'*) continue ;; esac
      printf '%s' "$_lan" | grep -qE '^192\.168\.[0-9]+\.[0-9]+$' || continue
      iptables  -t nat -D PREROUTING -i br0 -s "$_lan" -j RETURN 2>/dev/null || true
      iptables  -t mangle -D PREROUTING -i br0 -s "$_lan" -j RETURN 2>/dev/null || true
    done < "$_lanf"
  fi
  for _bf in /opt/etc/xray/bypass-ips.auto /opt/etc/xray/bypass-ips.txt; do
    [ -f "$_bf" ] || continue
    while IFS= read -r _ip _rest; do
      case "$_ip" in ''|'#'*) continue ;; esac
      _plain="${_ip%%/*}"
      printf '%s' "$_plain" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || continue
      iptables -t nat -D PREROUTING -i br0 -d "${_plain}/32" -p tcp -j RETURN 2>/dev/null || true
      iptables -t nat -D PREROUTING -i br0 -d "${_plain}/32" -p udp -j RETURN 2>/dev/null || true
    done < "$_bf"
  done
  iptables  -t nat -F XRAY_REDIRECT 2>/dev/null || true
  iptables  -t nat -D PREROUTING -i br0 -p tcp -j XRAY_REDIRECT 2>/dev/null || true
  iptables  -t nat -D PREROUTING -i br0 -p udp -j XRAY_REDIRECT 2>/dev/null || true
  iptables  -t nat -D PREROUTING -i br0 -p udp --dport 443 -j XRAY_REDIRECT 2>/dev/null || true
  ip6tables -t nat -F XRAY_REDIRECT 2>/dev/null || true
  ip6tables -t nat -D PREROUTING -i br0 -p tcp -j XRAY_REDIRECT 2>/dev/null || true
  ip6tables -t nat -D PREROUTING -i br0 -p udp --dport 443 -j XRAY_REDIRECT 2>/dev/null || true
  kox_iptables_remove_quic_block
}

# Версия из установленного kox-cli (после upgrade бот подхватывает актуальную).
kox_read_cli_version() {
  _v=$(grep '^KOX_VERSION=' /opt/bin/kox 2>/dev/null | head -1 | sed 's/^KOX_VERSION=//; s/"//g')
  [ -n "$_v" ] && printf '%s' "$_v" && return 0
  return 1
}

# Поставить резервный сервер (KOX_BACKUP_HOST) первым в списке для switch-auto.
kox_prioritize_backup_server() {
  local BH FILE MATCH TMP
  BH="${KOX_BACKUP_HOST:-}"
  [ -z "$BH" ] && return 0
  FILE="${1:-/tmp/kox-auto-servers.txt}"
  [ ! -s "$FILE" ] && return 0
  MATCH=$(grep -F "@${BH}:" "$FILE" 2>/dev/null | head -1)
  [ -z "$MATCH" ] && MATCH=$(grep -F "$BH" "$FILE" 2>/dev/null | head -1)
  [ -z "$MATCH" ] && return 0
  TMP="${FILE}.reorder"
  grep -Fv "$MATCH" "$FILE" > "$TMP" 2>/dev/null || true
  printf '%s\n' "$MATCH" > "$FILE"
  cat "$TMP" >> "$FILE" 2>/dev/null || true
  rm -f "$TMP"
}

# BusyBox-safe подсчёт строк по паттерну (не grep -c).
kox_count_matches() {
  _src="$1"
  _pat="$2"
  _n=$(printf '%s\n' "$_src" | grep -E "$_pat" 2>/dev/null | wc -l | tr -d ' \n\r')
  case "$_n" in ''|*[!0-9]*) _n=0 ;; esac
  printf '%d' "$_n"
}

# Интерактивный ввод (stdin может быть pipe, читаем с TTY).
kox_read_tty() {
  _var="$1"
  if [ -r /dev/tty ]; then
    IFS= read -r _line </dev/tty 2>/dev/null || IFS= read -r _line
  else
    IFS= read -r _line
  fi
  eval "$_var=\$_line"
}

# y / yes / д / да / 1 — с учётом пробелов и регистра.
kox_confirm_yes() {
  _ans=$(printf '%s' "$1" | tr -d '\r\n\t ' | tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz')
  case "$_ans" in
    y|yes|ye|1|d|da|д|да) return 0 ;;
  esac
  return 1
}

# Версия → число для сравнения (2026.07.07.13 → 2026070713).
kox_version_to_int() {
  printf '%s' "$1" | tr -d ' \t\r\n.' | tr -cd '0-9'
}

# CHANGELOG.md: все секции ## между from_ver (не включая) и to_ver (включая).
kox_changelog_between() {
  _from="$1"
  _to="$2"
  _file="$3"
  _max="${4:-80}"
  [ -f "$_file" ] || return 1
  _from_i=$(kox_version_to_int "$_from")
  _to_i=$(kox_version_to_int "$_to")
  [ -z "$_from_i" ] || [ -z "$_to_i" ] && return 1
  awk -v from="$_from_i" -v to="$_to_i" -v max="$_max" '
    /^## [0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]+/ {
      ver = $2
      gsub(/\./, "", ver)
      show = (ver + 0 > from + 0 && ver + 0 <= to + 0)
      if (show) {
        if (sections++) print ""
        print $0
        lines = 1
      }
      in_blk = show
      next
    }
    in_blk {
      if (lines >= max) { truncated = 1; in_blk = 0; next }
      print
      lines++
    }
    END { if (truncated) print "... (ещё в CHANGELOG.md на GitHub)" }
  ' "$_file" 2>/dev/null
}

# BusyBox: grep -c при 0 совпадениях → exit 1; «grep -c || echo 0» даёт «0\n0» и ломает [ -eq ].
kox_count_lines() {
  _text="$1"
  _pat="$2"
  _n=$(printf '%s\n' "$_text" | grep -E "$_pat" 2>/dev/null | wc -l | tr -d ' \n\r')
  case "$_n" in ''|*[!0-9]*) _n=0 ;; esac
  printf '%d' "$_n"
}

kox_normalize_sub_url() {
  _url="$1"
  case "$_url" in
    */u/*)
      _base=${_url%%/u/*}
      _token=${_url#*/u/}
      _token=${_token%%/*}
      _token=${_token%%\?*}
      _token=${_token%%#*}
      if [ -n "$_base" ] && [ -n "$_token" ]; then
        printf '%s/c/%s' "$_base" "$_token"
        return 0
      fi
      ;;
  esac
  printf '%s' "$_url"
}

kox_is_html_payload() {
  case "$1" in
    *'<!DOCTYPE'*|*'<!doctype'*|*'<html'*|*'<HTML'*|*'<head'*|*'<HEAD'*)
      return 0
      ;;
  esac
  return 1
}

kox_decode_subscription_body() {
  _in="$1"
  _out=$(printf '%s' "$_in" | base64 -d 2>/dev/null) && [ -n "$_out" ] && { printf '%s' "$_out"; return 0; }
  _out=$(printf '%s' "$_in" | base64 -D 2>/dev/null) && [ -n "$_out" ] && { printf '%s' "$_out"; return 0; }
  if command -v openssl >/dev/null 2>&1; then
    _out=$(printf '%s' "$_in" | openssl base64 -d -A 2>/dev/null) && [ -n "$_out" ] && { printf '%s' "$_out"; return 0; }
  fi
  printf '%s' "$_in"
}

# Список серверов для меню: VLESS relay → другие VLESS → Hysteria2.
kox_build_sub_server_list() {
  _raw="$1"
  _outfile="$2"
  : > "$_outfile"
  _relay=$(printf '%s\n' "$_raw" | grep -E '^vless://' | grep "@${KOX_RELAY_HOST}:" || true)
  _vother=$(printf '%s\n' "$_raw" | grep -E '^vless://' | grep -v "@${KOX_RELAY_HOST}:" || true)
  _hy2=$(printf '%s\n' "$_raw" | grep -E '^(hysteria2|hy2)://' || true)
  if [ -n "$_relay" ]; then printf '%s\n' "$_relay" >> "$_outfile"; fi
  if [ -n "$_vother" ]; then printf '%s\n' "$_vother" >> "$_outfile"; fi
  if [ -n "$_hy2" ]; then printf '%s\n' "$_hy2" >> "$_outfile"; fi
}

uri_is_hy() { case "$1" in hysteria2://*|hy2://*) return 0 ;; *) return 1 ;; esac; }
uri_proto() { uri_is_hy "$1" && printf 'hysteria2' || printf 'vless'; }
uri_host()  { printf '%s' "$1" | sed 's|^[a-z0-9]*://[^@]*@\([^:/?#]*\).*|\1|'; }
uri_port()  { printf '%s' "$1" | sed -n 's|^[a-z0-9]*://[^@]*@[^:/?#]*:\([0-9]*\).*|\1|p'; }
uri_userinfo() { printf '%s' "$1" | sed 's|^[a-z0-9]*://\([^@]*\)@.*|\1|'; }
uri_remark() { printf '%s' "$1" | sed -n 's/.*#//p'; }
uri_qparam() {
  _p="$2"
  printf '%s' "$1" | sed 's/^[^?]*?//; s/#.*//' | tr '&' '\n' | grep "^${_p}=" | head -1 | cut -d= -f2-
}

kox_url_decode() {
  printf '%b' "$(printf '%s' "$1" | sed 's/+/ /g; s/%\([0-9A-Fa-f][0-9]*\)/\\x\1/g')"
}

kox_decode_remark() {
  kox_url_decode "$1"
}

# Одно значение без пробела, перевода строки, кавычек и обратного слэша.
# Иначе вставка в config.json рвёт JSON: invalid character '\n' in string.
kox_value_single_token() {
  _v="$1"
  [ -n "$_v" ] || return 1
  _cr=$(printf '\r')
  case "$_v" in
    *'
'*|*"${_cr}"*|*' '*|*'	'*|*'\\'*|*'"'*|*"'"*|*'|'*) return 1 ;;
  esac
  _n=$(printf '%s' "$_v" | wc -l | tr -d ' ')
  [ "$_n" = "0" ] || return 1
  return 0
}

# Домен: буквы, цифры, точки, дефис; минимум одна точка
kox_validate_domain() {
  _d="$1"
  kox_value_single_token "$_d" || return 1
  case "$_d" in
    *[\"\\\'\ \	\|\&\;]*|*..*) return 1 ;;
  esac
  printf '%s\n' "$_d" | grep -qxE '^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?\.[a-zA-Z]{2,}$'
}

# IPv4 или IPv4/CIDR (упрощённая проверка)
kox_validate_ip_cidr() {
  _ip="$1"
  kox_value_single_token "$_ip" || return 1
  case "$_ip" in
    *[\"\\\'\ \	]*|*[\|\&\;]*) return 1 ;;
  esac
  case "$_ip" in
    */*)
      _base=${_ip%%/*}
      _pfx=${_ip##*/}
      case "$_pfx" in
        ''|*[!0-9]*) return 1 ;;
      esac
      [ "$_pfx" -ge 0 ] 2>/dev/null && [ "$_pfx" -le 32 ] 2>/dev/null || return 1
      _ip="$_base"
      ;;
  esac
  printf '%s\n' "$_ip" | grep -qxE '^([0-9]{1,3}\.){3}[0-9]{1,3}$'
}

# Подменить конфиг только если новый файл — целый JSON.
kox_config_commit() {
  _tmp="$1"
  _dst="${2:-/opt/etc/xray/config.json}"
  if [ ! -s "$_tmp" ] || ! jq empty "$_tmp" >/dev/null 2>&1; then
    rm -f "$_tmp"
    return 1
  fi
  mv "$_tmp" "$_dst"
}

# Вставить готовую строку перед маркером. Значение не проходит через awk -v,
# чтобы \n в тексте не стал настоящим переносом внутри кавычек.
kox_config_insert_line() {
  _file="$1"
  _marker="$2"
  _ins="$3"
  [ -f "$_file" ] || return 1
  [ -n "$_marker" ] || return 1
  [ -n "$_ins" ] || return 1
  _tmp="/tmp/kox-config-ins.$$"
  KOX_INS_MARK="$_marker" KOX_INS_LINE="$_ins" awk '
    BEGIN { m = ENVIRON["KOX_INS_MARK"]; line = ENVIRON["KOX_INS_LINE"] }
    index($0, m) > 0 { print line }
    { print }
  ' "$_file" > "$_tmp" || { rm -f "$_tmp"; return 1; }
  grep -qF "$_ins" "$_tmp" 2>/dev/null || { rm -f "$_tmp"; return 1; }
  kox_config_commit "$_tmp" "$_file"
}

# kox.conf is data. Never source it or evaluate values as shell expressions.
kox_conf_key() {
  case "$1" in
    KOX_SERVER|KOX_PORT|KOX_UUID|KOX_SNI|KOX_FLOW|KOX_SUB_URL|KOX_PROTO|KOX_INSTALLED|\
    KOX_ADMIN_ID|KOX_BOT_TOKEN|KOX_BOT_RICH|KOX_AUTO_LIST_UPDATE|KOX_AUTO_RETURN|KOX_AUTO_UPGRADE|\
    KOX_BACKUP_HOST|KOX_BACKUP_PORT|KOX_BACKUP_REMARK|KOX_PREFERRED_HOST|KOX_PREFERRED_PORT|KOX_PREFERRED_REMARK|\
    KOX_LIST_NOTIFY|KOX_LIST_NOTIFY_SKIP_UNTIL|KOX_UPGRADE_NOTIFY|KOX_UPGRADE_NOTIFY_SKIP_UNTIL|\
    KOX_FAILOVER_MINUTES|KOX_SWITCH_COOLDOWN|KOX_FD_WARN|KOX_FD_RESTART_COOLDOWN|KOX_ACC_STALE_MINUTES|\
    KOX_BYPASS_SUB_INTERVAL|KOX_GAME_TCP_PORTS|KOX_RELAY_HOST) return 0 ;;
    *) return 1 ;;
  esac
}

kox_conf_load() {
  local line key value
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in KOX_*=*) ;; *) continue ;; esac
    key=${line%%=*}
    kox_conf_key "$key" || continue
    value=${line#*=}
    case "$value" in
      \"*\") value=${value#\"}; value=${value%\"} ;;
      \'*\') value=${value#\'}; value=${value%\'} ;;
    esac
    IFS= read -r "$key" <<VALUE
$value
VALUE
  done < "$1"
  return 0
}

kox_conf_set() (
  umask 077
  key=$1; value=$2; file=${3:-/opt/etc/xray/kox.conf}
  kox_conf_key "$key" || exit 1
  case "$value" in *'
'*|*"$(printf '\r')"*) exit 1 ;; esac
  tmp=$(mktemp "$file.new.XXXXXX") || exit 1
  trap 'rm -f "$tmp"' EXIT
  if [ -f "$file" ]; then
    awk -v key="$key=" 'index($0,key)!=1' "$file" > "$tmp" || exit 1
  fi
  printf '%s="%s"\n' "$key" "$value" >>"$tmp" && mv "$tmp" "$file"
)

kox_hysteria_write_conf() (
  umask 077
  _uri="$1"
  _hconf="${2:-${HYSTERIA_CONF:-/opt/etc/hysteria/client.yaml}}"
  _hport="${3:-${HYSTERIA_SOCKS_PORT:-11888}}"
  _auth=$(uri_userinfo "$_uri")
  _host=$(uri_host "$_uri")
  _port=$(uri_port "$_uri"); [ -z "$_port" ] && _port=443
  _sni=$(uri_qparam "$_uri" sni)
  _obfs=$(uri_qparam "$_uri" obfs)
  _obfsp=$(uri_qparam "$_uri" obfs-password)
  _insec=$(uri_qparam "$_uri" insecure)
  mkdir -p "$(dirname "$_hconf")" || exit 1
  stage=$(mktemp "$_hconf.new.XXXXXX") || exit 1
  trap 'rm -f "$stage"' EXIT
  case "$_obfs" in ""|salamander) ;; *) exit 1 ;; esac
  _server=$(printf '%s:%s' "$_host" "$_port" | jq -Rs .) || exit 1
  _auth=$(printf '%s' "$_auth" | jq -Rs .) || exit 1
  if [ -n "$_sni" ]; then _sni=$(printf '%s' "$_sni" | jq -Rs .) || exit 1; fi
  _obfsp=$(printf '%s' "$_obfsp" | jq -Rs .) || exit 1
  {
    printf 'server: %s\n' "$_server"
    printf 'auth: %s\n' "$_auth"
    printf 'tls:\n'
    [ -n "$_sni" ] && printf '  sni: %s\n' "$_sni"
    { [ "$_insec" = "1" ] || [ "$_insec" = "true" ]; } && printf '  insecure: true\n'
    if [ -n "$_obfs" ]; then
      printf 'obfs:\n  type: %s\n  %s:\n    password: %s\n' "$_obfs" "$_obfs" "$_obfsp"
    fi
    printf 'socks5:\n  listen: 127.0.0.1:%s\n' "$_hport"
    printf 'fastOpen: true\n'
    _wan=$(kox_default_wan_dev)
    if [ -n "$_wan" ]; then
      printf 'quic:\n  sockopts:\n    bindInterface: %s\n' "$_wan"
    fi
  } > "$stage" && mv "$stage" "$_hconf"
)

# IPv4 WAN (eth3 и т.п.). Без bindInterface hysteria садится на [::]
# и на Keenetic часто падает: sendto network is unreachable.
kox_default_wan_dev() {
  ip -4 route show default 2>/dev/null | awk '{
    for (i = 1; i <= NF; i++) if ($i == "dev") { print $(i + 1); exit }
  }'
}

kox_hysteria_ensure_wan_bind() {
  _hconf="${1:-${HYSTERIA_CONF:-/opt/etc/hysteria/client.yaml}}"
  [ -f "$_hconf" ] || return 0
  grep -q 'bindInterface:' "$_hconf" 2>/dev/null && return 0
  _wan=$(kox_default_wan_dev)
  [ -n "$_wan" ] || return 0
  printf '\nquic:\n  sockopts:\n    bindInterface: %s\n' "$_wan" >> "$_hconf"
}

kox_hysteria_alive() {
  _port="${1:-${HYSTERIA_SOCKS_PORT:-11888}}"
  pgrep -f hysteria >/dev/null 2>&1 || return 1
  netstat -ln 2>/dev/null | grep -q ":${_port} "
}

kox_show_server_info() {
  _koxconf="${1:-/opt/etc/xray/kox.conf}"
  _conf="${2:-/opt/etc/xray/config.json}"
  if [ -f "$_koxconf" ]; then
    # shellcheck disable=SC1090
    kox_conf_load "$_koxconf" 2>/dev/null
  fi
  _proto="${KOX_PROTO:-vless}"
  _srv="${KOX_SERVER:-}"
  _port="${KOX_PORT:-443}"
  _auth="${KOX_UUID:-}"
  _sni="${KOX_SNI:-}"
  _flow="${KOX_FLOW:-}"
  if [ -z "$_srv" ]; then
    _srv=$(grep -m1 '"address"' "$_conf" 2>/dev/null | sed 's/.*"address": *"\([^"]*\)".*/\1/')
    _port=$(grep -m1 '"port"' "$_conf" 2>/dev/null | sed 's/.*"port": *\([0-9]*\).*/\1/')
    _auth=$(grep -m1 '"id"' "$_conf" 2>/dev/null | sed 's/.*"id": *"\([^"]*\)".*/\1/')
    _sni=$(grep -m1 '"serverName"' "$_conf" 2>/dev/null | sed 's/.*"serverName": *"\([^"]*\)".*/\1/')
  fi
  printf 'PROTO=%s\nSRV=%s\nPORT=%s\nAUTH=%s\nSNI=%s\nFLOW=%s\nSUB=%s\n' \
    "$_proto" "$_srv" "$_port" "$_auth" "$_sni" "$_flow" "${KOX_SUB_URL:-}"
}

# ── Bypass VPN server IPs (LAN clients with Happ/HY2/OpenVPN) ───────────────

kox_bypass_ip_normalize() {
  _ip="$1"
  case "$_ip" in
    */*) printf '%s' "$_ip" ;;
    *)   printf '%s/32' "$_ip" ;;
  esac
}

# Добавить IP в список обхода (если ещё нет), вывести на stdout.
kox_bypass_collect_add() {
  _raw="$1"
  _seen="$2"
  [ -z "$_raw" ] && return 0
  case "$_raw" in
    *:*|*[\|\&\;]*) return 0 ;;
  esac
  _plain="${_raw%%/*}"
  kox_validate_ip_cidr "$_raw" || return 0
  grep -qxF "$_plain" "$_seen" 2>/dev/null && return 0
  printf '%s\n' "$_plain" >> "$_seen"
  printf '%s\n' "$_plain"
}

# Все IP для обхода перехвата (уникальные, по одному на строку).
kox_bypass_ips_collect() {
  _seen="/tmp/kox-bypass-seen.$$"
  : > "$_seen"
  if [ -f /opt/etc/xray/kox.conf ]; then
    # shellcheck disable=SC1091
    kox_conf_load /opt/etc/xray/kox.conf 2>/dev/null
  fi
  kox_bypass_collect_add "${KOX_SERVER:-}" "$_seen"
  kox_bypass_collect_add "${KOX_BACKUP_HOST:-}" "$_seen"
  kox_bypass_collect_add "${KOX_PREFERRED_HOST:-}" "$_seen"
  kox_bypass_collect_add "${KOX_CDN_IP:-85.193.85.99}" "$_seen"
  case "${KOX_RELAY_HOST:-}" in
    *.*.*.*) kox_bypass_collect_add "${KOX_RELAY_HOST}" "$_seen" ;;
  esac
  for _f in "$KOX_BYPASS_IPS_FILE" "$KOX_BYPASS_IPS_SUB"; do
    [ -f "$_f" ] || continue
    while IFS= read -r _line; do
      _line=$(printf '%s' "$_line" | sed 's/#.*//; s/^[ \t]*//; s/[ \t]*$//')
      [ -n "$_line" ] && kox_bypass_collect_add "$_line" "$_seen"
    done < "$_f"
  done
  for _cache in /tmp/kox-cli-servers.txt /tmp/kox-servers.txt; do
    [ -f "$_cache" ] || continue
    while IFS= read -r _line; do
      _h=$(printf '%s' "$_line" | cut -f2)
      kox_bypass_collect_add "$_h" "$_seen"
    done < "$_cache" 2>/dev/null
  done
  rm -f "$_seen"
}

# IPv4-адреса серверов из тела подписки (vless / hysteria2), по одному на строку.
kox_bypass_hosts_from_body() {
  _body="$1"
  _seen="/tmp/kox-bypass-sub-seen.$$"
  _uris="/tmp/kox-bypass-sub-uris.$$"
  : > "$_seen"
  printf '%s\n' "$_body" | grep -E "$KOX_URI_GREP" > "$_uris" 2>/dev/null || true
  while IFS= read -r _u; do
    [ -n "$_u" ] || continue
    _h=$(uri_host "$_u")
    kox_bypass_collect_add "$_h" "$_seen"
  done < "$_uris"
  rm -f "$_seen" "$_uris"
}

# Забрать адреса серверов из KOX_SUB_URL в bypass-ips.sub.
# 0 — список изменился, 1 — без изменений или подписка недоступна.
# «force» игнорирует паузу между проверками.
kox_bypass_sync_subscription() {
  _force="${1:-}"
  if [ -f /opt/etc/xray/kox.conf ]; then
    # shellcheck disable=SC1091
    kox_conf_load /opt/etc/xray/kox.conf 2>/dev/null
  fi
  [ -n "${KOX_SUB_URL:-}" ] || return 1
  if [ "$_force" != "force" ]; then
    _now=$(date +%s 2>/dev/null || echo 0)
    _last=$(cat "$KOX_BYPASS_SUB_STAMP" 2>/dev/null || echo 0)
    case "$_now" in ''|*[!0-9]*) _now=0 ;; esac
    case "$_last" in ''|*[!0-9]*) _last=0 ;; esac
    if [ "$_now" -gt 0 ] && [ "$_last" -gt 0 ]; then
      _age=$((_now - _last))
      [ "$_age" -lt "${KOX_BYPASS_SUB_INTERVAL:-900}" ] && return 1
    fi
  fi
  _now=$(date +%s 2>/dev/null || echo 0)
  printf '%s\n' "$_now" > "$KOX_BYPASS_SUB_STAMP" 2>/dev/null || true
  _raw=$(curl -fsSL --max-time 12 "${KOX_SUB_URL}" 2>/dev/null || true)
  [ -n "$_raw" ] || return 1
  kox_is_html_payload "$_raw" && return 1
  _body=$(kox_decode_subscription_body "$_raw")
  _tmp="/tmp/kox-bypass-sub.$$"
  kox_bypass_hosts_from_body "$_body" | grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' | sort -u > "$_tmp" 2>/dev/null || true
  if [ ! -s "$_tmp" ]; then
    rm -f "$_tmp"
    return 1
  fi
  _old=""
  [ -f "$KOX_BYPASS_IPS_SUB" ] && _old=$(cat "$KOX_BYPASS_IPS_SUB" 2>/dev/null)
  _new=$(cat "$_tmp" 2>/dev/null)
  if [ "$_old" = "$_new" ]; then
    rm -f "$_tmp"
    return 1
  fi
  mkdir -p "$(dirname "$KOX_BYPASS_IPS_SUB")"
  mv "$_tmp" "$KOX_BYPASS_IPS_SUB"
  return 0
}

# Обновить bypass-ips.auto из кэша подписки + kox.conf.
kox_bypass_ips_sync_auto() {
  _tmp="/tmp/kox-bypass-auto.$$"
  kox_bypass_ips_collect > "$_tmp" 2>/dev/null || : > "$_tmp"
  mkdir -p "$(dirname "$KOX_BYPASS_IPS_AUTO")"
  if [ -f "$KOX_BYPASS_IPS_FILE" ]; then
    while IFS= read -r _u; do
      _u=$(printf '%s' "$_u" | sed 's/#.*//; s/^[ \t]*//; s/[ \t]*$//')
      [ -n "$_u" ] && grep -qxF "${_u%%/*}" "$_tmp" 2>/dev/null || \
        printf '%s\n' "${_u%%/*}" >> "$_tmp"
    done < "$KOX_BYPASS_IPS_FILE"
  fi
  sort -u "$_tmp" 2>/dev/null | grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' > "$KOX_BYPASS_IPS_AUTO" 2>/dev/null || \
    mv "$_tmp" "$KOX_BYPASS_IPS_AUTO"
  rm -f "$_tmp"
}

# Правило routing direct по IP (маркер 192.0.2.254/32).
kox_sync_bypass_routing() {
  _conf="${1:-/opt/etc/xray/config.json}"
  _marker="$KOX_BYPASS_MARKER"
  [ -f "$_conf" ] || return 1
  command -v jq >/dev/null 2>&1 || return 0
  _iplist=$(kox_bypass_ips_collect | grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' | sort -u | \
    jq -R -s 'split("\n") | map(select(length>0)) | map(. + "/32")' 2>/dev/null) || return 1
  _tmp="/tmp/kox-bypass-route.$$"
  jq --arg marker "$_marker" --argjson bypass "$_iplist" '
    ($bypass + [$marker]) as $all |
    if (.routing.rules | map(select((.ip // []) | index($marker))) | length) > 0 then
      .routing.rules = [.routing.rules[] |
        if ((.ip // []) | index($marker)) then .ip = $all else . end]
    else
      .routing.rules = [.routing.rules[0],
        {"type":"field","ip":$all,"outboundTag":"direct"}] + .routing.rules[1:]
    end
  ' "$_conf" > "$_tmp" 2>/dev/null || return 1
  [ -s "$_tmp" ] || return 1
  mv "$_tmp" "$_conf"
  return 0
}

kox_bypass_refresh() {
  kox_bypass_ips_sync_auto
  kox_sync_bypass_routing "${2:-/opt/etc/xray/config.json}" 2>/dev/null || true
  if [ "${1:-}" != "no-reload" ] && type kox_reload_config >/dev/null 2>&1; then
    kox_reload_config 2>/dev/null || true
  fi
  if [ ! -f /tmp/kox-vpn-off ] && pgrep xray >/dev/null 2>&1; then
    kox_apply_nat_rules 2>/dev/null || \
      sh /opt/etc/ndm/netfilter.d/99-kox-nat.sh 2>/dev/null || true
  fi
}

kox_bypass_ip_add() {
  _ip="$1"
  [ -z "$_ip" ] && return 1
  kox_validate_ip_cidr "$_ip" || return 1
  _plain="${_ip%%/*}"
  mkdir -p "$(dirname "$KOX_BYPASS_IPS_FILE")"
  touch "$KOX_BYPASS_IPS_FILE"
  grep -qxF "$_plain" "$KOX_BYPASS_IPS_FILE" 2>/dev/null && return 0
  printf '%s\n' "$_plain" >> "$KOX_BYPASS_IPS_FILE"
  kox_bypass_refresh
  return 0
}

kox_bypass_lan_add() {
  _ip="$1"
  [ -z "$_ip" ] && return 1
  kox_value_single_token "$_ip" || return 1
  printf '%s\n' "$_ip" | grep -qxE '^192\.168\.[0-9]+\.[0-9]+$' || return 1
  mkdir -p "$(dirname "$KOX_BYPASS_LAN_FILE")"
  touch "$KOX_BYPASS_LAN_FILE"
  grep -qxF "$_ip" "$KOX_BYPASS_LAN_FILE" 2>/dev/null && return 0
  printf '%s\n' "$_ip" >> "$KOX_BYPASS_LAN_FILE"
  kox_bypass_flush_lan_conntrack "$_ip"
  kox_bypass_refresh no-reload
  return 0
}

# Сбросить NAT-сессии LAN-клиента (старые TCP через Xray 10808).
kox_bypass_flush_lan_conntrack() {
  _ip="$1"
  [ -z "$_ip" ] && return 0
  if command -v conntrack >/dev/null 2>&1; then
    conntrack -D -s "$_ip" 2>/dev/null || true
  fi
}

KOX_FULL_TUNNEL_FILE="${KOX_FULL_TUNNEL_FILE:-/opt/etc/xray/full-tunnel.txt}"

kox_full_tunnel_apply() {
  if [ -f /tmp/kox-vpn-off ] || ! pgrep xray >/dev/null 2>&1; then
    return 0
  fi
  _need=0
  if type kox_xray_ensure_full_inbound >/dev/null 2>&1; then
    kox_xray_ensure_full_inbound /opt/etc/xray/config.json
    [ "$?" = "2" ] && _need=1
  fi
  if [ "$_need" = "1" ]; then
    ulimit -n 65535 2>/dev/null || true
    /opt/etc/init.d/S24xray restart >/dev/null 2>&1 || return 1
    _w=0
    while [ "$_w" -lt 12 ]; do
      netstat -ln 2>/dev/null | grep -q ':10811 ' && break
      sleep 1
      _w=$((_w + 1))
    done
  fi
  sh /opt/etc/ndm/netfilter.d/99-kox-nat.sh 2>/dev/null || return 1
  sh /opt/etc/ndm/netfilter.d/99-kox-nat.sh ip6tables 2>/dev/null || true
  return 0
}

# Весь трафик одного LAN-адреса в туннель, без списка доменов.
# grep -v returns 1 for an empty result. An empty list is a valid update.
kox_list_remove_exact() (
  umask 077
  [ -f "$1" ] || return 1
  tmp=$(mktemp "$1.XXXXXX") || return 1
  trap 'rm -f "$tmp"' EXIT
  awk -v value="$2" '$0 != value' "$1" > "$tmp" && mv -f "$tmp" "$1"
)

kox_full_tunnel_add() {
  _ip="$1"
  [ -z "$_ip" ] && return 1
  kox_value_single_token "$_ip" || return 1
  printf '%s\n' "$_ip" | grep -qxE '^192\.168\.[0-9]+\.[0-9]+$' || return 1
  mkdir -p "$(dirname "$KOX_FULL_TUNNEL_FILE")"
  touch "$KOX_FULL_TUNNEL_FILE"
  if [ -f "$KOX_BYPASS_LAN_FILE" ] && grep -qxF "$_ip" "$KOX_BYPASS_LAN_FILE" 2>/dev/null; then
    kox_list_remove_exact "$KOX_BYPASS_LAN_FILE" "$_ip" || return 1
  fi
  grep -qxF "$_ip" "$KOX_FULL_TUNNEL_FILE" 2>/dev/null || printf '%s\n' "$_ip" >> "$KOX_FULL_TUNNEL_FILE"
  kox_bypass_flush_lan_conntrack "$_ip"
  kox_full_tunnel_apply
}

kox_full_tunnel_del() {
  _ip="$1"
  [ -z "$_ip" ] && return 1
  [ -f "$KOX_FULL_TUNNEL_FILE" ] || return 0
  kox_list_remove_exact "$KOX_FULL_TUNNEL_FILE" "$_ip" || return 1
  kox_bypass_flush_lan_conntrack "$_ip"
  kox_full_tunnel_apply
}

kox_bypass_lan_del() {
  _ip="$1"
  [ -z "$_ip" ] && return 1
  [ -f "$KOX_BYPASS_LAN_FILE" ] || return 0
  kox_list_remove_exact "$KOX_BYPASS_LAN_FILE" "$_ip" || return 1
  kox_bypass_refresh no-reload
  return 0
}

kox_bypass_ip_del() {
  _ip="$1"
  [ -z "$_ip" ] && return 1
  _plain="${_ip%%/*}"
  [ -f "$KOX_BYPASS_IPS_FILE" ] || return 0
  kox_list_remove_exact "$KOX_BYPASS_IPS_FILE" "$_plain" || return 1
  kox_bypass_refresh
  return 0
}

# One writer per router. Child CLI calls inherit the lease. A daemon with an
# inherited environment cannot reuse the lease once its owner has exited.
kox_guard_begin() {
  local dir owner
  dir=/tmp/kox-control.lock
  owner=$(readlink "$dir" 2>/dev/null || :)
  case "$owner" in
    '') ;;
    *[!0-9]*) return 1 ;;
    *)
      if kill -0 "$owner" 2>/dev/null; then
        [ "$owner" = "${KOX_CONTROL_OWNER:-}" ] && return 0
        return 1
      fi
      # Serialize stale-lock cleanup, then compete for a new atomic link.
      mkdir "$dir.reap" 2>/dev/null || return 1
      if [ "$(readlink "$dir" 2>/dev/null)" = "$owner" ]; then rm -f "$dir"; fi
      rmdir "$dir.reap" || return 1 ;;
  esac
  ln -s "$$" "$dir" 2>/dev/null || return 1
  KOX_CONTROL_OWNER=$$
  export KOX_CONTROL_OWNER
}
kox_guard_end() {
  if [ "${KOX_CONTROL_OWNER:-}" = "$$" ] && [ "$(readlink /tmp/kox-control.lock 2>/dev/null)" = "$$" ]; then
    rm -f /tmp/kox-control.lock
    unset KOX_CONTROL_OWNER
  fi
}

# Migrate only the known legacy KOX init line. Never source user settings.
kox_secure_hysteria_init() (
  file=${1:-/opt/etc/init.d/S25hysteria}
  [ -f "$file" ] || exit 0
  [ ! -L "$file" ] || exit 1
  old='[ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null'
  grep -Fxq "$old" "$file" || exit 0
  umask 077
  out=$(mktemp "$file.XXXXXX") || exit 1
  trap 'rm -f "$out"' EXIT
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "$line" = "$old" ]; then
      cat <<'SAFE'
KOX_PROTO=$(sed -n 's/^KOX_PROTO="\{0,1\}\([a-z0-9]*\)"\{0,1\}$/\1/p' "$KOXCONF" | tail -1)
SAFE
    else
      printf '%s\n' "$line"
    fi || exit 1
  done < "$file" > "$out" || exit 1
  "${KOX_CHECK_SHELL:-/opt/bin/sh}" -n "$out" && chmod 700 "$out" && mv -f "$out" "$file"
)

# Use the dedicated Xray inbound when available. A selective route cannot
# establish that an arbitrary test site traversed the VPN.
kox_vpn_probe() (
  port=10812
  if ! jq -e '.inbounds[] | select(.tag=="kox-dns-vpn" and .port==10812 and .listen=="127.0.0.1")' /opt/etc/xray/config.json >/dev/null 2>&1; then
    jq -e '.outbounds[]|select(.tag=="kox-proxy" and .protocol=="socks" and .settings.servers[0].address=="127.0.0.1" and .settings.servers[0].port==11888)' /opt/etc/xray/config.json >/dev/null 2>&1 || exit 2
    port=11888
  fi
  for site in https://api.telegram.org/ https://github.com/ https://www.wikipedia.org/; do
    /opt/bin/curl -q --noproxy '' --proxy "socks5h://127.0.0.1:$port" --cacert /opt/etc/ssl/cert.pem -fsI --max-time 5 "$site" >/dev/null 2>&1 && exit 0
  done
  exit 1
)

kox_private_chat() {
  case "$1" in ''|0*|*[!0-9]*) return 1 ;; esac
  [ "$1" = "$2" ] && [ "$3" = private ]
}

kox_dns_probe() (
  /opt/sbin/kox-dnsd health "$1" && exit 0
  [ "$?" = 2 ] || exit 1
  # The .38 binary predates health.
  /opt/sbin/kox-dnsd test "$1" github.com wikipedia.org
)

kox_doctor() (
  rc=0
  check() {
    label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "OK  $label"; else echo "СБОЙ  $label"; rc=1; fi
  }
  echo "KOX  ${KOX_VERSION:-локальная проверка}"
  if [ -f /tmp/kox-vpn-off ]; then
    echo "VPN выключен владельцем"
  else
    check "Xray" pgrep -x xray
    check "Перехват трафика IPv4" kox_nat_redirect_ok
    if kox_vpn_probe; then echo "OK  HTTPS через VPN"
    elif [ "$?" = 2 ]; then echo "Нет отдельного порта для проверки VPN"; rc=1
    else echo "СБОЙ  HTTPS через VPN"; rc=1; fi
  fi
  case "$(cat /opt/etc/kox-dns/mode 2>/dev/null)" in
    off|'') echo "KOX DNS выключен или не установлен" ;;
    *) check "DNS роутера" kox_dns_probe 127.0.0.1:53
       check "KOX DNS" kox_dns_probe 127.0.0.1:5053
       check "DNS основной сети IPv4" iptables -w -t nat -C PREROUTING -j KOX_DNS_LAN
       check "DNS исходящих запросов" iptables -w -t nat -C OUTPUT -j KOX_DNS_OUT
       check "Ограничение DNS" iptables -w -C OUTPUT -j KOX_DNS_GUARD ;;
  esac
  if ip -6 route show 2>/dev/null | grep -q '^default'; then
    echo "Внимание! Есть маршрут IPv6 вне правил IPv4"
  else echo "Маршрут IPv6 по умолчанию не обнаружен"; fi
  if [ -e /tmp/kox-bot.lock ]; then
    check "Telegram-бот" /opt/etc/init.d/S90kox-bot status
  else echo "Telegram-бот не запущен"; fi
  if [ -e /opt/var/lib/kox-update/pending ]; then echo "Обновление не завершено"; rc=1; fi
  exit "$rc"
)

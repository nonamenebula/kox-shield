#!/bin/sh
set -e
umask 077
cd "$(dirname "$0")/.."
tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
sed "s|/tmp/kox-control.lock|$tmpdir/guard|g" kox-lib.sh > "$tmpdir/lib"
. "$tmpdir/lib"
fixture="$tmpdir/settings"
literal='spaced = & " | $HOME $(printf should-remain-literal) `echo also-literal`'
kox_conf_set KOX_SUB_URL "$literal" "$fixture"
kox_conf_set KOX_PROTO vless "$fixture"
kox_conf_set KOX_PROTO hysteria2 "$fixture"
! kox_conf_set PATH ignored "$fixture"
! kox_conf_set KOX_PROTO 'bad
line' "$fixture"
echo 'KOX_VERSION="unexpected"' >> "$fixture"
KOX_VERSION=expected
kox_conf_load "$fixture"
[ "$KOX_VERSION" = expected ]
[ "$KOX_PROTO" = hysteria2 ]
[ "$KOX_SUB_URL" = "$literal" ]
[ "$(grep -c ^KOX_PROTO= "$fixture")" = 1 ]
[ "$(ls -l "$fixture" |cut -c1-10)" = "-rw-------" ]
kox_guard_begin
if env -u KOX_CONTROL_OWNER sh -c '. "$1"; kox_guard_begin' sh "$tmpdir/lib"; then exit 1; fi
sh -c '. "$1"; kox_guard_begin && kox_guard_end' sh "$tmpdir/lib"
[ -L "$tmpdir/guard" ]
kox_guard_end
[ ! -L "$tmpdir/guard" ]
ln -s 9999999 "$tmpdir/guard"
kox_guard_begin
kox_guard_end
echo 'config and lease OK'
KOX_CHECK_SHELL=/bin/sh
init="$tmpdir/S25"
cat > "$init" <<'SCRIPT'
[ -f "$KOXCONF" ] && . "$KOXCONF" 2>/dev/null
test "$KOX_PROTO" = hysteria2
SCRIPT
printf 'KOX_PROTO="hysteria2"\nexit 9\n' > "$fixture"
kox_secure_hysteria_init "$init"
kox_secure_hysteria_init "$init"
KOXCONF="$fixture" sh "$init"
kox_private_chat 123 123 private
for args in '123 -123 group' '123 456 private' 'null null private' '0 0 private' '123 123 channel'; do
  if kox_private_chat $args; then exit 1; fi
done
echo 'private chat OK'

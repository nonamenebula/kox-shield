#!/bin/sh
# Install from verified HTTPS distribution, or from the local build directory.
set -eu
PATH=/opt/sbin:/opt/bin:/sbin:/usr/sbin:/usr/bin:/bin
case "$(opkg print-architecture | awk '/^arch (mips|arm|aarch64|x64)/ {print $2;exit}')" in
 mipsel*) arch=mipsle ;; mips*) arch=mips ;; aarch64*) arch=arm64 ;;
 armv7*) arch=arm ;; x64*) arch=amd64 ;; *) echo "Unsupported CPU"; exit 1 ;;
esac
stage=$(mktemp -d /opt/tmp/kox-dns.XXXXXX)
trap 'rm -rf "$stage"' EXIT
base=${1:-https://kox.nonamenebula.ru/static/kox-shield}
get() {
 case "$base" in
  https://*)
    for url in "$base/$1" "https://github.com/nonamenebula/kox-shield/releases/download/v2026.12.22.38/${1##*/}"; do
      if curl --proto '=https' --proto-redir '=https' --cacert /opt/etc/ssl/cert.pem -fsSL --max-time 100 "$url" -o "$stage/${1##*/}" &&
          [ "$(sha256sum "$stage/${1##*/}" | cut -d' ' -f1)" = "$2" ]; then return 0; fi
    done
    return 1 ;;
  /*) cp "$base/$1" "$stage/" ;;
  *) exit 1 ;;
 esac
}
case "$arch" in
  amd64) expected=bf1985b81d5be9f2670e35a04efc72fa5ab77e1c3b7627f7ccc56449533bb00a ;;
  arm) expected=c771339a49fe546d51815946876766039c31f9584c330d88b852ad9bb790e579 ;;
  arm64) expected=b03e70a31051755ec4d9efe1864d0948f400b3d7abf9ae6f8550d85d2d9db1b7 ;;
  mips) expected=a10478e1eacaaf9b945c0247f47edfc1fd271383f794763ff46f8628a9d41912 ;;
  mipsle) expected=f2ff0566d885a585aa77b2ed03c9691b91dc12dcc8362283e3f0ea8ea3051763 ;;
esac
get "dns/dist/kox-dnsd-$arch" "$expected"
get kox-dns.sh 79ebd88ad8dc0318e236c6f3274dfdbd34a71e5792edb04a6b753514fff8d72a
get S23kox-dns 082b1c0dfc02d515b407c0290d632494b2aeaf0ae5f5987192eb5e96102042dd
cd "$stage"
[ "$expected" = "$(sha256sum "kox-dnsd-$arch"|cut -d' ' -f1)" ] || exit 1
sh -n kox-dns.sh
sh -n S23kox-dns
chmod 755 kox-dns.sh S23kox-dns "kox-dnsd-$arch"
mv "kox-dnsd-$arch" /opt/sbin/kox-dnsd
mv kox-dns.sh /opt/etc/
mv S23kox-dns /opt/etc/init.d/
echo "KOX DNS · 2026.12.22.38"

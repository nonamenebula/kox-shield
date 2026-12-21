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
    for url in "$base/$1" "https://github.com/nonamenebula/kox-shield/releases/download/v2026.12.22.39/${1##*/}"; do
      if curl --proto '=https' --proto-redir '=https' --cacert /opt/etc/ssl/cert.pem -fsSL --max-time 100 "$url" -o "$stage/${1##*/}" &&
          [ "$(sha256sum "$stage/${1##*/}" | cut -d' ' -f1)" = "$2" ]; then return 0; fi
    done
    return 1 ;;
  /*) cp "$base/$1" "$stage/" ;;
  *) exit 1 ;;
 esac
}
case "$arch" in
  amd64) expected=a2d59324565277d5ce045d78f66ec7958e9376f9b1e17086c73425fab1d6f802 ;;
  arm) expected=79e104a74ee227340640db7f37db925448243c014b08444261395d68811aa0b9 ;;
  arm64) expected=095f14345ab0bab14097049339153e71e030fea20863adc91e4cf529cd39b69d ;;
  mips) expected=35f28bc18ee37071dd358bc897a576742a34e7d38009f437dd61122f6c09d9b3 ;;
  mipsle) expected=44935a364040152f0a8852deef67368e3fef2c5eb713e376cbb8d28ce0072df7 ;;
esac
get "dns/dist/kox-dnsd-$arch" "$expected"
get kox-dns.sh 2b2f7711d649825d6e0dd838220b232d39559e1f7385dd04faa4009eaf39cbe4
get S23kox-dns 082b1c0dfc02d515b407c0290d632494b2aeaf0ae5f5987192eb5e96102042dd
cd "$stage"
[ "$expected" = "$(sha256sum "kox-dnsd-$arch"|cut -d' ' -f1)" ] || exit 1
sh -n kox-dns.sh
sh -n S23kox-dns
chmod 755 kox-dns.sh S23kox-dns "kox-dnsd-$arch"
mv "kox-dnsd-$arch" /opt/sbin/kox-dnsd
mv kox-dns.sh /opt/etc/
mv S23kox-dns /opt/etc/init.d/
echo "KOX DNS · 2026.12.22.39"

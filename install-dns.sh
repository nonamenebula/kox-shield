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
  amd64) expected=0721f5a5f234f936a3a39fe35c3b4f3c5ae72d7f9aea140925a8dbf4890dfdd3 ;;
  arm) expected=e2a80a4edcdc9dcc62b39a2a9aa8a282b7db6cecd4610b33cd828e869f0b0084 ;;
  arm64) expected=a16aa4dbad8bbebcafc45035e04e9ebc4dfcfb2976cd3ed69c47375d092bd0e8 ;;
  mips) expected=50588e13b801962fd01d1bc8d8504de1c794cd82a5bf1e6de0faf0e3a9a7d871 ;;
  mipsle) expected=fe0742ef782a9f61cb5cc5964c4fbc05c88a519c4b758de2df6eab4812a11593 ;;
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

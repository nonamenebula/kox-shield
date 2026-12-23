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
    for url in "$base/$1" "https://github.com/nonamenebula/kox-shield/releases/download/v2026.12.23.41/${1##*/}"; do
      if curl --proto '=https' --proto-redir '=https' --cacert /opt/etc/ssl/cert.pem -fsSL --max-time 100 "$url" -o "$stage/${1##*/}" &&
          [ "$(sha256sum "$stage/${1##*/}" | cut -d' ' -f1)" = "$2" ]; then return 0; fi
    done
    return 1 ;;
  /*) cp "$base/$1" "$stage/" ;;
  *) exit 1 ;;
 esac
}
case "$arch" in
  amd64) expected=099b1956bc6b526244acc42496cfa963437d39ac85800de20dd1b7ded47b7616 ;;
  arm) expected=fbe95d893cb6750127cdfbf591e464bb1ac3dead9a072e94e2063bb52ae9127c ;;
  arm64) expected=d44263dcb9e7c7298d9325d75c0305a365d7235f5726223fd0bf8e54a894adfa ;;
  mips) expected=0207644be3be5042f644effa3a62652b6040ab4b35984598ab7007515d34a50d ;;
  mipsle) expected=e59aa9350aab42722b5a68bf2b09ad8af9d58d580f83f805c9542e1034915740 ;;
esac
get "dns/dist/kox-dnsd-$arch" "$expected"
get kox-dns.sh be0fdb4ca57bf0fb257bf6794ef70cfbed52fea0cfbaa51ed07a253aa1196c7b
get S23kox-dns 082b1c0dfc02d515b407c0290d632494b2aeaf0ae5f5987192eb5e96102042dd
cd "$stage"
[ "$expected" = "$(sha256sum "kox-dnsd-$arch"|cut -d' ' -f1)" ] || exit 1
sh -n kox-dns.sh
sh -n S23kox-dns
chmod 755 kox-dns.sh S23kox-dns "kox-dnsd-$arch"
mv "kox-dnsd-$arch" /opt/sbin/kox-dnsd
mv kox-dns.sh /opt/etc/
mv S23kox-dns /opt/etc/init.d/
echo "KOX DNS · 2026.12.23.41"

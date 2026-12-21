#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p dist
for arch in mipsle mips arm arm64 amd64; do
  CGO_ENABLED=0 GOOS=linux GOARCH="$arch" GOMIPS=softfloat GOARM=7 go build -buildvcs=false -mod=readonly -trimpath -ldflags="-s -w" -o "dist/kox-dnsd-$arch" .
done
cd dist
shasum -a 256 kox-dnsd-* >SHA256SUMS

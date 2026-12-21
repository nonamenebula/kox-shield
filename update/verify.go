// The verification key is embedded at build time. The router never receives
// a private key, and the download site cannot supply a replacement public key.
package main

import (
	"archive/tar"
	"compress/gzip"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
)

var publicHex string
var versionPattern = regexp.MustCompile(`^[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]{2,6}$`)

func newer(target, current string) bool {
	if !versionPattern.MatchString(target) || !versionPattern.MatchString(current) {
		return false
	}
	if target[:10] != current[:10] {
		return target[:10] > current[:10]
	}
	t, _ := strconv.Atoi(target[11:])
	c, _ := strconv.Atoi(current[11:])
	return t > c
}

type fileSpec struct {
	name, path string
	dns        bool
}

var paths = []fileSpec{
	{"kox-lib.sh", "etc/kox-lib.sh", false},
	{"99-kox-nat.sh", "etc/ndm/netfilter.d/99-kox-nat.sh", false},
	{"kox-watchdog.sh", "etc/kox-watchdog.sh", false},
	{"kox-maintenance.sh", "etc/kox-maintenance.sh", false},
	{"kox-bot.sh", "bin/kox-bot", false},
	{"S90kox-bot", "etc/init.d/S90kox-bot", false},
	{"kox-dnsd", "sbin/kox-dnsd", true},
	{"kox-dns.sh", "etc/kox-dns.sh", true},
	{"S23kox-dns", "etc/init.d/S23kox-dns", true},
	{"kox-cli.sh", "bin/kox", false},
}

func digest(path, version, arch string) ([]byte, error) {
	f, e := os.Open(path)
	if e != nil {
		return nil, e
	}
	defer f.Close()
	h := sha256.New()
	n, e := io.Copy(h, io.LimitReader(f, 24<<20))
	if e != nil || n >= 24<<20 {
		return nil, errors.New("invalid archive size")
	}
	return []byte(fmt.Sprintf("KOX-RELEASE-1 %s %s %x\n", version, arch, h.Sum(nil))), nil
}
func verify(path, version, arch string) error {
	key, e := hex.DecodeString(publicHex)
	if e != nil || len(key) != ed25519.PublicKeySize {
		return errors.New("no trusted release key")
	}
	sig, e := os.ReadFile(path + ".sig")
	if e != nil {
		return e
	}
	msg, e := digest(path, version, arch)
	if e != nil {
		return e
	}
	if !ed25519.Verify(key, msg, sig) {
		return errors.New("release signature rejected")
	}
	return nil
}
func unpack(path, dir, version string) error {
	f, e := os.Open(path)
	if e != nil {
		return e
	}
	defer f.Close()
	gz, e := gzip.NewReader(f)
	if e != nil {
		return e
	}
	defer gz.Close()
	tr := tar.NewReader(gz)
	required := map[string]bool{}
	for _, spec := range paths {
		required[spec.name] = true
	}
	for {
		h, e := tr.Next()
		if e == io.EOF {
			break
		}
		if e != nil {
			return e
		}
		if !required[h.Name] || h.Typeflag != tar.TypeReg || h.Size < 1 || h.Size > 16<<20 {
			return errors.New("unexpected or duplicate archive entry")
		}
		delete(required, h.Name)
		out, e := os.OpenFile(filepath.Join(dir, h.Name), os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0700)
		if e != nil {
			return e
		}
		_, e = io.CopyN(out, tr, h.Size)
		ce := out.Close()
		if e != nil {
			return e
		}
		if ce != nil {
			return ce
		}
	}
	if len(required) != 0 {
		return errors.New("incomplete release")
	}
	for _, name := range []string{"kox-cli.sh", "kox-bot.sh"} {
		b, e := os.ReadFile(filepath.Join(dir, name))
		if e != nil {
			return e
		}
		if !strings.Contains(string(b), "\nKOX_VERSION=\""+version+"\"\n") {
			return fmt.Errorf("version mismatch in %s", name)
		}
	}
	return nil
}

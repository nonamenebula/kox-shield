package main

import (
	"archive/tar"
	"compress/gzip"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"testing"
)

const ver = "2026.12.22.39"

func must(t *testing.T, e error) {
	t.Helper()
	if e != nil {
		t.Fatal(e)
	}
}
func fixture(t *testing.T) (transaction, string) {
	t.Helper()
	root := t.TempDir()
	stage := t.TempDir()
	tx := transaction{root: root, dir: filepath.Join(root, "state"), items: paths, replace: safeCopy}
	for _, f := range paths {
		must(t, os.MkdirAll(filepath.Dir(tx.dest(f)), 0700))
		must(t, os.WriteFile(tx.dest(f), []byte("old "+f.name), 0700))
		must(t, os.WriteFile(filepath.Join(stage, f.name), []byte("new "+f.name), 0700))
	}
	return tx, stage
}
func assertVersion(t *testing.T, tx transaction, v string) {
	for _, s := range paths {
		if read(tx.dest(s)) != v+" "+s.name {
			t.Fatal(s.name)
		}
	}
}
func TestComplete(t *testing.T) {
	tx, stage := fixture(t)
	must(t, tx.apply(stage, func() error { assertVersion(t, tx, "new"); return nil }, func() error { t.Fatal("reset"); return nil }))
	if exists(tx.journal()) {
		t.Fatal("pending")
	}
}
func TestRollback(t *testing.T) {
	for failure := 0; failure <= len(paths); failure++ {
		tx, stage := fixture(t)
		i := 0
		tx.replace = func(a, b string) error {
			if i == failure {
				return errors.New("disk full")
			}
			i++
			return safeCopy(a, b)
		}
		reset := false
		e := tx.apply(stage, func() error { return errors.New("bot failed") }, func() error { reset = true; return nil })
		if e == nil || !reset || exists(tx.journal()) {
			t.Fatal(failure, e)
		}
		assertVersion(t, tx, "old")
	}
}
func TestInterrupted(t *testing.T) {
	tx, stage := fixture(t)
	must(t, tx.prepare())
	for _, f := range paths[:4] {
		must(t, safeCopy(filepath.Join(stage, f.name), tx.dest(f)))
	}
	if tx.prepare() == nil {
		t.Fatal("overwriting last good backup")
	}
	must(t, tx.restore())
	must(t, tx.restore())
	assertVersion(t, tx, "old")
	must(t, tx.finish())
}
func TestReleaseProof(t *testing.T) {
	key, secret, err := ed25519.GenerateKey(rand.Reader)
	must(t, err)
	file := filepath.Join(t.TempDir(), "file")
	must(t, os.WriteFile(file, []byte("release"), 0600))
	d, err := digest(file, ver, "mipsle")
	must(t, err)
	old := publicHex
	defer func() { publicHex = old }()
	publicHex = ""
	must(t, os.WriteFile(file+".portal", d, 0600))
	if prove(file, ver, "mipsle") == nil {
		t.Fatal("one source")
	}
	must(t, os.WriteFile(file+".github", []byte("other"), 0600))
	if prove(file, ver, "mipsle") == nil {
		t.Fatal("sources disagree")
	}
	must(t, os.WriteFile(file+".github", d, 0600))
	must(t, prove(file, ver, "mipsle"))
	publicHex = hex.EncodeToString(key)
	if prove(file, ver, "mipsle") == nil {
		t.Fatal("unsigned fallback")
	}
	must(t, os.WriteFile(file+".sig", ed25519.Sign(secret, d), 0600))
	must(t, prove(file, ver, "mipsle"))
	if prove(file, ver, "arm64") == nil || prove(file, "2026.12.22.40", "mipsle") == nil {
		t.Fatal("wrong version or arch")
	}
	must(t, os.WriteFile(file, []byte("changed"), 0600))
	if prove(file, ver, "mipsle") == nil {
		t.Fatal("changed file")
	}
}
func TestArchive(t *testing.T) {
	for _, kind := range []string{"valid", "duplicate", "missing", "path", "link", "version"} {
		path := filepath.Join(t.TempDir(), "kit.gz")
		out, e := os.Create(path)
		must(t, e)
		gz := gzip.NewWriter(out)
		tw := tar.NewWriter(gz)
		for i, f := range paths {
			name := f.name
			body := "#!/bin/sh\nKOX_VERSION=\"" + ver + "\"\n"
			flag := byte(tar.TypeReg)
			if i == 4 {
				switch kind {
				case "duplicate":
					name = paths[0].name
				case "missing":
					continue
				case "path":
					name = "../wrong"
				case "link":
					flag = tar.TypeSymlink
					body = ""
				case "version":
					body = "v1"
				}
			}
			must(t, tw.WriteHeader(&tar.Header{Name: name, Typeflag: flag, Size: int64(len(body)), Mode: 0700}))
			_, e = tw.Write([]byte(body))
			must(t, e)
		}
		must(t, tw.Close())
		must(t, gz.Close())
		must(t, out.Close())
		if (unpack(path, t.TempDir(), ver) == nil) != (kind == "valid") {
			t.Fatal(kind)
		}
	}
}
func TestVersion(t *testing.T) {
	if !newer("2026.12.22.100", ver) || newer(ver, ver) || newer("2026.12.21.999", ver) || newer("2026.12.22.40abc", ver) {
		t.Fatal("version")
	}
}

package main

import (
	"bytes"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
)

func archiveName() string { return "kox-" + runtime.GOARCH + ".tar.gz" }
func download(url, file, limit string) error {
	return run(95, "/opt/bin/curl", "-4", "--proto", "=https", "--proto-redir", "=https", "--cacert", "/opt/etc/ssl/cert.pem", "-fsSL", "--max-filesize", limit, "--max-time", "90", "-o", file, url)
}
func prove(path, version, arch string) error {
	if publicHex != "" {
		return verify(path, version, arch)
	}
	msg, e := digest(path, version, arch)
	if e != nil {
		return e
	}
	for _, source := range []string{"github", "portal"} {
		data, e := os.ReadFile(path + "." + source)
		if e != nil {
			return e
		}
		if !bytes.Equal(data, msg) {
			return fmt.Errorf("checksum mismatch: %s", source)
		}
	}
	return nil
}
func fetch(stage, version string) (string, error) {
	path := filepath.Join(stage, archiveName())
	portal := base + version + "/" + archiveName()
	github := "https://github.com/nonamenebula/kox-shield/releases/download/v" + version + "/" + archiveName()
	if publicHex == "" {
		if e := download(github+".digest", path+".github", "512"); e != nil {
			return "", errors.New("GitHub digest unavailable")
		}
		if e := download(portal+".digest", path+".portal", "512"); e != nil {
			return "", errors.New("portal digest unavailable")
		}
		if read(path+".github") != read(path+".portal") {
			return "", errors.New("release sources disagree")
		}
	} else if download(portal+".sig", path+".sig", "128") != nil && download(github+".sig", path+".sig", "128") != nil {
		return "", errors.New("signature unavailable")
	}
	if download(portal, path, "25165824") != nil && download(github, path, "25165824") != nil {
		return "", errors.New("archive unavailable")
	}
	return path, nil
}

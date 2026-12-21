package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"syscall"
	"time"
)

const dataDir = "/opt/var/lib/kox-update"
const base = "https://kox.nonamenebula.ru/static/kox-shield/releases/"

func run(seconds int, exe string, args ...string) error {
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(seconds)*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, exe, args...)
	if e := cmd.Run(); e != nil {
		return fmt.Errorf("%s: %w", filepath.Base(exe), e)
	}
	return nil
}
func exists(path string) bool { _, e := os.Stat(path); return e == nil }
func read(path string) string { b, _ := os.ReadFile(path); return strings.TrimSpace(string(b)) }
func currentVersion() (string, error) {
	b, e := os.ReadFile("/opt/bin/kox")
	if e != nil {
		return "", e
	}
	found := regexp.MustCompile(`(?m)^KOX_VERSION="([0-9.]+)"$`).FindSubmatch(b)
	if len(found) != 2 {
		return "", errors.New("invalid installed version")
	}
	return string(found[1]), nil
}
func checkBot() error {
	pid := read("/tmp/kox-bot.lock")
	if !regexp.MustCompile(`^[1-9][0-9]*$`).MatchString(pid) {
		return errors.New("bot PID unavailable")
	}
	f, e := os.Stat("/opt/bin/kox-bot")
	if e != nil {
		return e
	}
	handles, _ := filepath.Glob("/proc/" + pid + "/fd/*")
	for _, h := range handles {
		if i, e := os.Stat(h); e == nil && os.SameFile(f, i) {
			return nil
		}
	}
	return errors.New("bot is not running the installed script")
}
func checkVPN() error {
	if exists("/tmp/kox-vpn-off") {
		return nil
	}
	if e := run(15, "/opt/sbin/xray", "-test", "-config", "/opt/etc/xray/config.json"); e != nil {
		return e
	}
	if e := run(6, "pgrep", "-x", "xray"); e != nil {
		return e
	}
	return run(10, "/opt/bin/sh", "-c", ". /opt/etc/kox-lib.sh && kox_nat_redirect_ok")
}
func activeDNS() bool { m := read("/opt/etc/kox-dns/mode"); return m != "" && m != "off" }
func activate(bot, dns bool) error {
	if dns {
		if err := os.Remove("/tmp/kox-dns/args"); err != nil && !os.IsNotExist(err) {
			return err
		}
		if e := run(35, "/opt/etc/kox-dns.sh", "tick"); e != nil {
			return fmt.Errorf("DNS restart: %w", e)
		}
		if e := run(14, "/opt/sbin/kox-dnsd", "health", "127.0.0.1:53"); e != nil {
			return fmt.Errorf("router DNS: %w", e)
		}
		if e := run(6, "iptables", "-w", "-t", "nat", "-C", "OUTPUT", "-j", "KOX_DNS_OUT"); e != nil {
			return e
		}
	}
	if e := checkVPN(); e != nil {
		return e
	}
	if bot {
		if e := run(25, "/opt/etc/init.d/S90kox-bot", "restart"); e != nil {
			return e
		}
		return checkBot()
	}
	return nil
}
func driver(args []string) error {
	if len(args) == 3 && args[0] == "verify" {
		return verify(args[2], args[1], runtime.GOARCH)
	}
	if len(args) == 4 && args[0] == "digest" {
		msg, e := digest(args[3], args[1], args[2])
		if e != nil {
			return e
		}
		_, e = os.Stdout.Write(msg)
		return e
	}
	if len(args) < 1 {
		return errors.New("use check, apply or recover")
	}
	os.Setenv("PATH", "/opt/sbin:/opt/bin:/sbin:/usr/sbin:/usr/bin:/bin")
	if e := os.MkdirAll(dataDir, 0700); e != nil {
		return e
	}
	lock, e := os.OpenFile(dataDir+"/lock", os.O_CREATE|os.O_RDWR, 0600)
	if e != nil {
		return e
	}
	defer lock.Close()
	if e = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); e != nil {
		return errors.New("update in progress")
	}
	t := transaction{root: "/opt", dir: dataDir, replace: safeCopy}
	if args[0] == "recover" || args[0] == "boot-recover" {
		if !exists(t.journal()) {
			return nil
		}
		if e = t.restore(); e != nil {
			return e
		}
		if args[0] == "boot-recover" {
			return t.finish()
		}
		if e = restoreServices(exists(dataDir+"/restart-bot"), activeDNS()); e != nil {
			return e
		}
		return t.finish()
	}
	if (len(args) != 2 && len(args) != 3) || (args[0] != "apply" && args[0] != "check") {
		return errors.New("bad arguments")
	}
	if exists(t.journal()) {
		return errors.New("unfinished transaction; recover first")
	}
	version := args[1]
	current, e := currentVersion()
	if e != nil {
		return e
	}
	if !newer(version, current) {
		return errors.New("version is invalid or not newer")
	}
	stage, e := os.MkdirTemp(dataDir, "stage-")
	if e != nil {
		return e
	}
	defer os.RemoveAll(stage)
	var archive string
	if len(args) == 3 {
		if args[0] != "check" {
			return errors.New("local packages are check-only")
		}
		archive = filepath.Join(stage, "local.tar.gz")
		suffixes := []string{"", ".sig"}
		if publicHex == "" {
			suffixes = []string{"", ".github", ".portal"}
		}
		for _, ext := range suffixes {
			if e = safeCopy(args[2]+ext, archive+ext); e != nil {
				return e
			}
		}
	} else {
		archive, e = fetch(stage, version)
		if e != nil {
			return e
		}
	}
	if e = prove(archive, version, runtime.GOARCH); e != nil {
		return e
	}
	if e = unpack(archive, stage, version); e != nil {
		return e
	}
	for _, s := range paths {
		if s.name != "kox-dnsd" {
			if e = run(6, "/opt/bin/sh", "-n", filepath.Join(stage, s.name)); e != nil {
				return fmt.Errorf("%s: %w", s.name, e)
			}
		}
		if !s.dns || exists("/opt/sbin/kox-dnsd") {
			t.items = append(t.items, s)
		}
	}
	bot := checkBot() == nil
	if !bot && exists("/tmp/kox-bot.lock") {
		return errors.New("bot state ambiguous")
	}
	dns := activeDNS()
	if e = checkVPN(); e != nil {
		return e
	}
	if dns {
		if e = run(14, filepath.Join(stage, "kox-dnsd"), "health", "127.0.0.1:5053"); e != nil {
			return e
		}
	}
	fmt.Println("Целостность, версия, состав и синтаксис проверены")
	if args[0] == "check" {
		return nil
	}
	if bot {
		if e = os.WriteFile(dataDir+"/restart-bot", []byte("yes"), 0600); e != nil {
			return e
		}
	} else if e = os.Remove(dataDir + "/restart-bot"); e != nil && !os.IsNotExist(e) {
		return e
	}
	return t.apply(stage, func() error { return activate(bot, dns) }, func() error { return restoreServices(bot, dns) })
}
func restoreServices(bot, dns bool) error {
	// Old versions need their own DNS service even when their CLI lacks health.
	var errs []error
	if dns {
		os.Remove("/tmp/kox-dns/args")
		errs = append(errs, run(35, "/opt/etc/kox-dns.sh", "tick"))
	}
	if bot {
		errs = append(errs, run(25, "/opt/etc/init.d/S90kox-bot", "restart"))
	}
	return errors.Join(errs...)
}
func main() {
	if e := driver(os.Args[1:]); e != nil {
		fmt.Fprintln(os.Stderr, e)
		os.Exit(1)
	}
}

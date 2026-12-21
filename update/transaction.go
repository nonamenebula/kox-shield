package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

type transaction struct {
	root, dir string
	items     []fileSpec
	// Test seam for simulating a failed rename or an interrupted install.
	replace func(string, string) error
}

func safeCopy(src, dst string) error {
	in, e := os.Open(src)
	if e != nil {
		return e
	}
	defer in.Close()
	info, e := in.Stat()
	if e != nil {
		return e
	}
	if !info.Mode().IsRegular() {
		return errors.New("not a regular file")
	}
	out, e := os.CreateTemp(filepath.Dir(dst), ".kox-*")
	if e != nil {
		return e
	}
	defer os.Remove(out.Name())
	_, e = io.Copy(out, in)
	if e == nil {
		e = out.Chmod(info.Mode().Perm() & 0755)
	}
	if e == nil {
		e = out.Sync()
	}
	ce := out.Close()
	if e != nil {
		return e
	}
	if ce != nil {
		return ce
	}
	if e = os.Rename(out.Name(), dst); e != nil {
		return e
	}
	return syncDir(filepath.Dir(dst))
}
func syncDir(path string) error {
	f, e := os.Open(path)
	if e != nil {
		return e
	}
	defer f.Close()
	return f.Sync()
}
func (t transaction) dest(s fileSpec) string   { return filepath.Join(t.root, s.path) }
func (t transaction) backup(s fileSpec) string { return filepath.Join(t.dir, "old", s.name) }
func (t transaction) journal() string          { return filepath.Join(t.dir, "pending") }
func (t transaction) prepare() error {
	if _, e := os.Stat(t.journal()); !os.IsNotExist(e) {
		return errors.New("pending recovery")
	}
	if e := os.MkdirAll(filepath.Join(t.dir, "old"), 0700); e != nil {
		return e
	}
	var names []string
	for _, s := range t.items {
		info, e := os.Lstat(t.dest(s))
		if e != nil {
			return e
		}
		if !info.Mode().IsRegular() {
			return fmt.Errorf("unexpected destination %s", s.name)
		}
		if e = safeCopy(t.dest(s), t.backup(s)); e != nil {
			return e
		}
		names = append(names, s.name)
	}
	if e := os.WriteFile(t.journal()+".new", []byte(strings.Join(names, "\n")+"\n"), 0600); e != nil {
		return e
	}
	return safeCopy(t.journal()+".new", t.journal())
}
func (t transaction) restore() error {
	b, e := os.ReadFile(t.journal())
	if e != nil {
		return e
	}
	names := strings.Fields(string(b))
	if len(names) == 0 {
		return errors.New("empty journal")
	}
	var jobs []fileSpec
	for _, name := range names {
		found := false
		for _, s := range paths {
			if s.name == name {
				jobs = append(jobs, s)
				found = true
				break
			}
		}
		if !found {
			return errors.New("unknown journal entry")
		}
	}
	for _, s := range jobs {
		if e := safeCopy(t.backup(s), t.dest(s)); e != nil {
			return e
		}
	}
	return nil
}
func (t transaction) finish() error {
	if e := os.Remove(t.journal()); e != nil {
		return e
	}
	return syncDir(t.dir)
}
func (t transaction) apply(stage string, check, reset func() error) error {
	if e := t.prepare(); e != nil {
		return e
	}
	var err error
	for _, s := range t.items {
		err = t.replace(filepath.Join(stage, s.name), t.dest(s))
		if err != nil {
			break
		}
	}
	if err == nil {
		err = check()
	}
	if err == nil {
		return t.finish()
	}
	if e := t.restore(); e != nil {
		return fmt.Errorf("%v; restore failed: %w", err, e)
	}
	if e := reset(); e != nil {
		return fmt.Errorf("%v; old services need recovery: %w", err, e)
	}
	if e := t.finish(); e != nil {
		return e
	}
	return fmt.Errorf("previous release restored: %w", err)
}

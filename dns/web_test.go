package main

import (
	"errors"
	d "golang.org/x/net/dns/dnsmessage"
	"net/netip"
	"strings"
	"testing"
	"time"
)

func TestWebRoutes(t *testing.T) {
	w := webRoutes{pc: "192.168.1.23", until: map[string]map[string]time.Time{}, changed: make(chan struct{}, 1)}
	now := time.Now()
	observe := func(query, owner string, ttl uint32, ip [4]byte) {
		q := d.Question{Name: d.MustNewName(query), Type: d.TypeA, Class: d.ClassINET}
		m := d.Message{Header: d.Header{Response: true}, Questions: []d.Question{q}, Answers: []d.Resource{{Header: d.ResourceHeader{Name: d.MustNewName(owner), Class: d.ClassINET, TTL: ttl}, Body: &d.AResource{A: ip}}}}
		wire, err := m.Pack()
		if err != nil {
			t.Fatal(err)
		}
		w.observe(q, wire, now)
	}
	target := "nnmstatic.win."
	public := [4]byte{104, 21, 17, 86}
	for _, host := range []string{"example.org.", "nnmstatic.win.example.org.", "x.nnmstatic.win."} {
		observe(host, host, 60, public)
		observe(target, host, 60, public)
	}
	observe(target, target, 0, public)
	observe(target, target, 60, [4]byte{192, 168, 1, 1})
	if len(w.addresses(now)) != 0 {
		t.Fatal("unexpected route")
	}
	for _, ip := range []string{"127.0.0.1", "0.1.2.3", "10.1.0.1", "172.16.0.1", "169.254.1.1", "100.64.1.1", "224.0.0.1", "198.18.1.1", "240.0.0.1", "::1"} {
		if webIP(netip.MustParseAddr(ip)) {
			t.Fatal(ip)
		}
	}
	observe("NNMSTATIC.WIN.", target, 30, public)
	ips := w.addresses(now)
	if len(ips) != 1 || ips[0] != "104.21.17.86" || len(w.addresses(now.Add(30*time.Second))) != 0 {
		t.Fatal(ips)
	}
	observe(target, target, 999, [4]byte{172, 67, 175, 99})
	if len(w.addresses(now)) != 2 {
		t.Fatal("cached address lost before TTL")
	}
	if a := w.addresses(now.Add(31 * time.Second)); len(a) != 1 || a[0] != "172.67.175.99" || len(w.addresses(now.Add(300*time.Second))) != 0 {
		t.Fatal(a)
	}
	var cmds []string
	run := func(args ...string) error { cmds = append(cmds, strings.Join(args, " ")); return nil }
	if w.apply(ips, run) != nil || len(cmds) != 2 || cmds[1] != "-A KOX_WEB -p tcp -s 192.168.1.23/32 -d 104.21.17.86/32 --dport 443 -j REDIRECT --to-ports 10811" {
		t.Fatal(cmds)
	}
	cmds = nil
	if w.apply(ips, func(args ...string) error {
		run(args...)
		if args[0] == "-A" {
			return errors.New("simulate failure")
		}
		return nil
	}) == nil || len(cmds) != 3 || cmds[2] != "-F KOX_WEB" {
		t.Fatal(cmds)
	}
}

func TestWebHTTPS(t *testing.T) {
	name := d.MustNewName("nnmclub.to.")
	q := d.Question{Name: name, Type: d.TypeHTTPS, Class: d.ClassINET}
	now := time.Now()
	w := webRoutes{until: make(map[string]map[string]time.Time)}
	send := func(target string, priority uint16, hints []byte) {
		r := &d.HTTPSResource{SVCBResource: d.SVCBResource{Priority: priority, Target: d.MustNewName(target)}}
		r.SetParam(d.SVCParamIPv4Hint, hints)
		m := d.Message{Header: d.Header{Response: true}, Questions: []d.Question{q}, Answers: []d.Resource{{Header: d.ResourceHeader{Name: name, Class: d.ClassINET, TTL: 60}, Body: r}}}
		b, e := m.Pack()
		if e != nil {
			t.Fatal(e)
		}
		w.observe(q, b, now)
	}
	hints := []byte{188, 114, 97, 1, 192, 168, 1, 1}
	send("other.example.", 1, hints)
	send(".", 0, hints)
	send(".", 1, []byte{1, 2, 3})
	if len(w.addresses(now)) != 0 {
		t.Fatal("invalid hints accepted")
	}
	send(".", 1, hints)
	if ips := w.addresses(now); len(ips) != 1 || ips[0] != "188.114.97.1" || len(w.addresses(now.Add(time.Minute))) != 0 {
		t.Fatal(ips)
	}
}

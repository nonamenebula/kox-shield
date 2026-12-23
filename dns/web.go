package main

import (
	"context"
	"fmt"
	"net/netip"
	"os"
	"os/exec"
	"sort"
	"strings"
	"sync"
	"time"

	d "golang.org/x/net/dns/dnsmessage"
)

// Only exact A and same-origin HTTPS records from validated DoH replies.
// Never take destinations from the additional section or from aliases.
var webNames = []string{"nnmclub.to", "nnmstatic.win", "rutracker.org", "static.rutracker.cc"}

func webName(name string) bool {
	for _, host := range webNames {
		if name == host+"." {
			return true
		}
	}
	return false
}

func webIP(ip netip.Addr) bool {
	if !ip.Is4() || !ip.IsGlobalUnicast() || ip.IsPrivate() {
		return false
	}
	for _, prefix := range []string{"0.0.0.0/8", "100.64.0.0/10", "192.0.0.0/24", "192.0.2.0/24", "192.88.99.0/24", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24", "240.0.0.0/4"} {
		if netip.MustParsePrefix(prefix).Contains(ip) {
			return false
		}
	}
	return true
}

type webRoutes struct {
	pc      string
	mu      sync.Mutex
	until   map[string]map[string]time.Time
	changed chan struct{}
	synced  chan chan struct{}
}

func (w *webRoutes) observe(q d.Question, answer []byte, now time.Time) {
	if w == nil || (q.Type != d.TypeA && q.Type != d.TypeHTTPS) || q.Class != d.ClassINET {
		return
	}
	name := strings.ToLower(q.Name.String())
	if !webName(name) {
		return
	}
	var m d.Message
	if m.Unpack(answer) != nil || m.RCode != 0 || m.Truncated || !m.Response {
		return
	}
	next := make(map[string]time.Time)
	for _, rr := range m.Answers {
		if rr.Header.Type != q.Type || rr.Header.Class != d.ClassINET || !strings.EqualFold(name, rr.Header.Name.String()) || rr.Header.TTL == 0 {
			continue
		}
		var data []byte
		switch v := rr.Body.(type) {
		case *d.AResource:
			data = v.A[:]
		case *d.HTTPSResource:
			if v.Priority == 0 || v.Target.String() != "." {
				continue
			}
			if port, ok := v.GetParam(d.SVCParamPort); ok && string(port) != "\x01\xbb" {
				continue
			}
			data, _ = v.GetParam(d.SVCParamIPv4Hint)
			if len(data)%4 != 0 || len(data) > 32 {
				continue
			}
		default:
			continue
		}
		for len(data) >= 4 {
			ip := netip.AddrFrom4([4]byte(data[:4]))
			data = data[4:]
			if !webIP(ip) {
				continue
			}
			next[ip.String()] = now.Add(time.Duration(min(rr.Header.TTL, 300)) * time.Second)
			if len(next) > 8 {
				return
			}
		}
	}
	w.mu.Lock()
	// The Keenetic and browser caches can still use an earlier address.
	for ip, end := range w.until[name] {
		if current, fresh := next[ip]; now.Before(end) && ((!fresh && len(next) < 8) || (fresh && end.After(current))) {
			next[ip] = end
		}
	}
	added := false
	for ip := range next {
		if !w.until[name][ip].After(now) {
			added = true
			break
		}
	}
	w.until[name] = next
	w.mu.Unlock()
	// Give new addresses a bounded head start before the client sees the reply.
	if added && w.synced != nil {
		done := make(chan struct{})
		timer := time.NewTimer(450 * time.Millisecond)
		defer timer.Stop()
		select {
		case w.synced <- done:
			select {
			case <-done:
			case <-timer.C:
			}
			return
		case <-timer.C:
		}
	}
	select {
	case w.changed <- struct{}{}:
	default:
	}
}

func (w *webRoutes) addresses(now time.Time) []string {
	w.mu.Lock()
	defer w.mu.Unlock()
	unique := map[string]bool{}
	for _, set := range w.until {
		for ip, end := range set {
			if now.Before(end) {
				unique[ip] = true
			}
		}
	}
	var result []string
	for ip := range unique {
		result = append(result, ip)
	}
	sort.Strings(result)
	return result
}

func (w *webRoutes) apply(ips []string, run func(...string) error) error {
	if err := run("-F", "KOX_WEB"); err != nil {
		return err
	}
	for _, ip := range ips {
		if err := run("-A", "KOX_WEB", "-p", "tcp", "-s", w.pc+"/32", "-d", ip+"/32", "--dport", "443", "-j", "REDIRECT", "--to-ports", "10811"); err != nil {
			_ = run("-F", "KOX_WEB")
			return err
		}
	}
	return nil
}

func webNAT(args ...string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	return exec.CommandContext(ctx, "iptables", append([]string{"-w", "-t", "nat"}, args...)...).Run()
}

func (w *webRoutes) maintain(state string) {
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	previous := "?"
	for {
		var done chan struct{}
		select {
		case done = <-w.synced:
		case <-ticker.C:
		case <-w.changed:
		}
		ips := w.addresses(time.Now())
		key := strings.Join(ips, ",")
		if key != previous {
			if err := w.apply(ips, webNAT); err != nil {
				previous = "?"
				_ = os.WriteFile(state+"/web", []byte("ERROR\n"), 0600)
			} else {
				previous = key
				_ = os.WriteFile(state+"/web", []byte(fmt.Sprintf("%s %d\n", w.pc, len(ips))), 0600)
			}
		}
		if done != nil {
			close(done)
		}
	}
}

func (w *webRoutes) prime(r *resolver, host string) {
	name := host + "."
	for {
		r.answer(query(host), false)
		msg := d.Message{Header: d.Header{ID: 78, RecursionDesired: true}, Questions: []d.Question{{Name: d.MustNewName(name), Type: d.TypeHTTPS, Class: d.ClassINET}}}
		b, _ := msg.Pack()
		r.answer(b, false)
		w.mu.Lock()
		wait := 4 * time.Minute
		if len(w.until[name]) == 0 {
			wait = time.Minute
		}
		for _, end := range w.until[name] {
			if remaining := time.Until(end); remaining > 0 {
				wait = min(wait, remaining*3/4)
			} else {
				wait = min(wait, time.Minute)
			}
		}
		w.mu.Unlock()
		time.Sleep(max(wait, 10*time.Second))
	}
}

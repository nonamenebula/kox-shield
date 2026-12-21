package main

import (
	d "golang.org/x/net/dns/dnsmessage"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func simulated(t *testing.T, code d.RCode, large bool) *upstream {
	t.Helper()
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		var m d.Message
		if m.Unpack(b) != nil {
			w.WriteHeader(400)
			return
		}
		m.Response = true
		m.RCode = code
		if large {
			for i := 0; i < 60; i++ {
				m.Answers = append(m.Answers, d.Resource{Header: d.ResourceHeader{Name: m.Questions[0].Name, Class: d.ClassINET, TTL: 120}, Body: &d.AResource{A: [4]byte{192, 0, 2, 1}}})
			}
		}
		a, _ := m.Pack()
		w.Header().Set("Content-Type", "application/dns-message")
		w.Write(a)
	}))
	t.Cleanup(srv.Close)
	return &upstream{endpoint: srv.URL, client: srv.Client()}
}
func TestFallback(t *testing.T) {
	bad := simulated(t, 3, false)
	good := simulated(t, 0, false)
	r := resolver{list: []*upstream{bad, good}}
	for range 2 {
		if a := r.answer(query("youtube.com"), true); len(a) < 12 || a[3]&15 != 0 {
			t.Fatal("no fallback")
		}
	}
	if bad.retry.Load() <= time.Now().Unix() {
		t.Fatal("missing backoff")
	}
	bad.retry.Store(0)
	if a := r.answer(query("missing.example"), false); a[3]&15 != 3 {
		t.Fatal("NXDOMAIN lost")
	}
}
func TestTruncation(t *testing.T) {
	r := resolver{list: []*upstream{simulated(t, 0, true)}}
	if a := r.answer(query("example.com"), true); len(a) > 512 || a[2]&2 == 0 {
		t.Fatal("expected TC")
	}
	if a := r.answer(query("example.com"), false); len(a) <= 512 {
		t.Fatal("TCP truncated")
	}
}
func TestFailure(t *testing.T) {
	r := resolver{}
	if r.answer([]byte{1}, true) != nil {
		t.Fatal("bad input")
	}
	if a := r.answer(query("example.com"), true); a[3]&15 != 2 {
		t.Fatal("expected servfail")
	}
	if len(routes("vpn", "")) != 0 || len(routes("vpn", "127.0.0.1:11888")) != 2 || len(routes("direct", "")) != 3 {
		t.Fatal("policy")
	}
}
func TestLocalAndDownloads(t *testing.T) {
	for _, n := range []string{"my.keenetic.net.", "pc.lan.", "1.1.168.192.in-addr.arpa.", "4.3.20.172.in-addr.arpa."} {
		if !local(n) {
			t.Error(n)
		}
	}
	for _, n := range []string{"youtube.com.", "8.8.8.8.in-addr.arpa."} {
		if local(n) {
			t.Error(n)
		}
	}
	if !psDownload("cdn.dl.playstation.net.") || psDownload("notdl.playstation.net.") {
		t.Fatal("PS domains")
	}
}
func TestInvalidReplies(t *testing.T) {
	b := query("youtube.com")
	var m d.Message
	m.Unpack(b)
	q := m.Questions[0]
	if validate(b, b, q) == nil {
		t.Fatal("accepted query")
	}
	m.Response = true
	m.ID++
	a, _ := m.Pack()
	if validate(b, a, q) == nil {
		t.Fatal("wrong ID")
	}
	m.ID--
	m.Questions[0].Name = d.MustNewName("example.org.")
	a, _ = m.Pack()
	if validate(b, a, q) == nil {
		t.Fatal("wrong name")
	}
}

func TestHealthQuorum(t *testing.T) {
	for _, tc := range []struct {
		ok   map[string]bool
		want bool
	}{
		{map[string]bool{"wikipedia.org": true, "github.com": true}, true},
		{map[string]bool{"youtube.com": true}, false},
		{nil, false},
	} {
		got := healthy("", func(_, name string, udp bool) bool { return udp || tc.ok[name] })
		if got != tc.want {
			t.Fatal(tc)
		}
	}
}

// KOX DNS forwards DNS wire messages without rewriting records or TTLs.
// The Keenetic system resolver continues to cache answers.
package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync/atomic"
	"time"

	d "golang.org/x/net/dns/dnsmessage"
)

type upstream struct {
	name, endpoint string
	client         *http.Client
	failures       atomic.Int32
	retry          atomic.Int64
}

func provider(name, host, ip, socks string) *upstream {
	t := &http.Transport{ForceAttemptHTTP2: true, MaxConnsPerHost: 6, IdleConnTimeout: 60 * time.Second, MaxResponseHeaderBytes: 8192}
	if socks != "" {
		t.Proxy = http.ProxyURL(&url.URL{Scheme: "socks5", Host: socks})
		name = "vpn-" + name
	}
	// For SOCKS the destination must also be an IP, not a local DNS lookup.
	if socks == "" {
		t.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, "tcp4", ip+":443")
		}
	}
	if socks != "" {
		host = ip
	}
	return &upstream{name: name, endpoint: "https://" + host + "/dns-query", client: &http.Client{Timeout: 1500 * time.Millisecond, Transport: t, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}}
}
func routes(mode, proxy string) []*upstream {
	var list []*upstream
	if mode != "vpn" {
		for _, v := range [][3]string{{"cloudflare", "cloudflare-dns.com", "1.1.1.1"}, {"google", "dns.google", "8.8.8.8"}, {"quad9", "dns.quad9.net", "9.9.9.9"}} {
			if mode == "auto" || mode == "direct" || mode == v[0] {
				list = append(list, provider(v[0], v[1], v[2], ""))
			}
		}
	}
	if (mode == "auto" || mode == "vpn") && proxy != "" {
		list = append(list, provider("cloudflare", "", "1.1.1.1", proxy), provider("google", "", "8.8.8.8", proxy))
	}
	return list
}
func (u *upstream) exchange(ctx context.Context, b []byte, q d.Question) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, "POST", u.endpoint, bytes.NewReader(b))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/dns-message")
	req.Header.Set("Accept", "application/dns-message")
	res, err := u.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	if res.StatusCode != 200 || strings.Split(res.Header.Get("Content-Type"), ";")[0] != "application/dns-message" {
		return nil, errors.New("bad DoH response")
	}
	a, err := io.ReadAll(io.LimitReader(res.Body, 65536))
	if err != nil || len(a) > 65535 {
		return nil, errors.New("bad length")
	}
	return a, validate(b, a, q)
}
func validate(b, a []byte, q d.Question) error {
	var m d.Message
	if m.Unpack(a) != nil || !m.Response || m.ID != binary.BigEndian.Uint16(b) || len(m.Questions) != 1 || m.Questions[0].Type != q.Type || m.Questions[0].Class != q.Class || !strings.EqualFold(m.Questions[0].Name.String(), q.Name.String()) || m.Truncated || (m.RCode != 0 && m.RCode != 3) {
		return errors.New("bad DNS response")
	}
	return nil
}
func query(domain string) []byte {
	m := d.Message{Header: d.Header{ID: 77, RecursionDesired: true}, Questions: []d.Question{{Name: d.MustNewName(domain + "."), Type: d.TypeA, Class: d.ClassINET}}}
	b, _ := m.Pack()
	return b
}
func privateReverse(name string) bool {
	for _, suffix := range []string{".10.in-addr.arpa.", ".168.192.in-addr.arpa.", ".127.in-addr.arpa.", ".254.169.in-addr.arpa.", ".d.f.ip6.arpa.", ".c.f.ip6.arpa.", ".8.e.f.ip6.arpa."} {
		if strings.HasSuffix(name, suffix) {
			return true
		}
	}
	labels := strings.Split(name, ".")
	if len(labels) == 7 && strings.HasSuffix(name, ".172.in-addr.arpa.") {
		for i := 16; i <= 31; i++ {
			if labels[2] == fmt.Sprint(i) {
				return true
			}
		}
	}
	return false
}
func psDownload(name string) bool {
	name = "." + strings.ToLower(name)
	return strings.HasSuffix(name, ".dl.playstation.net.") || strings.HasSuffix(name, ".update.playstation.net.") || strings.HasSuffix(name, ".psndl.net.")
}
func local(name string) bool {
	name = strings.ToLower(name)
	return strings.Count(name, ".") < 2 || strings.HasSuffix(name, ".local.") || strings.HasSuffix(name, ".lan.") || strings.HasSuffix(name, ".home.arpa.") || privateReverse(name) || name == "my.keenetic.net." || name == "my.router.net."
}
func known(name string) bool {
	switch strings.ToLower(name) {
	case "youtube.com.", "www.youtube.com.", "googlevideo.com.", "whatsapp.com.", "telegram.org.", "github.com.", "wikipedia.org.", "kox.nonamenebula.ru.":
		return true
	}
	return false
}

type resolver struct {
	web       *webRoutes
	list      []*upstream
	downloads []*upstream
	full      bool
	state     string
	last      atomic.Pointer[upstream]
}

func (r *resolver) answer(b []byte, udp bool) []byte {
	var m d.Message
	if m.Unpack(b) != nil || m.Response || m.OpCode != 0 || len(m.Questions) != 1 || m.Questions[0].Class != d.ClassINET {
		return nil
	}
	q := m.Questions[0]
	limit := 512
	for _, a := range m.Additionals {
		if a.Header.Type == d.TypeOPT {
			limit = max(512, min(1232, int(a.Header.Class)))
		}
	}
	fail := func(tc bool) []byte {
		out := d.Message{Header: d.Header{ID: m.ID, Response: true, RecursionDesired: m.RecursionDesired, RecursionAvailable: true, RCode: d.RCodeServerFailure}, Questions: m.Questions}
		if tc {
			out.Truncated = true
			out.RCode = 0
		}
		a, _ := out.Pack()
		return a
	}
	if local(q.Name.String()) {
		if !r.full {
			out := d.Message{Header: d.Header{ID: m.ID, Response: true, RecursionDesired: m.RecursionDesired, RecursionAvailable: true, RCode: d.RCodeNameError}, Questions: m.Questions}
			a, _ := out.Pack()
			return a
		}
		a, err := ask("127.0.0.1:53", b, udp)
		if err != nil {
			return fail(false)
		}
		return a
	}
	ctx, cancel := context.WithTimeout(context.Background(), 6500*time.Millisecond)
	defer cancel()
	servers := r.list
	if len(r.downloads) > 0 && psDownload(q.Name.String()) {
		servers = r.downloads
	}
	for _, u := range servers {
		if ctx.Err() != nil {
			break
		}
		if time.Now().Unix() < u.retry.Load() {
			continue
		}
		a, err := u.exchange(ctx, b, q)
		if err != nil || (a[3]&15 == 3 && known(q.Name.String())) {
			if u.failures.Add(1) >= 2 {
				u.retry.Store(time.Now().Unix() + 30)
			}
			continue
		}
		u.failures.Store(0)
		r.web.observe(q, a, time.Now())
		if r.state != "" && r.last.Swap(u) != u {
			os.WriteFile(r.state, []byte(u.name+"\n"), 0600)
		}
		if udp && len(a) > limit {
			return fail(true)
		}
		return a
	}
	return fail(false)
}
func readTCP(c net.Conn) ([]byte, error) {
	var n uint16
	if err := binary.Read(c, binary.BigEndian, &n); err != nil {
		return nil, err
	}
	b := make([]byte, n)
	_, err := io.ReadFull(c, b)
	return b, err
}
func writeTCP(c net.Conn, b []byte) error {
	_, err := c.Write(append(binary.BigEndian.AppendUint16(nil, uint16(len(b))), b...))
	return err
}
func ask(addr string, b []byte, udp bool) ([]byte, error) {
	protocol := "tcp4"
	if udp {
		protocol = "udp4"
	}
	c, e := net.DialTimeout(protocol, addr, time.Second)
	if e != nil {
		return nil, e
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(8 * time.Second))
	if !udp {
		if err := writeTCP(c, b); err != nil {
			return nil, err
		}
		return readTCP(c)
	}
	if _, e = c.Write(b); e != nil {
		return nil, e
	}
	a := make([]byte, 4096)
	n, e := c.Read(a)
	return a[:n], e
}
func serve(addr string, r *resolver, allow map[string]bool) {
	udp, e := net.ListenPacket("udp4", addr)
	if e != nil {
		panic(e)
	}
	tcp, e := net.Listen("tcp4", addr)
	if e != nil {
		panic(e)
	}
	allowed := func(a net.Addr) bool { ip, _, _ := net.SplitHostPort(a.String()); return allow[ip] }
	slots := make(chan struct{}, 64)
	go func() {
		for {
			c, err := tcp.Accept()
			if err != nil {
				panic(err)
			}
			if !allowed(c.RemoteAddr()) {
				c.Close()
				continue
			}
			select {
			case slots <- struct{}{}:
			default:
				c.Close()
				continue
			}
			go func() {
				defer func() { c.Close(); <-slots }()
				for i := 0; i < 16; i++ {
					c.SetDeadline(time.Now().Add(9 * time.Second))
					b, e := readTCP(c)
					if e != nil {
						return
					}
					a := r.answer(b, false)
					if len(a) == 0 || writeTCP(c, a) != nil {
						return
					}
				}
			}()
		}
	}()
	go func() {
		for {
			b := make([]byte, 4096)
			n, p, err := udp.ReadFrom(b)
			if err != nil {
				panic(err)
			}
			if !allowed(p) {
				continue
			}
			select {
			case slots <- struct{}{}:
			default:
				continue
			}
			go func() {
				defer func() { <-slots }()
				if a := r.answer(b[:n], true); len(a) > 0 {
					udp.WriteTo(a, p)
				}
			}()
		}
	}()
}
func main() {
	if len(os.Args) < 3 {
		os.Exit(2)
	}
	if os.Args[1] == "health" {
		if !healthy(os.Args[2], probe) {
			os.Exit(1)
		}
		return
	}
	if os.Args[1] == "test" {
		if !diagnostics(os.Args[2], os.Args[3:]) {
			os.Exit(1)
		}
		return
	}
	if len(os.Args) != 7 || os.Args[1] != "serve" {
		os.Exit(2)
	}
	mode, proxy, lan, clients, state := os.Args[2], os.Args[3], os.Args[4], os.Args[5], os.Args[6]
	list := routes(mode, proxy)
	if len(list) == 0 {
		os.Exit(2)
	}
	allow := map[string]bool{"127.0.0.1": true}
	addrs, _ := net.InterfaceAddrs()
	for _, a := range addrs {
		if ip, _, e := net.ParseCIDR(a.String()); e == nil {
			allow[ip.String()] = true
		}
	}
	if net.ParseIP(lan) != nil {
		allow[lan] = true
	}
	primary := &resolver{list: list, state: state + "/resolver"}
	if pc := os.Getenv("KOX_WEB_PC"); pc != "" && strings.HasPrefix(pc, "192.168.") && net.ParseIP(pc) != nil && net.ParseIP(pc).String() == pc {
		w := &webRoutes{pc: pc, until: make(map[string]map[string]time.Time), changed: make(chan struct{}, 1), synced: make(chan chan struct{})}
		primary.web = w
		go w.maintain(state)
		for _, host := range webNames {
			go w.prime(primary, host)
		}
	}
	serve("127.0.0.1:5053", primary, allow)
	if clients != "" && net.ParseIP(lan) != nil {
		allowFull := map[string]bool{"127.0.0.1": true, lan: true}
		for _, ip := range strings.Split(clients, ",") {
			allowFull[ip] = true
		}
		f := routes("vpn", proxy)
		if mode != "vpn" && os.Getenv("KOX_DNS_REQUIRE_VPN") != "1" {
			for _, server := range list {
				if !strings.HasPrefix(server.name, "vpn-") {
					f = append(f, server)
				}
			}
		}
		serve(lan+":5054", &resolver{list: f, downloads: list, full: true, state: state + "/full"}, allowFull)
	}
	select {}
}

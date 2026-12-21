package main

import (
	"bufio"
	"fmt"
	ct "github.com/ti-mo/conntrack"
	"net"
	"net/netip"
	"os"
	"strconv"
	"strings"
)

// Keenetic's vendor attributes are incompatible with stock conntrack dumps.
// Read the text tuples, delete only affected IPv4 UDP/53 entries.
func init() {
	if len(os.Args) < 2 || os.Args[1] != "reset-dns" {
		return
	}
	c, e := ct.Dial(nil)
	if e != nil {
		fmt.Println(e)
		os.Exit(1)
	}
	file, e := os.Open("/proc/net/nf_conntrack")
	if e != nil {
		fmt.Println(e)
		os.Exit(1)
	}
	local := map[string]bool{}
	addrs, _ := net.InterfaceAddrs()
	for _, a := range addrs {
		if ip, _, e := net.ParseCIDR(a.String()); e == nil {
			local[ip.String()] = true
		}
	}
	targets := map[string]bool{}
	for _, a := range os.Args[2:] {
		targets[a] = true
	}
	count := 0
	sc := bufio.NewScanner(file)
	for sc.Scan() {
		line := sc.Text()
		if !strings.HasPrefix(line, "ipv4") || !strings.Contains(line, " udp ") || !strings.Contains(line, " dport=53 ") {
			continue
		}
		var src, dst, port, dp []string
		for _, f := range strings.Fields(line) {
			k, v, _ := strings.Cut(f, "=")
			switch k {
			case "src":
				src = append(src, v)
			case "dst":
				dst = append(dst, v)
			case "sport":
				port = append(port, v)
			case "dport":
				dp = append(dp, v)
			}
		}
		if len(src) != 2 || len(dst) != 2 || len(port) != 2 || len(dp) != 2 || dp[0] != "53" {
			continue
		}
		if !(local[src[0]] && targets[dst[0]]) && !(local[src[1]] && (port[1] == "5053" || port[1] == "5054")) {
			continue
		}
		p, err := strconv.ParseUint(port[0], 10, 16)
		if err != nil {
			continue
		}
		t := ct.NewFlow(17, 0, netip.MustParseAddr(src[0]), netip.MustParseAddr(dst[0]), uint16(p), 53, 1, 0)
		if e := c.Delete(ct.Flow{TupleOrig: t.TupleOrig}); e != nil {
			fmt.Println(e)
			os.Exit(1)
		}
		count++
	}
	if sc.Err() != nil {
		os.Exit(1)
	}
	fmt.Println("DNS mappings reset", count)
	c.Close()
	os.Exit(0)
}

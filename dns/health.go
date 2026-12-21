package main

import (
	"fmt"
	d "golang.org/x/net/dns/dnsmessage"
	"time"
)

// No single filtered domain may trigger fallback to the ISP's resolver.
func healthy(addr string, probe func(string, string, bool) bool) bool {
	names := []string{"youtube.com", "wikipedia.org", "github.com"}
	result := make(chan bool, len(names))
	for _, name := range names {
		go func() { result <- probe(addr, name, true) && probe(addr, name, false) }()
	}
	deadline := time.NewTimer(9 * time.Second)
	defer deadline.Stop()
	good := 0
	for range names {
		select {
		case ok := <-result:
			if ok {
				good++
			}
		case <-deadline.C:
			return good >= 2
		}
	}
	return good >= 2
}
func probe(addr, name string, udp bool) bool {
	b := query(name)
	a, err := ask(addr, b, udp)
	var response, request d.Message
	if err != nil || request.Unpack(b) != nil || validate(b, a, request.Questions[0]) != nil || response.Unpack(a) != nil || response.RCode != 0 {
		return false
	}
	for _, ans := range response.Answers {
		if ans.Header.Type == d.TypeA && ans.Header.Class == d.ClassINET {
			return true
		}
	}
	return false
}
func diagnostics(addr string, names []string) bool {
	if len(names) == 0 {
		return false
	}
	good := true
	for _, name := range names {
		for _, udp := range []bool{true, false} {
			ok := probe(addr, name, udp)
			fmt.Println(name, map[bool]string{true: "UDP", false: "TCP"}[udp], map[bool]string{true: "OK", false: "FAIL"}[ok])
			good = good && ok
		}
	}
	return good
}

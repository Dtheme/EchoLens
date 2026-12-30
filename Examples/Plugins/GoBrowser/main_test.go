package main

import (
	"net/url"
	"strings"
	"testing"
)

func TestOpenPreviews(t *testing.T) {
	for input, expected := range map[string]string{
		"example.com": "https://example.com",
		"https://example.com/a%20b?x=one&x=two#Keep": "https://example.com/a%20b?x=one&x=two#Keep",
		"HTTP://example.com:8080/":                   "HTTP://example.com:8080/",
		"http://127.0.0.1:9123/":                     "http://127.0.0.1:9123/",
		"[::1]:3000":                                 "https://[::1]:3000",
		"例子.测试/中文":                                   "https://例子.测试/中文",
	} {
		r := (request{Command: "open", Query: input}).preview()
		if len(r.Items) != 1 || r.Items[0].Text != expected {
			t.Errorf("input %q gave %+v", input, r)
		}
	}
	for _, input := range []string{"", "//example.com", "file:///tmp", "javascript:alert(1)", "ftp://example.com", "http://", "not a link", "https://a@b.example", "https://a.example:99999", "https://a.example:", "https://a\\b.example", "a..example", "example.com\nxxx", "-test.com", "example.com/%xx"} {
		r := (request{Command: "open", Query: input}).preview()
		if len(r.Items) != 0 || r.Message == "" {
			t.Errorf("unexpectedly accepted %q", input)
		}
	}
	q := request{Command: "open", Query: "example.com", Settings: map[string]string{"autoHTTPS": "false"}}
	if len(q.preview().Items) > 0 {
		t.Error("disabled HTTPS completion ignored")
	}
}

func TestInvalidAddressAndQueryEscapes(t *testing.T) {
	for _, text := range []string{"http://999.0.0.1", "127.1", "example.org/?key=%q", "example.org/?key=%xx"} {
		if address(text, true) != "" {
			t.Errorf("accepted malformed address %q", text)
		}
	}
	const good = "https://example.org/?q=%25&v=a+b"
	if address(good, true) != good {
		t.Error("valid query was modified")
	}
}

func TestGoogleQueryEscapingAndOptions(t *testing.T) {
	q := request{Command: "google", Query: "C++ & 汉字 #? = 😀"}
	for _, exact := range []bool{false, true} {
		want := q.Query
		if exact {
			q.Settings = map[string]string{"exact": "true", "language": "zh-CN"}
			want = "\"" + want + "\""
		}
		r := q.preview()
		if len(r.Items) != 1 {
			t.Fatal(r)
		}
		u, err := url.Parse(r.Items[0].Text)
		if err != nil || u.Scheme != "https" || u.Host != "www.google.com" || u.Path != "/search" || u.Query().Get("q") != want || (u.Query().Get("hl") == "zh-CN") != exact {
			t.Fatalf("unexpected search %s", r.Items[0].Text)
		}
	}
	q.Query = strings.Repeat("汉", 8000)
	if len(q.preview().Items) > 0 {
		t.Error("encoded URL too long")
	}
}

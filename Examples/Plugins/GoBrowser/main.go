package main

import (
	"encoding/json"
	"net"
	"net/url"
	"os"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

type request struct {
	Version  int
	Command  string
	Query    string
	Language string
	Settings map[string]string
}

type item struct {
	Text string `json:"text"`
}

type response struct {
	Version int    `json:"version"`
	Items   []item `json:"items"`
	Message string `json:"message,omitempty"`
}

func (q request) fail(zh, en string) response {
	if strings.HasPrefix(q.Language, "zh") {
		return response{1, []item{}, zh}
	}
	return response{1, []item{}, en}
}

func validHost(host string) bool {
	if host == "" || len(host) > 253 {
		return false
	}
	if strings.EqualFold(host, "localhost") || net.ParseIP(host) != nil {
		return true
	}
	if strings.Trim(host, "0123456789.") == "" {
		return false
	}
	labels := strings.Split(strings.TrimSuffix(host, "."), ".")
	if len(labels) < 2 {
		return false
	}
	for _, label := range labels {
		if len(label) == 0 || len(label) > 63 || strings.HasPrefix(label, "-") || strings.HasSuffix(label, "-") {
			return false
		}
		for _, r := range label {
			if !unicode.IsLetter(r) && !unicode.IsDigit(r) && r != '-' {
				return false
			}
		}
	}
	return true
}

func address(raw string, autoHTTPS bool) string {
	if strings.Contains(raw, "\\") || strings.IndexFunc(raw, unicode.IsSpace) >= 0 {
		return ""
	}
	if !strings.HasPrefix(strings.ToLower(raw), "https://") && !strings.HasPrefix(strings.ToLower(raw), "http://") {
		if !autoHTTPS || strings.HasPrefix(raw, "/") {
			return ""
		}
		raw = "https://" + raw
	}
	u, err := url.Parse(raw)
	if err != nil || u.User != nil || !validHost(u.Hostname()) || strings.HasSuffix(u.Host, ":") {
		return ""
	}
	if _, err := url.QueryUnescape(u.RawQuery); err != nil {
		return ""
	}
	if port := u.Port(); port != "" {
		if n, err := strconv.Atoi(port); err != nil || n <= 0 || n > 65535 {
			return ""
		}
	}
	return raw
}

func (q request) preview() response {
	text := strings.TrimSpace(q.Query)
	if text == "" || utf8.RuneCountInString(text) > 8000 || strings.IndexFunc(text, unicode.IsControl) >= 0 {
		return q.fail("请输入 1 至 8,000 个字符。", "Enter 1 to 8,000 characters.")
	}
	var target string
	switch q.Command {
	case "open":
		target = address(text, q.Settings["autoHTTPS"] != "false")
		if target == "" {
			return q.fail("请输入有效的 HTTP 或 HTTPS 链接，不要包含账号和密码。", "Enter a valid HTTP or HTTPS link without credentials.")
		}
	case "google":
		if q.Settings["exact"] == "true" {
			text = "\"" + text + "\""
		}
		params := url.Values{"q": {text}}
		switch lang := q.Settings["language"]; lang {
		case "zh-CN", "zh-TW", "en", "ja", "ko", "fr", "de", "es":
			params.Set("hl", lang)
		}
		target = "https://www.google.com/search?" + strings.ReplaceAll(params.Encode(), "+", "%20")
	}
	if utf8.RuneCountInString(target) > 8000 {
		return q.fail("网址过长，请缩短输入。", "The URL is too long. Shorten the input.")
	}
	return response{Version: 1, Items: []item{{target}}}
}

func main() {
	var q request
	if err := json.NewDecoder(os.Stdin).Decode(&q); err != nil || q.Version != 1 || (q.Command != "open" && q.Command != "google") {
		os.Exit(2)
	}
	if err := json.NewEncoder(os.Stdout).Encode(q.preview()); err != nil {
		os.Exit(1)
	}
}

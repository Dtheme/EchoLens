package main

import (
	"encoding/json"
	"os"
	"strconv"
	"strings"
	"unicode/utf8"
)

type request struct {
	Version  int               `json:"version"`
	Command  string            `json:"command"`
	Query    string            `json:"query"`
	Language string            `json:"language"`
	Settings map[string]string `json:"settings"`
}

type item struct {
	Text     string `json:"text"`
	Subtitle string `json:"subtitle"`
}

type response struct {
	Version int    `json:"version"`
	Items   []item `json:"items"`
	Message string `json:"message,omitempty"`
}

func preview(r request) response {
	points, bytes, invalid := "Code points", "UTF-8 bytes", "Enter text"
	if strings.HasPrefix(r.Language, "zh") {
		points, bytes, invalid = "码点", "UTF-8 字节", "请输入文本"
	}
	count := utf8.RuneCountInString(r.Query)
	if r.Version != 1 || r.Command != "__KEYWORD__" || strings.TrimSpace(r.Query) == "" || count > 8000 {
		return response{1, []item{}, invalid}
	}
	items := []item{{strconv.Itoa(count), points}}
	if r.Settings["includeBytes"] != "false" {
		items = append(items, item{strconv.Itoa(len(r.Query)), bytes})
	}
	return response{Version: 1, Items: items}
}

func main() {
	var r request
	if json.NewDecoder(os.Stdin).Decode(&r) != nil || json.NewEncoder(os.Stdout).Encode(preview(r)) != nil {
		os.Exit(1)
	}
}

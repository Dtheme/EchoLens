use icu_properties::{props::GeneralCategory, CodePointMapData};
use serde_json::{json, Map, Value};
use std::fmt::Write;
use url::{form_urlencoded, Url};

fn needs_escape(c: char) -> bool {
    (c.is_control() && c != '\n')
        || (c != '\u{200d}'
            && !c.is_ascii()
            && CodePointMapData::<GeneralCategory>::new().get(c) == GeneralCategory::Format)
}

fn safe_line(text: &str) -> bool {
    !text.trim().is_empty()
        && !text
            .chars()
            .any(|c| matches!(c, '\n' | '\u{2028}' | '\u{2029}') || needs_escape(c))
}

// Preserve JSON string values without placing invisible controls in the host's labels.
fn display_json(text: String) -> String {
    if !text.chars().any(needs_escape) {
        return text;
    }
    let mut escaped = String::with_capacity(text.len());
    for c in text.chars() {
        if needs_escape(c) {
            for unit in c.encode_utf16(&mut [0; 2]) {
                write!(escaped, "\\u{unit:04x}").unwrap();
            }
        } else {
            escaped.push(c);
        }
    }
    escaped
}

fn row(text: &str, subtitle: &str) -> Value {
    json!({"text":text, "subtitle":subtitle})
}

pub fn json_rows(query: &str, zh: bool, settings: &Value) -> Result<Vec<Value>, String> {
    let (pointer, source) = if query.starts_with('/') {
        query.split_once(char::is_whitespace).unwrap_or((query, ""))
    } else {
        ("", query)
    };
    let document: Value = serde_json::from_str(source.trim()).map_err(|error| {
        if zh {
            format!(
                "JSON 第 {} 行第 {} 列附近有误。",
                error.line(),
                error.column()
            )
        } else {
            format!(
                "Invalid JSON near line {}, column {}.",
                error.line(),
                error.column()
            )
        }
    })?;
    if pointer
        .split('~')
        .skip(1)
        .any(|rest| !rest.starts_with(['0', '1']))
    {
        return Err(if zh {
            "JSON 路径中请用 ~0 表示 ~，用 ~1 表示 /。"
        } else {
            "Use ~0 for ~ and ~1 for / in JSON pointers."
        }
        .to_owned());
    }
    let value = document.pointer(pointer).ok_or_else(|| {
        if zh {
            "找不到这个 JSON 路径。"
        } else {
            "JSON pointer not found."
        }
        .to_owned()
    })?;
    let mut items = Vec::new();
    if let Some(text) = value.as_str().filter(|s| safe_line(s)) {
        items.push(row(text, if zh { "文本值" } else { "Text value" }));
    }
    let pretty = display_json(serde_json::to_string_pretty(value).unwrap());
    let compact = display_json(value.to_string());
    let has_pretty = crate::within_limit(&pretty) && pretty != compact;
    if has_pretty {
        items.push(row(&pretty, if zh { "格式化" } else { "Pretty JSON" }));
    }
    items.push(row(&compact, if zh { "紧凑 JSON" } else { "Compact JSON" }));
    if has_pretty && settings["jsonFirst"] == "compact" {
        let last = items.len() - 1;
        items.swap(last - 1, last);
    }
    if settings["fields"] == "false" {
        return Ok(items);
    }
    let fields: Vec<_> = match value {
        Value::Object(map) => map.iter().map(|(k, v)| (k.clone(), v)).take(8).collect(),
        Value::Array(array) => array
            .iter()
            .enumerate()
            .map(|(i, v)| (i.to_string(), v))
            .take(8)
            .collect(),
        _ => vec![],
    };
    for (key, child) in fields {
        if !safe_line(&key) || key.chars().count() > 36 {
            continue;
        }
        let path = format!("/{}", key.replace('~', "~0").replace('/', "~1"));
        let text = child
            .as_str()
            .filter(|s| safe_line(s))
            .map(str::to_owned)
            .unwrap_or_else(|| display_json(child.to_string()));
        items.push(row(&text, &path));
    }
    Ok(items)
}

fn tracking(key: &str) -> bool {
    let lower = key.to_ascii_lowercase();
    lower.starts_with("utm_")
        || matches!(
            lower.as_str(),
            "gclid" | "dclid" | "fbclid" | "msclkid" | "mc_cid" | "mc_eid"
        )
}

pub fn url_rows(query: &str, zh: bool) -> Result<Vec<Value>, String> {
    let invalid = if zh {
        "请提供不含账号密码的 HTTP 或 HTTPS 链接。"
    } else {
        "Enter an HTTP or HTTPS URL without credentials."
    };
    let url = Url::parse(query).map_err(|_| invalid)?;
    let authority = query
        .split_once("://")
        .and_then(|(_, rest)| rest.split(['/', '?', '#']).next())
        .ok_or(invalid)?;
    if !matches!(url.scheme(), "http" | "https")
        || authority.is_empty()
        || authority.contains('@')
        || authority.ends_with(':')
        || query.contains('\\')
        || !safe_line(query)
        || query.split('%').skip(1).any(|part| {
            !part
                .as_bytes()
                .get(..2)
                .is_some_and(|pair| pair.iter().all(u8::is_ascii_hexdigit))
        })
        || !url.username().is_empty()
        || url.password().is_some()
        || query.contains(char::is_whitespace)
        || !query
            .to_ascii_lowercase()
            .starts_with(&format!("{}://", url.scheme()))
    {
        return Err(invalid.to_string());
    }
    let host = url.host_str().ok_or(invalid)?;
    let (raw, anchor) = query
        .split_once('#')
        .map_or((query, String::new()), |(s, part)| (s, format!("#{part}")));
    let mut cleaned = query.to_string();
    let mut removed = 0;
    if let Some((prefix, params)) = raw.split_once('?') {
        // Filter by decoded keys but preserve the original escaping and order of retained pairs.
        let fields: Vec<_> = params
            .split('&')
            .filter(|field| {
                if form_urlencoded::parse(field.as_bytes())
                    .next()
                    .is_some_and(|(k, _)| tracking(&k))
                {
                    removed += 1;
                    false
                } else {
                    true
                }
            })
            .collect();
        if removed > 0 {
            let rest = fields.join("&");
            let delimiter = if rest.is_empty() { "" } else { "?" };
            cleaned = format!("{prefix}{delimiter}{rest}{anchor}");
        }
    }
    let label = if zh {
        format!("已移除 {removed} 个跟踪参数")
    } else {
        format!("Removed {removed} trackers")
    };
    let mut items = vec![
        row(&cleaned, &label),
        row(host, if zh { "主机" } else { "Host" }),
    ];
    let mut params = Map::new();
    for (key, val) in url.query_pairs() {
        params
            .entry(key.into_owned())
            .or_insert_with(|| json!([]))
            .as_array_mut()
            .unwrap()
            .push(json!(val));
    }
    if !params.is_empty() {
        let pretty = display_json(serde_json::to_string_pretty(&params).unwrap());
        if crate::within_limit(&pretty) {
            items.push(row(
                &pretty,
                if zh {
                    "全部原始参数"
                } else {
                    "Original query values"
                },
            ));
        }
        for (key, values) in &params {
            if tracking(key) || !safe_line(key) || key.chars().count() > 36 {
                continue;
            }
            for value in values.as_array().unwrap() {
                if items.len() >= 12 {
                    return Ok(items);
                }
                if let Some(text) = value.as_str().filter(|s| safe_line(s)) {
                    items.push(row(text, key));
                }
            }
        }
    }
    Ok(items)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn json_controls_round_trip_as_escapes() {
        for value in ["a\u{202e}b", "\u{200b}", "\u{e0001}", "\u{0085}"] {
            let input = json!({"label":value}).to_string();
            let rows = json_rows(&input, false, &Value::Null).unwrap();
            let text = rows[1]["text"].as_str().unwrap();
            assert!(!text.chars().any(needs_escape));
            assert_eq!(serde_json::from_str::<Value>(text).unwrap()["label"], value);
        }
    }

    #[test]
    fn compact_first_without_fields() {
        let settings = json!({"jsonFirst": "compact", "fields": "false"});
        let rows = json_rows(r#"{"id":42}"#, false, &settings).unwrap();
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0]["text"], r#"{"id":42}"#);
        assert_eq!(rows[1]["subtitle"], "Pretty JSON");
    }

    #[test]
    fn preserves_json_precision_and_reads_nested_pointers() {
        let input = r#"{"a/b":[{"n":123456789012345678901234567890}]}"#;
        let rows = json_rows(&format!("/a~1b/0/n {input}"), false, &Value::Null).unwrap();
        assert_eq!(rows[0]["text"], "123456789012345678901234567890");
        assert!(json_rows("/missing {}", false, &Value::Null).is_err());
        assert!(json_rows(r#"/a~2 {"a~2":1}"#, false, &Value::Null).is_err());
        assert!(json_rows(r#"/a~ {"a~":1}"#, false, &Value::Null).is_err());
        assert!(json_rows("{broken}", false, &Value::Null).is_err());
    }

    #[test]
    fn rejects_urls_that_require_repair() {
        for url in [
            "https://@example.org",
            "http:///test.com",
            "http://foo.bar:",
            "https://a.example\\a",
        ] {
            assert!(url_rows(url, false).is_err(), "{url}");
        }
    }

    #[test]
    fn removes_only_tracking_keys_and_keeps_repeated_parameters() {
        let input = "https://example.com/path?q=hello+world&utm_source=foo&q=%E4%BD%A0%E5%A5%BD&FBCLID=x#page";
        let rows = url_rows(input, true).unwrap();
        assert_eq!(
            rows[0]["text"],
            "https://example.com/path?q=hello+world&q=%E4%BD%A0%E5%A5%BD#page"
        );
        assert_eq!(rows[3]["text"], "hello world");
        assert_eq!(rows[4]["text"], "你好");
        assert!(url_rows("file:///tmp", false).is_err());
        assert!(url_rows("https://user:pass@example.com", false).is_err());
    }
}

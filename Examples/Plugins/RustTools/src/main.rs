use icu_properties::{
    props::{GeneralCategory, GeneralCategoryGroup},
    CodePointMapData,
};
use serde_json::{json, Value};
use std::{io, process::ExitCode};

mod inspect;

const MAX_CHARS: usize = 8_000;

fn within_limit(text: &str) -> bool {
    text.chars().nth(MAX_CHARS).is_none()
}

fn limit_rows(mut items: Vec<Value>) -> Vec<Value> {
    // Reserve room for the envelope and commas. Keep complete values, never cut JSON mid-token.
    let mut remaining = 65_000;
    items.retain(|row| {
        if !row["text"].as_str().is_some_and(within_limit) {
            return false;
        }
        let size = row.to_string().len();
        if size > remaining {
            return false;
        }
        remaining -= size;
        true
    });
    items
}

fn names(query: &str) -> Vec<Value> {
    let chars: Vec<_> = query.chars().collect();
    let mut words = Vec::new();
    let mut current = String::new();
    for (i, ch) in chars.iter().copied().enumerate() {
        if !ch.is_ascii()
            && GeneralCategoryGroup::Mark
                .contains(CodePointMapData::<GeneralCategory>::new().get(ch))
        {
            if !current.is_empty() {
                current.push(ch);
            }
            continue;
        }
        let boundary = !ch.is_alphanumeric()
            || (ch.is_uppercase()
                && i > 0
                && (!chars[i - 1].is_uppercase()
                    || chars.get(i + 1).is_some_and(|next| next.is_lowercase())));
        if boundary && !current.is_empty() {
            words.push(std::mem::take(&mut current));
        }
        if ch.is_alphanumeric() {
            current.extend(ch.to_lowercase());
        }
    }
    if !current.is_empty() {
        words.push(current);
    }
    if words.is_empty() {
        return vec![];
    }
    let caps: Vec<_> = words
        .iter()
        .map(|word| {
            let mut letters = word.chars();
            let first = letters.next().unwrap();
            format!("{}{}", first.to_uppercase(), letters.as_str())
        })
        .collect();
    [
        (words.join("_"), "snake_case"),
        (words.join("-"), "kebab-case"),
        (format!("{}{}", words[0], caps[1..].join("")), "camelCase"),
        (caps.concat(), "PascalCase"),
        (words.join("_").to_uppercase(), "SCREAMING_SNAKE_CASE"),
    ]
    .into_iter()
    .map(|(text, label)| json!({"text":text,"subtitle":label}))
    .collect()
}

fn parse_number(query: &str) -> Option<i64> {
    let normalized = query.trim().to_ascii_lowercase();
    let (sign, digits) = match normalized.as_bytes().first()? {
        b'-' => ("-", &normalized[1..]),
        b'+' => ("", &normalized[1..]),
        _ => ("", normalized.as_str()),
    };
    let (radix, digits) = if let Some(rest) = digits.strip_prefix("0x") {
        (16, rest)
    } else if let Some(rest) = digits.strip_prefix("0b") {
        (2, rest)
    } else if let Some(rest) = digits.strip_prefix("0o") {
        (8, rest)
    } else {
        (10, digits)
    };
    if digits.starts_with(['-', '+']) {
        return None;
    }
    i64::from_str_radix(&format!("{sign}{digits}"), radix).ok()
}

fn convert(number: i64, chinese: bool, uppercase: bool) -> Vec<Value> {
    let sign = if number < 0 { "-" } else { "" };
    let magnitude = number.unsigned_abs();
    let labels = if chinese {
        ["十六进制", "二进制", "八进制", "十进制"]
    } else {
        ["Hexadecimal", "Binary", "Octal", "Decimal"]
    };
    [
        if uppercase {
            format!("{sign}0x{magnitude:X}")
        } else {
            format!("{sign}0x{magnitude:x}")
        },
        format!("{sign}0b{magnitude:b}"),
        format!("{sign}0o{magnitude:o}"),
        number.to_string(),
    ]
    .into_iter()
    .zip(labels)
    .map(|(text, label)| json!({"text": text, "subtitle": label}))
    .collect()
}

fn main() -> ExitCode {
    let Ok(request) = serde_json::from_reader::<_, Value>(io::stdin().lock()) else {
        return ExitCode::from(2);
    };
    let Some(query) = request["query"].as_str() else {
        return ExitCode::from(2);
    };
    if request["version"] != 1 {
        return ExitCode::from(2);
    }
    let chinese = request["language"]
        .as_str()
        .is_some_and(|s| s.starts_with("zh"));
    let settings = &request["settings"];
    let result = if !within_limit(query) {
        Err(if chinese {
            "输入不能超过 8,000 个字符。"
        } else {
            "Input exceeds 8,000 characters."
        }
        .to_owned())
    } else {
        match request["command"].as_str() {
            Some("base") => parse_number(query)
                .map(|n| convert(n, chinese, settings["uppercase"] != "false"))
                .ok_or_else(|| {
                    if chinese {
                        "请输入 64 位有符号整数，支持 0x、0b、0o 前缀。"
                    } else {
                        "Enter a signed 64-bit integer. Prefixes 0x, 0b and 0o are supported."
                    }
                    .to_owned()
                }),
            Some("case") => Ok(names(query)),
            Some("json") => inspect::json_rows(query, chinese, settings),
            Some("url") => inspect::url_rows(query, chinese),
            _ => return ExitCode::from(2),
        }
    };
    let response = match result {
        Ok(items) => {
            let values = limit_rows(items);
            if values.is_empty() && matches!(request["command"].as_str(), Some("json" | "url")) {
                let message = if chinese {
                    "结果超过 8,000 个字符，请缩短输入。"
                } else {
                    "The result exceeds 8,000 characters. Shorten the input."
                };
                json!({"version":1,"items":[],"message":message})
            } else {
                json!({"version":1,"items":values})
            }
        }
        Err(message) => json!({"version":1,"items":[],"message":message}),
    };
    println!("{}", response);
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn limits_count_unicode_scalars_without_truncation() {
        for len in [7999, 8000, 8001] {
            let input = format!(r#"{{"a":"{}"}}"#, "😀".repeat(len - 8));
            assert_eq!(within_limit(&input), len <= MAX_CHARS);
            if len <= MAX_CHARS {
                let items = limit_rows(inspect::json_rows(&input, true, &Value::Null).unwrap());
                assert_eq!(items[0]["text"], input);
                assert!(items
                    .iter()
                    .all(|r| within_limit(r["text"].as_str().unwrap())));
                assert!(json!({"version":1,"items":items}).to_string().len() < 65536);
            }
        }
    }

    #[test]
    fn splits_acronyms_and_unicode() {
        assert_eq!(names("HTTPServer2 Foo")[0]["text"], "http_server2_foo");
        assert_eq!(names("你好 Echo")[1]["text"], "你好-echo");
        assert_eq!(names("Echo Lens")[2]["text"], "echoLens");
        assert_eq!(names("Cafe\u{301}Parser")[0]["text"], "cafe\u{301}_parser");
        assert_eq!(names("हिन्दी Text")[0]["text"], "हिन्दी_text");
        assert!(names("...").is_empty());
    }

    #[test]
    fn handles_signed_boundaries_and_prefixes() {
        assert_eq!(parse_number("-0x8000000000000000"), Some(i64::MIN));
        assert_eq!(parse_number("+0B101"), Some(5));
        assert_eq!(parse_number("0o10"), Some(8));
        for invalid in ["0x-1", "--1", "9223372036854775808", "0b9", "0xffg", "🎈"] {
            assert_eq!(parse_number(invalid), None);
        }
        assert_eq!(convert(-255, false, true)[0]["text"], "-0xFF");
        assert_eq!(convert(-255, false, false)[0]["text"], "-0xff");
    }
}

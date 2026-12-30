use serde_json::{json, Value};
use std::io;

fn preview(request: &Value) -> Value {
    let input = request["query"].as_str().unwrap_or_default();
    let language = request["language"].as_str().unwrap_or_default();
    let (points, bytes, invalid) = if language.starts_with("zh") {
        ("码点", "UTF-8 字节", "请输入文本")
    } else {
        ("Code points", "UTF-8 bytes", "Enter text")
    };
    let count = input.chars().count();
    if request["version"] != 1
        || request["command"] != "__KEYWORD__"
        || input.trim().is_empty()
        || count > 8_000
    {
        return json!({"version": 1, "items": [], "message": invalid});
    }
    let mut items = vec![json!({"text": count.to_string(), "subtitle": points})];
    if request["settings"]["includeBytes"] != "false" {
        items.push(json!({"text": input.len().to_string(), "subtitle": bytes}));
    }
    json!({"version": 1, "items": items})
}

fn main() -> serde_json::Result<()> {
    let request: Value = serde_json::from_reader(io::stdin().lock())?;
    serde_json::to_writer(io::stdout().lock(), &preview(&request))
}

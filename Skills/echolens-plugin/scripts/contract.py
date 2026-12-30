"""Portable checks for the EchoLens v1 manifest and preview exchange."""
import json
import re
import unicodedata

RESERVED = set("shot doc history check settings jt jp screenshot pdf srt wd subtitle jl ls hq jc sz preferences".split())
BROWSER = {"openURL": "open", "googleSearch": "google"}
MAX_BYTES = 65_536
MAX_TEXT = 8_000


def require(ok, message):
    if not ok:
        raise ValueError(message)


def obj(value, label):
    require(isinstance(value, dict), f"{label} must be an object")
    return value


def array(value, label, low, high):
    require(isinstance(value, list) and low <= len(value) <= high, f"{label} needs {low}–{high} entries")
    return value


def parse(raw):
    def unique(pairs):
        data = dict(pairs)
        require(len(pairs) == len(data), "duplicate JSON key")
        return data

    def reject(token):
        raise ValueError(f"invalid JSON token {token}")

    return json.loads(raw.decode("utf-8"), object_pairs_hook=unique, parse_constant=reject)


def text(value, label, limit, multiline=False):
    require(isinstance(value, str) and value.strip() and len(value) <= limit,
            f"{label} must contain 1–{limit} characters")
    for ch in value:
        if ch == "\u200d" or (multiline and ch == "\n"):
            continue
        require(unicodedata.category(ch) not in {"Cc", "Cf", "Cs"} and
                (multiline or ch not in "\u2028\u2029"), f"invalid character in {label}")
    return value


def names(record, key="name", local="localizedNames", limit=60):
    text(obj(record, key).get(key), key, limit)
    for lang, value in obj(record.get(local, {}), local).items():
        text(lang, "locale", 20)
        text(value, local, limit)


def validate(manifest):
    version = obj(manifest, "manifest").get("protocolVersion")
    require(type(version) is int and version == 1, "protocolVersion must be 1")
    identifier = text(manifest.get("id"), "id", 100)
    require(re.fullmatch(r"[a-z][a-z0-9-]*(\.[a-z0-9-]+)+", identifier), "invalid reverse DNS id")
    release = text(manifest.get("version"), "version", 24)
    require(re.fullmatch(r"[0-9]+(\.[0-9]+){1,2}", release), "use numeric version X.Y or X.Y.Z")
    names(manifest)
    if "icon" in manifest:
        text(manifest["icon"], "icon", 32)
    commands = {}
    for command in array(manifest.get("commands"), "commands", 1, 12):
        names(command)
        keyword = text(command.get("keyword"), "keyword", 24)
        require(re.fullmatch("[a-z][a-z0-9-]+", keyword) and keyword not in RESERVED
                and keyword not in commands, f"invalid, repeated or reserved command /{keyword}")
        text(command.get("example"), "example", 100)
        if "browserAction" in command:
            action = text(command["browserAction"], "browserAction", 32)
            require(BROWSER.get(action) == keyword, f"invalid browserAction for /{keyword}")
        commands[keyword] = command
    fields = {}
    for group in array(manifest.get("settings", []), "settings", 0, 8):
        names(group)
        for field in array(group.get("fields"), "fields", 1, 24):
            names(field)
            key = text(field.get("key"), "key", 40)
            require(re.fullmatch("[a-z][a-zA-Z0-9_]*", key) and key not in fields and len(fields) < 24,
                    f"invalid or repeated key {key}, or more than 24 fields")
            if "hint" in field or "localizedHints" in field:
                names(field, "hint", "localizedHints", 120)
            if field.get("type") == "toggle":
                require("options" not in field, f"{key} toggle cannot have options")
                allowed = ["true", "false"]
            else:
                require(field.get("type") == "choice", f"invalid type for {key}")
                allowed = []
                for option in array(field.get("options"), "options", 2, 16):
                    names(option)
                    value = text(option.get("value"), "option value", 64)
                    require(len(value.encode()) <= 64 and value not in allowed, f"invalid option for {key}")
                    allowed.append(value)
            require(field.get("defaultValue") in allowed, f"invalid defaultValue for {key}, use strings")
            fields[key] = (field["defaultValue"], allowed)
    return commands, fields


def request(case, commands, fields):
    keyword = obj(case, "case").get("command")
    require(isinstance(keyword, str) and keyword in commands, f"unknown command {keyword}")
    query = case.get("query")
    require(isinstance(query, str) and query.strip() and len(query) <= MAX_TEXT, "invalid query (1–8000)")
    settings = {key: definition[0] for key, definition in fields.items()}
    for key, value in obj(case.get("settings", {}), "settings").items():
        require(key in fields and value in fields[key][1], f"invalid test setting {key}")
        settings[key] = value
    language = text(case.get("language", "en"), "language", 20)
    message = dict(version=1, command=keyword, query=query, language=language)
    if settings:
        message["settings"] = settings
    raw = json.dumps(message, ensure_ascii=False, separators=(",", ":")).replace("/", "\\/").encode()
    require(len(raw) <= MAX_BYTES, "request exceeds 65536 bytes")
    return raw


def response(raw, case, command):
    require(len(raw) <= MAX_BYTES, "response exceeds 65536 bytes")
    result = obj(parse(raw), "response")
    version = result.get("version")
    require(type(version) is int and version == 1, "response version must be 1")
    items = array(result.get("items"), "items", 0, 12)
    message = result.get("message")
    if message is not None:
        require(not items, "message requires empty items")
        text(message, "message", 120)
    texts = []
    for item in items:
        texts.append(text(obj(item, "item").get("text"), "item.text", MAX_TEXT, multiline=True))
        if "subtitle" in item:
            text(item["subtitle"], "subtitle", 80)
    if command.get("browserAction") and items:
        require(len(items) == 1 and texts[0].lower().startswith(("http://", "https://")),
                "browser result must be one HTTP(S) target")
    if "texts" in case:
        require(message is None and texts == case["texts"], "unexpected texts or message")
    elif "message" in case:
        require(message == case["message"], "unexpected message")
    else:
        require(items, "manifest example must return a result")

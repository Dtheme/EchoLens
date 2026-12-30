#!/usr/bin/env python3
"""Create a plugin project or build a locally signed .elpk from reviewed source on macOS."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from contract import MAX_BYTES, array, obj, parse, request, require, response, validate

ASSETS = Path(__file__).resolve().parents[1] / "assets"
SOURCES = {"swift": "main.swift", "go": "main.go", "rust": "src/main.rs"}


def read(path, limit):
    require(path.is_file() and not path.is_symlink(), f"expected a regular file: {path}")
    with path.open("rb") as file:
        data = file.read(limit + 1)
    require(0 < len(data) <= limit, f"{path.name} must be 1–{limit} bytes")
    return data


def create(folder, args):
    keyword = args.keyword
    manifest = {
        "protocolVersion": 1, "id": args.id or "local.echolens." + keyword,
        "name": args.name or "Text Measure", "version": "1.0.0", "icon": "code",
        "commands": [{"keyword": keyword, "name": "Measure text",
                      "localizedNames": {"zh": "统计文本"}, "example": "A🌍"}],
        "settings": [{"name": "Results", "localizedNames": {"zh": "结果"}, "fields": [
            {"key": "includeBytes", "type": "toggle", "name": "Show UTF-8 byte count",
             "localizedNames": {"zh": "显示 UTF-8 字节数"}, "defaultValue": "true"}
        ]}]
    }
    validate(manifest)
    cases = [
        {"command": keyword, "query": "A🌍", "texts": ["2", "5"]},
        {"command": keyword, "query": "雪", "language": "zh-Hans",
         "settings": {"includeBytes": "false"}, "texts": ["1"]}
    ]
    source = Path(SOURCES[args.language])
    contents = (ASSETS / source.name).read_text(encoding="utf-8").replace("__KEYWORD__", keyword)
    folder.mkdir(parents=True, exist_ok=False)
    (folder / source).parent.mkdir(exist_ok=True)
    (folder / source).write_text(contents, encoding="utf-8")
    if args.language == "go":
        (folder / "go.mod").write_text("module echolens-plugin\n\ngo 1.20\n", encoding="utf-8")
    if args.language == "rust":
        (folder / "Cargo.toml").write_bytes((ASSETS / "Cargo.toml").read_bytes())
    for filename, data in [("plugin.json", manifest), ("cases.json", cases)]:
        (folder / filename).write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Starter created in {folder}. Adapt the source, plugin.json and cases.json together.")


def check(folder):
    raw = read(folder / "plugin.json", 16_384)
    manifest = parse(raw)
    commands, fields = validate(manifest)
    examples = [{"command": key, "query": cmd["example"]} for key, cmd in commands.items()]
    tests = array(parse(read(folder / "cases.json", 1_048_576)), "cases", 1, 256)
    for case in tests:
        obj(case, "case")
        require(("texts" in case) != ("message" in case), "each case needs texts or message")
        if "texts" in case:
            require(all(isinstance(t, str) for t in array(case["texts"], "texts", 0, 12)), "invalid texts")
        else:
            require(isinstance(case["message"], str) and case["message"].strip(), "invalid message")
    samples = [(case, request(case, commands, fields)) for case in examples + tests]
    for keyword in commands:
        require(any(c["command"] == keyword and c.get("texts") for c in tests),
                f"include a successful test for /{keyword}")
    print(f"Checked {manifest['id']} v{manifest['version']} · {len(commands)} commands · {len(tests)} cases")
    return raw, manifest, commands, samples


def compile_plugin(folder, work):
    kinds = [kind for kind, src in SOURCES.items() if (folder / src).is_file()]
    require(len(kinds) == 1, "expected one entry point: main.swift, main.go or src/main.rs")
    binary = work / "plugin"
    if kinds[0] == "swift":
        sources = sorted(folder.glob("*.swift"))
        subprocess.run(["swiftc", "-O", *sources, "-o", binary], cwd=folder, check=True)
    elif kinds[0] == "go":
        target = "." if (folder / "go.mod").exists() else "main.go"
        subprocess.run(["go", "build", "-trimpath", "-buildvcs=false", "-o", binary, target],
                       cwd=folder, check=True, env=dict(os.environ, CGO_ENABLED="0", GOPROXY="off", GOWORK="off"))
    else:
        product = work / "cargo"
        subprocess.run(["cargo", "build", "--release", "--offline", "--target-dir", product],
                       cwd=folder, check=True)
        (product / "release" / "echolens-plugin").rename(binary)
    require(not binary.is_symlink() and binary.is_file(), "expected a new executable")
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", "--options", "runtime", binary], check=True)
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "--all-architectures", binary], check=True)
    return binary


def build(folder, output):
    raw, manifest, commands, samples = check(folder)
    output = output or folder / "dist" / f"{manifest['id']}-{manifest['version']}.elpk"
    require(output.suffix == ".elpk" and not output.exists() and not output.is_symlink(),
            "choose a new .elpk output path or bump the version")
    with tempfile.TemporaryDirectory(prefix="EchoLens-build-") as scratch:
        binary = compile_plugin(folder, Path(scratch))
        program = read(binary, 32 * 1024 * 1024)
        for index, (case, data) in enumerate(samples, start=1):
            try:
                with tempfile.TemporaryFile() as stdout:
                    subprocess.run([binary], input=data, cwd=scratch, env={"LANG": "en_US.UTF-8"},
                                   stdout=stdout, stderr=subprocess.DEVNULL, check=True, timeout=2)
                    stdout.seek(0)
                    response(stdout.read(MAX_BYTES + 1), case, commands[case["command"]])
            except (ValueError, subprocess.SubprocessError) as error:
                raise ValueError(f"preview {index} /{case['command']}: {error}") from error
        payload = struct.pack(">4sIII", b"ELPK", 1, len(raw), len(program)) + raw + program
        output.parent.mkdir(parents=True, exist_ok=True)
        with output.open("xb") as file:
            file.write(payload)
            file.write(hashlib.sha256(payload).digest())
    print(f"Passed {len(samples)} previews · local ad hoc signature · {output}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="action", required=True)
    new = actions.add_parser("new", help="create an editable text-measurement starter")
    new.add_argument("--keyword", required=True)
    new.add_argument("--id")
    new.add_argument("--name")
    new.add_argument("--language", choices=list(SOURCES), default="swift")
    check_only = actions.add_parser("check", help="check manifest and test inputs without running code")
    compile_only = actions.add_parser("build", help="compile and RUN reviewed source, test, package locally")
    compile_only.add_argument("--out", type=Path)
    for command in (new, check_only, compile_only):
        command.add_argument("folder", type=Path)
    args = parser.parse_args()
    folder = args.folder.absolute()
    if args.action == "new":
        create(folder, args)
    elif args.action == "check":
        check(folder)
    else:
        build(folder, args.out)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RecursionError, subprocess.SubprocessError) as error:
        sys.exit(f"error: {error}")

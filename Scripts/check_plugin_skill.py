#!/usr/bin/env python3
"""Exercise a standalone copy of the EchoLens skill and import its three local packages."""
import argparse
from copy import deepcopy
import hashlib
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
SKILL = ROOT / "Skills" / "echolens-plugin"
FILES = (
    "SKILL.md", "agents/openai.yaml", "references/v1.md", "scripts/plugin.py", "scripts/contract.py",
    "assets/main.swift", "assets/main.go", "assets/main.rs", "assets/Cargo.toml",
)


def check_version():
    settings = (ROOT / "EchoLens.xcodeproj/project.pbxproj").read_text()
    versions = set(re.findall(r"MARKETING_VERSION = ([\d.]+);", settings))
    builds = set(re.findall(r"CURRENT_PROJECT_VERSION = (\d+);", settings))
    if len(versions) != 1 or len(builds) != 1:
        raise ValueError("expected one EchoLens marketing version and build number")
    version, build = versions.pop(), builds.pop()
    guide = (SKILL / "SKILL.md").read_text()
    label = f"EchoLens {version} Build {build}"
    if (f'version: "{version}-{build}"' not in guide or label not in guide
            or label not in (SKILL / "references/v1.md").read_text()):
        raise ValueError(f"review and update the skill for {label}")
    print(f"Checked skill compatibility label for {label}.", flush=True)


def write_archive(path):
    with zipfile.ZipFile(path, "x", zipfile.ZIP_DEFLATED) as package:
        for entry in FILES:
            asset = SKILL / entry
            if asset.is_symlink() or not asset.is_file():
                raise ValueError(f"missing skill asset: {entry}")
            package.write(asset, SKILL.name + "/" + entry)


def run(args, folder, **env):
    subprocess.run(args, cwd=folder, env={**os.environ, **env}, check=True)


def check_boundaries(skill, project):
    sys.path.insert(0, str(skill / "scripts"))
    sys.dont_write_bytecode = True
    from contract import parse, validate, request, response

    def must_fail(operation, *args):
        try:
            operation(*args)
        except ValueError:
            return
        raise AssertionError(f"{operation.__name__} accepted invalid data")

    manifest = parse((project / "plugin.json").read_bytes())
    for path, invalid in [
        (("protocolVersion",), True), (("id",), "../escape"), (("version",), "v1"),
        (("commands", 0, "keyword"), "settings"), (("commands", 0, "keyword"), "ls"),
        (("commands",), manifest["commands"] * 2), (("commands", 0, "browserAction"), "openURL"),
        (("settings", 0, "fields", 0, "defaultValue"), True),
        (("settings", 0, "fields"), manifest["settings"][0]["fields"] * 2)
    ]:
        candidate = deepcopy(manifest)
        target = candidate
        for field in path[:-1]:
            target = target[field]
        target[path[-1]] = invalid
        must_fail(validate, candidate)
    commands, fields = validate(manifest)
    command = manifest["commands"][0]
    case = {"command": command["keyword"], "query": "🌍" * 8000}
    request(case, commands, fields)
    must_fail(request, dict(case, query=case["query"] + "a"), commands, fields)
    must_fail(request, dict(case, settings={"includeBytes": "yes"}), commands, fields)
    must_fail(parse, b'{"name":"a","name":"b"}')

    def output(items, **extra):
        return json.dumps(dict(version=1, items=items, **extra), ensure_ascii=False).encode()

    response(output([{"text": case["query"]}]), case, command)
    for bad in (output([{"text": "a"}] * 13), output([{"text": "a" * 8001}]),
                output([{"text": "ok", "subtitle": "\n"}]), output([{"text": "\u202ehidden"}]),
                output([{"text": "ok"}], message="oops"), output([{"text": "x"}]) + b" " * 65536):
        must_fail(response, bad, case, command)
    print("Passed manifest, settings, Unicode and response boundary checks.", flush=True)


def verify(scratch, archive):
    with zipfile.ZipFile(archive) as package:
        package.extractall(scratch)
    skill = scratch / SKILL.name
    tool = [sys.executable, "-B", skill / "scripts/plugin.py"]
    folders = []
    programs = []
    for lang in ("swift", "go", "rust"):
        project = scratch / f"Test {lang}"
        run([*tool, "new", project, "--language", lang, "--keyword", "measure-" + lang], scratch)
        if lang == "swift":
            check_boundaries(skill, project)
        cases = project / "cases.json"
        tests = json.loads(cases.read_text())
        tests.append(dict(command="measure-" + lang, query="🌍" * 8000, texts=["8000", "32000"]))
        cases.write_text(json.dumps(tests, ensure_ascii=False))
        run([*tool, "check", project], scratch)
        path = scratch / (lang + ".elpk")
        run([*tool, "build", project, "--out", path], scratch)
        raw = path.read_bytes()
        magic, version, manifest_size, size = struct.unpack(">4sIII", raw[:16])
        end = 16 + manifest_size
        if (magic, version, len(raw)) != (b"ELPK", 1, end + size + 32):
            raise ValueError("unexpected ELPK header")
        folder = scratch / "unpacked" / lang
        folder.mkdir(parents=True)
        (folder / "plugin.json").write_bytes((project / "plugin.json").read_bytes())
        program = raw[end:end + size]
        programs.append(hashlib.sha256(program).hexdigest())
        (folder / "plugin").write_bytes(program)
        (folder / "plugin").chmod(0o700)
        folders.append(folder)

    official = scratch / "official"
    run(["swift", ROOT / "Scripts/package_plugin.swift", official, *folders], scratch)
    for folder in folders:
        name = folder.name + ".elpk"
        if (official / name).read_bytes() != (scratch / name).read_bytes():
            raise ValueError(f"{name} differs from the EchoLens packager")
    print("All packages match the Swift packager byte for byte.", flush=True)
    result = subprocess.run(
        ["swift", "test", "--jobs", "3", "--disable-automatic-resolution", "--no-parallel", "--filter",
         "PluginPackageTests.agentBuiltPackagesImportDisabledAndMatchTheV1Contract"],
        cwd=ROOT, env={**os.environ, "ECHOLENS_SKILL_FIXTURES": str(scratch),
                       "ECHOLENS_SKILL_PROGRAMS": ",".join(programs)},
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    print(result.stdout)
    result.check_returncode()
    if not re.search(r"✔ Test run with 1 test\b.*passed", result.stdout):
        raise ValueError("expected one successful Swift Testing import test")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--zip", type=Path, help="save the verified skill archive at a new path")
    args = parser.parse_args()
    check_version()
    with tempfile.TemporaryDirectory(prefix="EchoLens-skill-") as tmp:
        scratch = Path(tmp)
        archive = scratch / "echolens-plugin.zip"
        write_archive(archive)
        verify(scratch, archive)
        if args.zip:
            args.zip.parent.mkdir(parents=True, exist_ok=True)
            with args.zip.open("xb") as dest:
                dest.write(archive.read_bytes())
            print(args.zip)

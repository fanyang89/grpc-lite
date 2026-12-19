"""Format, package, and compare the two managed Zig entry points."""

import gzip
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ENTRIES = ("build.zig", "build.zig.zon")
REQUIRED = {
    "vendor/libxev/build.zig",
    "vendor/libxev/src/main.zig",
    "tools/protobuf_codegen.zig",
    "tools/protobuf_codegen.LICENSE",
    "tools/build_native.sh",
    "tools/gperftools_force_link.c",
    "tools/mbedtls_user_config.h",
    "src/openssl.h",
    "src/gperftools.zig",
    "proto/echo.proto",
}


def validate(paths, files, required):
    roots = {Path(name).parts[0] for name in files}
    if roots != set(paths):
        raise ValueError(f"package paths differ: {sorted(roots ^ set(paths))}")
    missing = (REQUIRED | set(ENTRIES) | set(required)) - set(files)
    if missing:
        raise ValueError(f"missing package inputs: {sorted(missing)}")


def manifest_paths(manifest):
    # The renderer emits only JSON-quoted string literals in this field.
    field = manifest.decode().split(".paths = .{", 1)[1].split("}", 1)[0]
    return json.loads("[" + field.strip().removesuffix(",") + "]")


def package(index, archive, *templates):
    spec = json.loads(index.read_text())
    files = {path: Path(path) for path in spec["sources"]}
    entries = [archive.parent / name for name in ENTRIES]
    files.update(zip(ENTRIES, entries, strict=True))
    validate(spec["paths"], files, spec["required"])
    if subprocess.check_output(["zig", "version"], text=True).strip() != spec["zig"]:
        raise SystemExit("unexpected Zig version")
    for template, dest in zip(templates, entries, strict=True):
        shutil.copyfile(template, dest)
    subprocess.run(["zig", "fmt", *entries], check=True, stdout=subprocess.DEVNULL)
    if manifest_paths(files["build.zig.zon"].read_bytes()) != spec["paths"]:
        raise ValueError("rendered .paths differs from PACKAGE_PATHS")
    with (
        archive.open("wb") as raw,
        gzip.GzipFile(filename="", fileobj=raw, mode="wb", mtime=0) as gz,
        tarfile.open(fileobj=gz, mode="w|") as tar,
    ):
        for name, path in sorted(files.items()):
            info = tarfile.TarInfo(name)
            info.size = path.stat().st_size
            info.mode = 0o755 if path.stat().st_mode & 0o111 else 0o644
            with path.open("rb") as src:
                tar.addfile(info, src)


def compare(expected, root):
    stale = [
        name
        for name, data in expected.items()
        if not (root / name).is_file() or (root / name).read_bytes() != data
    ]
    obsolete = [
        str(p.relative_to(root))
        for p in (root / "tools/zig_package").rglob("*")
        if p.is_file()
    ]
    return stale + sorted(obsolete)


def check(archive):
    expected = {name: (archive.parent / name).read_bytes() for name in ENTRIES}
    with tarfile.open(archive) as tar:
        names = tar.getnames()
        if names != sorted(set(names)) or not all(m.isfile() for m in tar):
            raise SystemExit("unexpected duplicate, unsorted or non-file archive entry")
        validate(manifest_paths(expected["build.zig.zon"]), names, [])
        for name, data in expected.items():
            if tar.extractfile(name).read() != data:
                raise SystemExit(f"stale archive entry: {name}")
    return expected


def test_staging(expected):
    with tempfile.TemporaryDirectory(dir=os.environ.get("TEST_TMPDIR")) as tmp:
        root = Path(tmp)
        for name, data in expected.items():
            (root / name).write_bytes(data)
        if compare(expected, root):
            raise SystemExit("fresh export did not compare equal")
        helper = root / "tools/zig_package/stale.zig"
        helper.parent.mkdir(parents=True)
        helper.touch()
        changed = re.sub(
            rb'addImport\("[^"]+"',
            b'addImport("changed"',
            expected["build.zig"],
            count=1,
        )
        (root / "build.zig").write_bytes(changed)
        if compare(expected, root) != ["build.zig", "tools/zig_package/stale.zig"]:
            raise SystemExit("missed a changed import or stale helper")
        manifest = expected["build.zig.zon"]
        incomplete = manifest.replace(b'"tools",', b"", 1)
        inputs = REQUIRED | set(manifest_paths(manifest))
        try:
            validate(manifest_paths(incomplete), inputs, [])
        except ValueError:
            return
        raise SystemExit("missed an absent .paths entry")


def update(expected, root):
    changed = compare(expected, root)
    if set(changed) - set(ENTRIES):
        raise SystemExit(f"remove obsolete managed helpers first: {changed}")
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        for name in changed:
            (Path(tmp) / name).write_bytes(expected[name])
        for name in changed:
            (Path(tmp) / name).replace(root / name)
            print(f"updated {name}")


def main(mode, *args):
    if mode == "package":
        return package(*map(Path, args))
    archive = Path(args[0])
    expected = check(archive)
    if mode == "check":
        test_staging(expected)
    elif mode == "tracked":
        changed = compare(expected, archive.parent.parent)
        if changed:
            raise SystemExit(f"stale or obsolete Zig package files: {changed}")
    elif mode == "update":
        if args[1:] != ("--replace-root",):
            raise SystemExit(
                "Root switch disabled by default. At stage 5: bazel run //export:update -- --replace-root"
            )
        update(expected, Path(os.environ["BUILD_WORKSPACE_DIRECTORY"]))
    else:
        raise SystemExit(f"unknown mode {mode}")


if __name__ == "__main__":
    main(*sys.argv[1:])

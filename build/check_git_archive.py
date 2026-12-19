"""Exercise the committed Zig package over loopback HTTP."""

import argparse
import http.server
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import threading


def archive_head(work, package, worktree):
    # Isolate both writes: neither the project index nor its object store changes.
    objects = work / "objects"
    objects.mkdir()
    env = dict(
        os.environ,
        GIT_INDEX_FILE=str(work / "index"),
        GIT_OBJECT_DIRECTORY=str(objects),
        GIT_ALTERNATE_OBJECT_DIRECTORIES=str(
            Path(
                subprocess.check_output(
                    ["git", "rev-parse", "--git-path", "objects"], text=True
                ).strip()
            ).resolve()
        ),
    )

    def git(*args, data=None):
        return (
            subprocess.check_output(["git", *args], env=env, input=data)
            .strip()
            .decode()
        )

    git("read-tree", "HEAD")
    with tarfile.open(package) as source:
        required = {m.name for m in source if m.isfile()}
        if worktree:
            # Local pre-commit rehearsal only. CI always uses the committed tree.
            git("add", "--", *sorted(required - {"build.zig", "build.zig.zon"}))
        for name in ("build.zig", "build.zig.zon"):
            data = source.extractfile(name).read()
            if not worktree:
                if subprocess.check_output(["git", "show", f"HEAD:{name}"]) != data:
                    raise SystemExit(f"committed {name} differs from the Bazel export")
                continue
            blob = git("hash-object", "-w", "--stdin", data=data)
            git("update-index", "--cacheinfo", f"100644,{blob},{name}")
    archive = work / "grpc-lite.tar.gz"
    tree = git("write-tree") if worktree else "HEAD"
    git("archive", "--prefix=grpc-lite/", f"--output={archive}", tree)
    with tarfile.open(archive) as result:
        missing = required - {
            m.name.removeprefix("grpc-lite/") for m in result if m.isfile()
        }
        if missing:
            raise SystemExit(
                f"export inputs missing from Git archive: {sorted(missing)}"
            )
    return archive


def consume(archive):
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path != "/grpc-lite.tar.gz":
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Type", "application/gzip")
            self.send_header("Content-Length", str(archive.stat().st_size))
            self.end_headers()
            self.wfile.write(archive.read_bytes())
            self.server.downloads += 1

    with http.server.HTTPServer(("127.0.0.1", 0), Handler) as server:
        server.downloads = 0
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            env = dict(
                os.environ,
                GRPC_LITE_ZIG_ARCHIVE=str(archive),
                GRPC_LITE_ZIG_URL=f"http://127.0.0.1:{server.server_port}/grpc-lite.tar.gz",
                GRPC_LITE_CONSUMER_QUICK="1",
            )
            for name in ("raw", "typed_async"):
                before = server.downloads
                subprocess.run(
                    ["bash", f"tests/consumer/run_{name}.sh"], env=env, check=True
                )
                if server.downloads == before:
                    raise SystemExit(f"{name}: missing HTTP fetch")
                print(f"PASS: {name} consumed Git archive over HTTP", flush=True)
        finally:
            server.shutdown()
            thread.join()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--worktree", action="store_true", help="include uncommitted package inputs"
    )
    args = parser.parse_args()
    os.chdir(Path(__file__).resolve().parents[1])
    Path(".zig-cache").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=".zig-cache") as work:
        consume(
            archive_head(
                Path(work).resolve(), os.environ["GRPC_LITE_ZIG_ARCHIVE"], args.worktree
            )
        )

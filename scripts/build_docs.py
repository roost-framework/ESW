#!/usr/bin/env python3
"""Build the three public-library DocC catalogs without changing Package.swift."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent.parent
MODULES = ("ESW", "ESWLive", "ESWCompilerLib")
# Libraries a documented module re-exports. Swift 6.4 lists their symbols in that
# module's graph; earlier toolchains leave them out, which breaks the catalog's links.
REEXPORTS = {"ESWCompilerLib": ("ESWNaming",)}


def run(arguments, check=True, **kwargs):
    print("+ " + shlex.join(str(argument) for argument in arguments), flush=True)
    return subprocess.run([str(argument) for argument in arguments], check=check, **kwargs)


def include_reexports(graph, sources):
    """Add the re-exported libraries' symbols to a module graph that lacks them."""
    data = json.loads(graph.read_text())
    known = {symbol["identifier"]["precise"] for symbol in data["symbols"]}
    for source in sources:
        if not source.is_file():
            continue
        exported = json.loads(source.read_text())
        missing = [symbol for symbol in exported["symbols"] if symbol["identifier"]["precise"] not in known]
        if not missing:
            continue
        known.update(symbol["identifier"]["precise"] for symbol in missing)
        data["symbols"] += missing
        data["relationships"] += [relationship for relationship in exported.get("relationships", [])
                                  if relationship not in data["relationships"]]
        print(f"Added {len(missing)} re-exported symbols from {source.name} to {graph.name}", flush=True)
    graph.write_text(json.dumps(data))


def main():
    cache_base = Path.home() / "Library/Caches" if sys.platform == "darwin" else Path(
        os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")
    )
    checkout = hashlib.sha256(str(ROOT).encode()).hexdigest()[:16]
    cache = cache_base / "esw-documentation" / checkout
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scratch-path", type=Path, default=cache / "build",
                        help="SwiftPM build directory (defaults outside the source checkout)")
    parser.add_argument("--output", type=Path, default=cache / "ESW.doccarchive",
                        help="combined documentation archive and static website directory")
    parser.add_argument("--hosting-base-path", default="/",
                        help="URL prefix when hosting under a subdirectory, such as /ESW")
    args = parser.parse_args()
    scratch = args.scratch_path.expanduser().resolve()
    output = args.output.expanduser().resolve()
    if output.suffix != ".doccarchive":
        parser.error("--output must end in .doccarchive")
    if output.exists() and not (output / "metadata.json").is_file():
        parser.error("--output exists but is not a DocC archive")
    docc = shutil.which("docc")
    if docc is None and shutil.which("xcrun"):
        docc = subprocess.check_output(["xcrun", "--find", "docc"], text=True).strip()
    if not docc:
        parser.error("DocC is required; select an Xcode or Swift toolchain that includes docc")

    # Extract current declarations and documentation comments. A dedicated scratch
    # path also keeps signed SwiftPM resource bundles outside synced source folders.
    result = run(["swift", "package", "--package-path", ROOT, "--scratch-path", scratch,
                  "dump-symbol-graph", "--minimum-access-level", "public",
                  "--skip-synthesized-members"], check=False, stdout=subprocess.PIPE, text=True)
    print(result.stdout, end="", flush=True)
    # Swift 6.3 exits non-zero here because it cannot extract the package's test module,
    # after writing the library graphs. A missing library graph is still rejected below.
    if result.returncode != 0:
        print(f"dump-symbol-graph exited with status {result.returncode}; "
              "continuing with the graphs it wrote", file=sys.stderr, flush=True)
    match = re.search(r"^Files written to (.+)$", result.stdout, re.MULTILINE)
    if match:
        graphs = Path(match.group(1).strip())
    else:
        written = next(scratch.rglob(f"{MODULES[0]}.symbols.json"), None) if result.returncode else None
        if written is None:
            raise RuntimeError("SwiftPM did not report its symbol graph output directory")
        graphs = written.parent
    output.parent.mkdir(parents=True, exist_ok=True)

    # Each catalog receives only its own module's graphs. Keep conversion outputs
    # temporary so a failed link check cannot replace a previously built website.
    with tempfile.TemporaryDirectory(prefix="esw-docc-", dir=output.parent) as temporary:
        workspace = Path(temporary)
        archives = []
        for module in MODULES:
            module_graphs = workspace / module
            module_graphs.mkdir()
            graph = graphs / f"{module}.symbols.json"
            if not graph.is_file():
                raise RuntimeError(f"Missing symbol graph for {module}: {graph}")
            for source in [graph, *graphs.glob(f"{module}@*.symbols.json")]:
                shutil.copy2(source, module_graphs / source.name)
            if module in REEXPORTS:
                include_reexports(module_graphs / graph.name,
                                  [graphs / f"{name}.symbols.json" for name in REEXPORTS[module]])
            archive = workspace / f"{module}.doccarchive"
            run([docc, "convert", ROOT / "Sources" / module / f"{module}.docc",
                 "--additional-symbol-graph-dir", module_graphs,
                 "--output-path", archive,
                 "--fallback-bundle-identifier", f"org.spectro.esw.{module}",
                 "--fallback-default-module-kind", "Library",
                 "--hosting-base-path", args.hosting_base_path,
                 "--warnings-as-errors", "--analyze"])
            archives.append(archive)
        combined = workspace / "Combined.doccarchive"
        run([docc, "merge", *archives, "--output-path", combined,
             "--synthesized-landing-page-name", "ESW Libraries"])
        previous = workspace / "Previous.doccarchive"
        if output.exists():
            output.rename(previous)
        try:
            combined.rename(output)
        except OSError:
            if previous.exists():
                previous.rename(output)
            raise

    print(f"\nDocumentation: {output}")
    prefix = args.hosting_base_path.strip("/")
    if prefix:
        print(f"Mount this archive at /{prefix}/ on your static host.")
    else:
        serve = ["python3", "-m", "http.server", "8000", "--bind", "127.0.0.1", "--directory", str(output)]
        print("Serve locally: " + shlex.join(serve))
        print("Open: http://127.0.0.1:8000/documentation/")


if __name__ == "__main__":
    try:
        main()
    except (subprocess.CalledProcessError, RuntimeError, OSError) as error:
        print(f"Documentation build failed: {error}", file=sys.stderr)
        sys.exit(1)

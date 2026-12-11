#!/usr/bin/env python3
"""Compile real consumers, reject invalid slot types, and verify incremental builds.

Usage: python3 scripts/check_integration.py
"""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]


def run(arguments, *, cwd=ROOT, succeeds=True):
    result = subprocess.run([str(arg) for arg in arguments], cwd=cwd, capture_output=True, text=True)
    output = result.stdout + result.stderr
    if succeeds and result.returncode != 0:
        raise RuntimeError(output[-12000:])
    if not succeeds and result.returncode == 0:
        raise AssertionError(f"Expected failure: {arguments}")
    return output


def main():
    argparse.ArgumentParser(description=__doc__).parse_args()
    run(["swift", "build", "--product", "ESWCompilerCLI"])
    run(["swift", "build", "--target", "ESW"])  # Probes import ESW and load ESWMacros.
    binary_dir = Path(run(["swift", "build", "--show-bin-path"]).strip())
    # The native build system keeps .swiftmodule files in Modules/.
    includes = [arg for path in (binary_dir, binary_dir / "Modules") if path.exists() for arg in ("-I", path)]
    # The native build system names the macro executable ESWMacros-tool.
    macros = next(path for path in (binary_dir / "ESWMacros", binary_dir / "ESWMacros-tool") if path.exists())
    plugin = ["-load-plugin-executable", f"{macros}#ESWMacros"]
    compiler = binary_dir / "ESWCompilerCLI"

    with tempfile.TemporaryDirectory(prefix="esw-integration-") as temporary:
        probe = Path(temporary)
        first = probe / "user_card.esw"
        second = probe / "user-card.hesw"
        first.write_text("<p>First</p>")
        second.write_text("<p>Second</p>")
        output = probe / "generated.swift"
        output.write_text("previous output")
        diagnostic = run([compiler, "--batch", "--root", probe, "--output", output, first, second], succeeds=False)
        assert "both generate renderUserCard" in diagnostic
        assert output.read_text() == "previous output", "Failed batches must not replace existing output"
        malformed = probe / "invalid.hesw"
        malformed.write_text("<div>\n<span>\n</div>")
        diagnostic = run([compiler, malformed], succeeds=False)
        assert f"{malformed}:3:1: error:" in diagnostic and "expected </span>" in diagnostic
        print("Batch collisions, atomic output, and template diagnostics passed.", flush=True)

        steady = probe / "steady.swift"
        batch = [compiler, "--batch", "--root", probe, "--output", steady, first]
        run(batch)
        written = steady.stat()
        run(batch)
        assert (steady.stat().st_mtime_ns, steady.stat().st_ino) == (written.st_mtime_ns, written.st_ino), \
            "Identical output must be left alone, or Swift compiles it again"
        first.write_text("<p>Changed</p>")
        run(batch)
        assert "Changed" in steady.read_text()

        # A copy of the tool, so its modification time can change without touching the build.
        tool = Path(shutil.copy2(compiler, probe / "compiler-copy"))
        component = probe / "Badge.swift"
        badge = probe / "badge.hesw"
        ordered = probe / "ordered.swift"
        declaration = 'struct Badge {{ static func render({}) -> String {{ "" }} }}\n'
        component.write_text(declaration.format("tone: String, text: String"))
        badge.write_text('<.badge text="a" tone="b" />')
        scan = [tool, "--batch", "--root", probe, "--cache", probe / "sources.json", "--output", ordered,
                "--view-source", component, badge]
        tone_first, text_first = 'Badge.render(tone: #"b"#, text: #"a"#)', 'Badge.render(text: #"a"#, tone: #"b"#)'
        run(scan)
        assert tone_first in ordered.read_text()
        stamp = component.stat()
        component.write_text(declaration.format("text: String, tone: String"))
        os.utime(component, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        run(scan)
        assert tone_first in ordered.read_text(), "A source with the same size and modification time must not be parsed again"
        os.utime(tool, ns=(stamp.st_atime_ns, tool.stat().st_mtime_ns + 10**9))
        run(scan)
        assert text_first in ordered.read_text(), "A different tool must not trust the previous tool's cache"
        component.write_text(declaration.format("tone: String, text: String"))
        os.utime(component, ns=(stamp.st_atime_ns, stamp.st_mtime_ns + 10**9))
        run(scan)
        assert tone_first in ordered.read_text(), "A source with a new modification time must be parsed again"
        print("Identical output is left alone, and unchanged sources are not parsed again.", flush=True)

        alpha, beta = probe / "alpha.esw", probe / "beta.esw"
        alpha.write_text("<p>Alpha</p>")
        beta.write_text("<p>Beta</p>")
        files = [probe / "alpha-generated.swift", probe / "beta-generated.swift", probe / "styles-generated.swift"]
        split = [compiler, "--batch", "--root", probe, alpha, beta] + [arg for file in files for arg in ("--output", file)]
        run(split)
        assert "func renderAlpha(" in files[0].read_text() and "renderBeta" not in files[0].read_text()
        assert "func renderBeta(" in files[1].read_text() and "enum ESWStyles" in files[2].read_text()
        stamps = [file.stat().st_mtime_ns for file in files]
        beta.write_text("<p>Beta, edited</p>")
        run(split)
        assert [file.stat().st_mtime_ns != stamp for file, stamp in zip(files, stamps)] == [False, True, False], \
            "Editing one template must rewrite only its file"
        diagnostic = run(split[:-2], succeeds=False)
        assert "one --output for each template" in diagnostic, diagnostic
        print("A batch writes one file per template and rewrites only the edited template's file.", flush=True)

        prefix = """import ESW
struct Row { let name: String }
struct Attributes { let count: Int }
struct ProbeTable: ESWComponent {
    static func render(entry: [ESWSlot<Attributes, Row>]) -> String { "" }
}
"""
        invalid_templates = [
            ('<.probe-table><:entry count="wrong" :let={row}>{row.name}</:entry></.probe-table>', "expected argument type 'Int'"),
            ('<.probe-table><:entry count={1} :let={row}>{row.missing}</:entry></.probe-table>', "has no member 'missing'"),
            ('<.probe-table><:entry count={row.name.count} :let={row}>{row.name}</:entry></.probe-table>', "cannot find 'row' in scope"),
            ('<.probe-table />', "missing argument for parameter 'entry'"),
        ]
        for index, (template, expected) in enumerate(invalid_templates):
            source = probe / f"invalid-slot-{index}.swift"
            source.write_text(prefix + 'let html = #hesw(#"' + template + '"#)\n')
            diagnostic = run(["swiftc", "-typecheck", *includes, *plugin, source], succeeds=False)
            assert expected in diagnostic, diagnostic
        print("Swift rejects wrong slot attributes, wrong row members, escaped binding scopes, and missing required slots.", flush=True)

        card = probe / "card.swift"
        for parameters, expression, renamed in (
            ("content _: String", "content", True),
            ("content: String", "content", False),
            ("content _: String, post: (content: String, id: Int)", "post.content", False),  # A member, not the parameter.
        ):
            card.write_text('import ESW\nstruct Card: ESWComponent {\n'
                            f'    static func render({parameters}) -> String {{ #hesw("<section>{{{expression}}}</section>") }}\n}}\n')
            diagnostic = run(["swiftc", "-typecheck", *includes, *plugin, card], succeeds=not renamed)
            assert ("'content' is only the argument label of a parameter named '_'" in diagnostic) == renamed, diagnostic
            assert ("unusedArguments" in diagnostic) == renamed, diagnostic
        print("A template that uses a parameter a formatter renamed to _ says what happened.", flush=True)

        leak_template = probe / "leak.hesw"
        leak_view = probe / "LeakView.swift"
        leak_output = probe / "leak-generated.swift"
        leak_view.write_text('import ESW\nstruct Secret { let hash: String }\n@ESWTemplate("leak.hesw")\n'
                             'struct LeakView { let user: Secret; let items: [String]; let name: String? }\n')
        leak_template.write_text("<p>{name}</p>\n<p>{user}</p>\n<p><%= items %></p>\n"
                                 '<p title={name} hidden={name == nil} class={["a", name, true, nil]} data-n={1}></p>\n'
                                 "<p title={user}></p>\n<p class={[\"a\", user]}></p>\n")
        run([compiler, leak_template, "--view-source", leak_view, "--source-location", "--output", leak_output])
        diagnostic = run(["swiftc", "-typecheck", *includes, *plugin, leak_view, leak_output])
        warnings = [line.split(": warning:")[0] for line in diagnostic.splitlines()
                    if line.startswith(str(leak_template)) and "must conform to ESWRenderable" in line]
        assert warnings == [f"{leak_template}:{line}" for line in ("2:14", "3:14", "5:31", "6:31")], diagnostic
        print("Unrenderable template output and attribute values warn on their template line.", flush=True)

        typed_template = probe / "typed.esw"
        companion = probe / "TypedView.swift"
        typed_output = probe / "typed-generated.swift"
        companion.write_text('import ESW\n@ESWTemplate("typed.esw")\nstruct TypedView { let email: String }\n')
        typed_template.write_text('<p><%= emali %></p>\n')
        run([compiler, typed_template, "--view-source", companion, "--source-location", "--output", typed_output])
        diagnostic = run(["swiftc", "-typecheck", *includes, *plugin, companion, typed_output], succeeds=False)
        assert "cannot find 'emali' in scope" in diagnostic, diagnostic
        assert str(typed_template) + ":1:" in diagnostic, diagnostic
        typed_template.write_text('<p><%= email %></p>\n')
        run([compiler, typed_template, "--view-source", companion, "--output", typed_output])
        caller = probe / "main.swift"
        caller.write_text("let html = TypedView(email: 42).render()\n")
        diagnostic = run(["swiftc", "-typecheck", *includes, *plugin, companion, typed_output, caller], succeeds=False)
        assert "expected argument type 'String'" in diagnostic, diagnostic
        companion.write_text('import ESW\n@ESWTemplate("typed.esw")\npublic struct TypedView { let email = "public"; public init() {} }\n')
        run([compiler, typed_template, "--view-source", companion, "--output", typed_output])
        run(["swiftc", "-emit-module", "-module-name", "ViewProbe", *includes, *plugin,
             companion, typed_output, "-o", probe / "ViewProbe.swiftmodule"])
        caller.write_text("import ViewProbe\nlet html = TypedView().render()\n")
        run(["swiftc", "-typecheck", *includes, "-I", probe, caller])
        print("Typed views preserve Swift input checking, template diagnostics, and public access across modules.", flush=True)

        unnamed_template = probe / "show.live.hesw"
        unnamed_output = probe / "unnamed-generated.swift"
        unnamed_template.write_text("<h1>Monitor</h1>\n<p>{monitor}</p>\n")
        run([compiler, unnamed_template, "--source-location", "--output", unnamed_output])
        diagnostic = run(["swiftc", "-typecheck", *includes, *plugin, unnamed_output], succeeds=False)
        assert "cannot find 'monitor' in scope" in diagnostic, diagnostic
        assert any(line.startswith(f"{unnamed_template}:2:") and "no @ESWTemplate view names it" in line
                   for line in diagnostic.splitlines()), diagnostic
        unnamed_template.write_text("<%! var monitor: String %>\n<h1>Monitor</h1>\n<p>{monitor}</p>\n")
        run([compiler, unnamed_template, "--source-location", "--output", unnamed_output])
        diagnostic = run(["swiftc", "-typecheck", *includes, *plugin, unnamed_output])
        assert "warning" not in diagnostic, diagnostic
        print("A template that no view names says why the names it uses are missing.", flush=True)

        previous_output = typed_output.read_bytes()
        duplicate = probe / "DuplicateView.swift"
        duplicate.write_text('import ESW\n@ESWTemplate("typed.esw")\nstruct DuplicateView {}\n')
        diagnostic = run([compiler, typed_template, "--view-source", companion,
                          "--view-source", duplicate, "--output", typed_output], succeeds=False)
        assert "already associated" in diagnostic, diagnostic
        assert typed_output.read_bytes() == previous_output
        diagnostic = run([compiler, "--batch", "--view-source", companion,
                          "--output", typed_output], succeeds=False)
        assert "missing or is not a template input" in diagnostic, diagnostic
        assert typed_output.read_bytes() == previous_output
        diagnostic = run(["swiftc", "-typecheck", *includes, *plugin, companion], succeeds=False)
        assert "does not conform to protocol 'ESWView'" in diagnostic, diagnostic
        print("Missing templates, duplicate associations, and missing build output fail without replacing generated files.", flush=True)

    fixture = ROOT / "Fixtures/PluginConsumer"
    run(["swift", "run", "--disable-sandbox", "App"], cwd=fixture)

    def generated():
        return {file: file.stat().st_mtime_ns for file in (fixture / ".build/plugins/outputs").rglob("ESWBuildPlugin/*.swift")}

    before = generated()
    assert before
    unrelated = fixture / "Sources/App/main.swift"
    original = unrelated.read_bytes()
    modified = original + b"\n// ESW_UNRELATED_EDIT_PROBE_3F6C2B90\n"
    try:
        unrelated.write_bytes(modified)
        run(["swift", "run", "--disable-sandbox", "App"], cwd=fixture)
        assert generated() == before, "A Swift edit that changes no generated code must not rewrite it"
    finally:
        if unrelated.read_bytes() != modified:
            raise RuntimeError("The unrelated-edit probe changed concurrently; refusing to overwrite it")
        unrelated.write_bytes(original)
    print("A Swift edit that changes no generated code leaves the generated files alone; source restored.", flush=True)
    template = fixture / "Sources/App/Views/posts/index.esw"
    original = template.read_bytes()
    marker = "ESW_INCREMENTAL_PROBE_7DADF281"
    modified = original + f"\n<p>{marker}</p>\n".encode()
    before = generated()
    try:
        template.write_bytes(modified)
        run(["swift", "run", "--disable-sandbox", "App", marker], cwd=fixture)
        changed = [file.name for file, stamp in generated().items() if before.get(file) != stamp]
        assert changed == ["Views+posts+index.esw.swift"], f"Editing one template must regenerate only its file: {changed}"
    finally:
        if template.read_bytes() != modified:
            raise RuntimeError("The incremental probe template changed concurrently; refusing to overwrite it")
        template.write_bytes(original)
    run(["swift", "run", "--disable-sandbox", "App"], cwd=fixture)
    print("Consumer runtime assertions and template-only incremental rebuild passed; source restored.", flush=True)

    typed_template = fixture / "Sources/App/Views/registration.esw"
    companion = typed_template.parent / "RegistrationView.swift"
    original_template = typed_template.read_bytes()
    original_companion = companion.read_bytes()
    marker = "ESW_TYPED_INCREMENTAL_PROBE_86A99341"
    modified_template = original_template + f"\n<p>{marker}</p>\n".encode()
    modified_companion = original_companion.replace(b"struct RegistrationView", b"public struct RegistrationView", 1)
    assert modified_companion != original_companion
    companion_changed = False
    try:
        typed_template.write_bytes(modified_template)
        run(["swift", "run", "--disable-sandbox", "App", "--typed-template", marker], cwd=fixture)
        companion.write_bytes(modified_companion)
        companion_changed = True
        run(["swift", "run", "--disable-sandbox", "App", "--typed-template", marker], cwd=fixture)
        assert any("extension RegistrationView {\n    public func render()" in path.read_text()
                   for path in generated()), "A view-source-only edit must regenerate the method visibility"
    finally:
        if typed_template.read_bytes() != modified_template:
            raise RuntimeError("Typed template changed concurrently; refusing to overwrite it")
        typed_template.write_bytes(original_template)
        if companion_changed:
            if companion.read_bytes() != modified_companion:
                raise RuntimeError("Companion changed concurrently; refusing to overwrite it")
            companion.write_bytes(original_companion)
    run(["swift", "run", "--disable-sandbox", "App"], cwd=fixture)
    print("Typed template-only and view-source-only incremental rebuilds passed; sources restored.", flush=True)


if __name__ == "__main__":
    main()

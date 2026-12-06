#!/usr/bin/env python3
"""Check that every component this repository ships has a contract document.

A component with no contract is a package with no meaning: an instance document can name it,
and nothing says what naming it does. This suite fails on that, and on the smaller
inconsistencies that follow from it.

    python3 scripts/verify-contracts.py

Exit status: 0 every component is documented, 1 otherwise.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DOCS = ROOT / "docs"

# The components this repository exports. Written once, here: the README and the documents
# are checked against it rather than against each other.
COMPONENTS = {
    "eutopia-subprocess": "process",
    "eutopia-sandbox": "confinement",
    "eutopia-sandbox-policy": "confinement",
    "eutopia-permission": "permission",
    "eutopia-credentials": "credentials",
    "eutopia-approval": "approval",
}

DOCUMENTS = sorted(COMPONENTS.values())

failures: list[str] = []
passes = 0


def check(name: str, ok: bool, detail: str = "") -> None:
    global passes
    if ok:
        passes += 1
        print(f"ok   {name}")
    else:
        failures.append(name)
        print(f"FAIL {name}" + (f"\n     {detail}" if detail else ""))


def read(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def test_every_component_has_a_document() -> None:
    missing = []
    for component, doc in COMPONENTS.items():
        path = DOCS / f"{doc}.md"
        if not path.exists():
            missing.append(f"{component}: no {doc}.md")
            continue
        if component not in read(path):
            missing.append(f"{component}: not named in {doc}.md")
    check("every component is named in a document", not missing, "; ".join(missing))


def test_every_document_has_a_scope() -> None:
    missing = [d for d in DOCUMENTS if not re.search(r"^## (Scope|范围)$", read(DOCS / f"{d}.md"), re.M)]
    check("every document states its scope", not missing, ", ".join(missing))


def test_scope_states_what_it_excludes() -> None:
    vague = []
    for d in DOCUMENTS:
        text = read(DOCS / f"{d}.md")
        m = re.search(r"^## (Scope|范围)\n\n(.*?)(?=\n## )", text, re.S | re.M)
        if not m:
            continue
        if not re.search(r"\b(It does not|does not|不)(\s|\b)", m.group(2), re.I):
            vague.append(d)
    check("every scope states what the document does not cover", not vague, ", ".join(vague))


def test_no_second_security_mechanism() -> None:
    """AGENTS.md hard rule 1: isolation lives in the operating system.

    A document that described an in-language check as a boundary would be contradicting the
    rule the repository is built on.
    """
    pattern = re.compile(r"(filter|sanitiz|allowlist|denylist|blacklist|whitelist)[^.\n]{0,60}"
                         r"(secure|saf(?:e|ety)|sandbox|isolat|protect)", re.I)
    offenders = []
    for d in DOCUMENTS:
        for m in pattern.finditer(read(DOCS / f"{d}.md")):
            offenders.append(f"{d}.md")
    check("no document puts a boundary behind an in-language predicate",
          not offenders, ", ".join(offenders))


def test_documents_cross_link() -> None:
    broken = []
    for path in list(DOCS.glob("*.md")) + [ROOT / "README.md"]:
        if path.name.endswith(".zh.md"):
            continue
        for m in re.finditer(r"\]\(([A-Za-z0-9_./-]+\.md)\)", read(path)):
            target = (path.parent / m.group(1)).resolve()
            if not target.exists():
                broken.append(f"{path.name} -> {m.group(1)}")
    check("every relative markdown link resolves", not broken, ", ".join(broken))


def test_readme_lists_every_component() -> None:
    readme = read(ROOT / "README.md")
    missing = [c for c in COMPONENTS if c not in readme]
    check("the README names every component", not missing, ", ".join(missing))


def test_no_private_topology() -> None:
    pattern = re.compile(r"(astra-lab\.org|nb\.internal|10\.\d+\.\d+\.\d+|192\.168\.|\.kdbx|KeePass)")
    offenders = []
    for path in list(DOCS.glob("*.md")) + [ROOT / "README.md", ROOT / "AGENTS.md"]:
        for i, line in enumerate(read(path).splitlines(), 1):
            if pattern.search(line):
                offenders.append(f"{path.name}:{i}")
    check("committed content names no internal host or credential path",
          not offenders, ", ".join(offenders))


def main() -> int:
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    for t in tests:
        t()
    print(f"\npassed: {passes}  failed: {len(failures)}")
    if failures:
        print("\nfailures:")
        for f in failures:
            print(f"  {f}")
    return 0 if not failures else 1


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Build docs/SOLUTION.md: all four exercise sections in one document.

The output is generated from README.md and docs/*.md, so there is a single
source of truth. Re-running produces the same file for the same inputs.
Standard library only.

Usage: python3 scripts/build-solution.py
"""
from __future__ import annotations

import os
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "docs" / "SOLUTION.md"

# Key files shown in the appendix, in reading order.
APPENDIX_FILES = [
    ("Application", "app/main.go", "go"),
    ("Dockerfile", "app/Dockerfile", "dockerfile"),
    ("Terraform – main.tf", "infra/main.tf", "hcl"),
    ("Terraform – variables.tf", "infra/variables.tf", "hcl"),
    ("Terraform – outputs.tf", "infra/outputs.tf", "hcl"),
    ("Kubernetes – deployment.yaml", "k8s/base/deployment.yaml", "yaml"),
    ("Kubernetes – networkpolicy.yaml", "k8s/base/networkpolicy.yaml", "yaml"),
    ("Pipeline – ci-cd.yaml", ".github/workflows/ci-cd.yaml", "yaml"),
    ("Pipeline – deploy.yaml", ".github/workflows/deploy.yaml", "yaml"),
    ("Alert rules – alerts.yaml", "docs/alerts.yaml", "yaml"),
]

FENCE = re.compile(r"^\s*(```|~~~)")
LINK = re.compile(r"(\]\()([^)#\s]+)((?:#[^)]*)?\))")


def read(rel: str) -> str:
    return (ROOT / rel).read_text(encoding="utf-8")


def split_h2(markdown: str) -> dict[str, str]:
    """Split a document into {'## heading': body} by level-2 headings
    (outside code blocks). Text before the first heading goes under ''."""
    parts: dict[str, list[str]] = {"": []}
    current, in_code = "", False
    for line in markdown.splitlines():
        if FENCE.match(line):
            in_code = not in_code
        if not in_code and line.startswith("## "):
            current = line[3:].strip()
            parts[current] = []
            continue
        parts[current].append(line)
    return {k: "\n".join(v).strip("\n") for k, v in parts.items()}


def find(parts: dict[str, str], prefix: str) -> str:
    for title, body in parts.items():
        if title.startswith(prefix):
            return body
    raise KeyError(f"section starting with {prefix!r} not found")


def strip_h1(markdown: str) -> str:
    lines = markdown.splitlines()
    if lines and lines[0].startswith("# "):
        lines = lines[1:]
    return "\n".join(lines).strip("\n")


def demote(markdown: str, levels: int) -> str:
    """Add `levels` '#' to every heading outside code blocks."""
    out, in_code = [], False
    for line in markdown.splitlines():
        if FENCE.match(line):
            in_code = not in_code
        if not in_code and re.match(r"^#{1,5} ", line):
            line = "#" * levels + line
        out.append(line)
    return "\n".join(out)


def relink(markdown: str, source: str) -> str:
    """Rewrite relative links so they work from docs/SOLUTION.md."""
    src_dir = (ROOT / source).parent

    def fix(m: re.Match) -> str:
        target = m.group(2)
        if re.match(r"^[a-z]+:", target):  # http:, https:, mailto:
            return m.group(0)
        new = os.path.relpath((src_dir / target).resolve(), OUT.parent)
        return f"{m.group(1)}{new}{m.group(3)}"

    out, in_code = [], False
    for line in markdown.splitlines():
        if FENCE.match(line):
            in_code = not in_code
        out.append(line if in_code else LINK.sub(fix, line))
    return "\n".join(out)


def alert_table(alerts_yaml: str) -> str:
    """Summarise alert names, groups and severities without a YAML library."""
    rows, group, alert = [], "", None
    for line in alerts_yaml.splitlines():
        if m := re.match(r"^\s+- name: (\S+)", line):
            group = m.group(1)
        elif m := re.match(r"^\s+- alert: (\S+)", line):
            alert = m.group(1)
        elif alert and (m := re.match(r"^\s+severity: (\S+)", line)):
            rows.append(f"| `{alert}` | {group} | {m.group(1)} |")
            alert = None
    return "| Alert | Group | Severity |\n|---|---|---|\n" + "\n".join(rows)


def section(title: str, body: str) -> str:
    return f"## {title}\n\n{body.strip()}\n"


def main() -> None:
    readme = split_h2(read("README.md"))
    rd = lambda prefix: relink(demote(find(readme, prefix), 1), "README.md")  # noqa: E731

    network = relink(demote(strip_h1(read("docs/network-design.md")), 1), "docs/network-design.md")
    observ = relink(demote(strip_h1(read("docs/observability.md")), 1), "docs/observability.md")
    run = relink(demote(strip_h1(read("docs/RUN.md")), 1), "docs/RUN.md")
    testing = relink(demote(strip_h1(read("docs/TESTING.md")), 1), "docs/TESTING.md")
    alerts = read("docs/alerts.yaml")

    appendix = []
    for title, path, lang in APPENDIX_FILES:
        appendix.append(
            f"<details>\n<summary><b>{title}</b> (<code>{path}</code>)</summary>\n\n"
            f"```{lang}\n{read(path).rstrip()}\n```\n\n</details>\n"
        )

    doc = [
        "# Platform Engineer / DevOps Engineer – Combined Solution\n",
        "> **Generated file.** Built by `scripts/build-solution.py` from `README.md` "
        "and `docs/`. Edit those sources, then re-run the script.\n",
        "## Contents\n",
        "1. [Overview and deviations from the brief](#overview-and-deviations-from-the-brief)\n"
        "2. [Section 1 – Platform Engineering Baseline](#section-1--platform-engineering-baseline)\n"
        "3. [Section 2 – Security Hardening](#section-2--security-hardening)\n"
        "4. [Section 3 – Connectivity & Network Engineering](#section-3--connectivity--network-engineering)\n"
        "5. [Section 4 – SRE, Observability & Reliability](#section-4--sre-observability--reliability)\n"
        "6. [Assumptions and known limitations](#assumptions-and-known-limitations)\n"
        "7. [How to run](#how-to-run)\n"
        "8. [How to test and produce evidence](#how-to-test-and-produce-evidence)\n"
        "9. [Appendix – key files](#appendix--key-files)\n",
        section(
            "Overview and deviations from the brief",
            relink(readme[""].split("\n", 1)[-1], "README.md")
            + "\n\n### Repository layout\n\n" + rd("Repository layout")
            + "\n\n### GitHub Actions instead of Azure DevOps\n\n" + rd("Deviation from the brief: GitHub Actions")
            + "\n\n### Mermaid instead of draw.io\n\n" + rd("Deviation from the brief: Mermaid"),
        ),
        section(
            "Section 1 – Platform Engineering Baseline",
            "### Part 1 – Containerize an application\n\n" + rd("Part 1")
            + "\n\n### Part 2 – Infrastructure as Code\n\n" + rd("Part 2")
            + "\n\n### Part 3 – CI/CD pipeline\n\n" + rd("Part 3"),
        ),
        section("Section 2 – Security Hardening", rd("Security")),
        section("Section 3 – Connectivity & Network Engineering", network),
        section(
            "Section 4 – SRE, Observability & Reliability",
            observ + "\n\n### Alert rules summary\n\n" + alert_table(alerts)
            + "\n\nThe full rules are in the appendix and in [`alerts.yaml`](alerts.yaml).",
        ),
        section(
            "Assumptions and known limitations",
            "### Assumptions\n\n" + rd("Assumptions")
            + "\n\n### Known limitations / missing improvements\n\n" + rd("Known limitations"),
        ),
        section("How to run", run),
        section("How to test and produce evidence", testing),
        section("Appendix – key files", "\n".join(appendix)),
    ]

    OUT.write_text("\n".join(doc).rstrip() + "\n", encoding="utf-8")
    print(f"wrote {OUT.relative_to(ROOT)} ({len(OUT.read_text().splitlines())} lines)")


if __name__ == "__main__":
    main()

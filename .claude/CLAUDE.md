# Project instructions for Claude

This repository is Ahmed's submission for the **Platform Engineer / DevOps
Engineer interview exercise (Round 2)**: four sections covering a
containerised Go app on Azure (Section 1), security hardening (Section 2), a
multi-cloud network design (Section 3) and an observability design
(Section 4).

## Rules from the exercise brief (non-negotiable)

The brief **allows** public documentation and AI assistants, but:

1. **The work must be Ahmed's own and something he understands.** Never make
   a change without explaining *what* changed and *why* in plain words. If a
   change introduces a concept Ahmed may not know, explain it, or offer the
   `interview-prep` skill to walk through it.
2. **Never submit or claim work that was not done.** Do not write "tested",
   "validated" or scan results into the README unless the command was
   actually run and its output is in `docs/security/` or a pipeline run.
   If something could not be run, say so.
3. **If stuck, document what was tried and why** (the brief says this is
   valuable). Use the `log-attempt` skill; never hide a failed approach.
4. **Clear assumptions and explicit trade-offs.** Every deviation from the
   brief or accepted risk is written down (README "Deviation" sections,
   Security trade-offs table, `#checkov:skip` reasons).
5. **Reasonable defaults over over-engineering.** Prefer the simplest thing
   that meets the requirement; list bigger ideas under "What I would fix next".
6. **Safe re-runs and repeatable workflows.** Scripts must be idempotent;
   generated files (`docs/SOLUTION.md`, PNG diagrams) are rebuilt by script,
   never edited by hand.
7. **Evidence of validation.** Prefer logs, scan output and assertions over
   claims.

## Repository map

| Path | What | Section |
|---|---|---|
| `app/` | Go service, tests, Dockerfile | 1, 2 |
| `infra/` | Terraform: ACR, AKS, GitHub OIDC identity | 1, 2 |
| `k8s/base/` | Kustomize manifests, NetworkPolicy, PDB | 1, 2 |
| `.github/workflows/` | `ci-cd.yaml` (test, scans, build, push) + reusable `deploy.yaml` | 1, 2 |
| `scripts/` | Idempotent bootstrap, scan and doc-build scripts | all |
| `docs/network-design.md` | Multi-cloud network design (Mermaid) | 3 |
| `docs/observability.md`, `docs/alerts.yaml` | Observability design + PrometheusRule | 4 |
| `docs/RUN.md` | Step-by-step run guide | all |
| `docs/TESTING.md`, `scripts/evidence.sh` | Tests that produce evidence in `docs/evidence/` | all |
| `docs/SOLUTION.md` | **Generated**: all sections combined (`scripts/build-solution.py`) | all |
| `docs/security/` | Scan evidence | 2 |

## Decisions already made (do not silently change)

- Pipeline: **GitHub Actions** instead of Azure DevOps (easier, cheaper PoC; same OIDC model).
- Diagrams: **Mermaid** instead of draw.io (text, reviewable in PRs, rendered by GitHub).
- Cloud: Azure (ACR + AKS Free tier); auth via OIDC federation only, no secrets.
- Scan policy: fail on **fixable** HIGH/CRITICAL; exceptions only in `.trivyignore.yaml` with a reason and an expiry date.
- Observability: OpenTelemetry + Grafana stack; SLOs 99.9% availability, 99% < 500 ms.

## Skills in this repo

| Skill | Use when |
|---|---|
| `validate-all` | Before any commit or claim of "it works": runs every local check |
| `security-evidence` | Producing or refreshing scan output for Section 2 |
| `render-diagrams` | A Mermaid diagram in `docs/` changed |
| `build-solution-doc` | Any source doc changed: regenerate `docs/SOLUTION.md` |
| `log-attempt` | Something failed or an approach was abandoned |
| `interview-prep` | Ahmed wants to check he understands a file or section |
| `humanizer` | Final pass on README and `docs/*.md` prose (file mode; never touches code blocks) |

No pre-existing skills were used to build the repo; these skills capture
the workflow that was used, so it can be repeated consistently.

## Conventions

- Commits: one logical change each, message says what and why.
- Pin versions (actions by commit SHA, tools by version); Dependabot updates them.
- Keep prose plain and specific; run `humanizer` on prose before submission.

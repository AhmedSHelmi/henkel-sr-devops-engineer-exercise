---
name: build-solution-doc
description: Regenerate docs/SOLUTION.md, the single combined document with all four sections, from README.md and the docs. Use after any change to README.md, docs/network-design.md, docs/observability.md or docs/alerts.yaml.
---

# Build the combined solution document

`docs/SOLUTION.md` is **generated**. Never edit it by hand: edits would be
lost and the two copies would drift apart.

## Steps

1. Regenerate:
   ```bash
   python3 scripts/build-solution.py
   ```
2. Check the result:
   - Every section heading 1–4 is present and in order.
   - Relative links work from `docs/` (the script rewrites them).
   - Mermaid blocks are intact (GitHub preview or `render-diagrams`).
3. Commit `docs/SOLUTION.md` together with the source change that caused it.

## Where content comes from

| SOLUTION.md part | Source |
|---|---|
| Overview, deviations, Section 1, Section 2 | `README.md` |
| Section 3 | `docs/network-design.md` |
| Section 4 | `docs/observability.md` + rule summary from `docs/alerts.yaml` |
| Appendix (key files) | `app/Dockerfile`, `infra/main.tf`, workflows, manifests |

To change what is included, edit `scripts/build-solution.py`, not the output.

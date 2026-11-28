---
name: security-evidence
description: Produce or refresh Section 2 security evidence (Trivy image/fs, govulncheck, Checkov) in docs/security/, triage findings against the repo's fail-on-fixable-HIGH/CRITICAL policy, and update the README Security evidence table. Use when scan output is missing, stale, or a dependency/base image changed.
---

# Security evidence

Section 2 requires **scan output, not just claims**, and honest notes on
what was left out.

## Steps

1. Run the scan script (needs docker, trivy >= 0.60, checkov, go):
   ```bash
   scripts/security-scan.sh
   ```
   It writes `docs/security/{image-info,trivy-image,trivy-fs,govulncheck,checkov-terraform}.txt`.
2. Triage every HIGH/CRITICAL finding using the policy in the README:
   - **Fix available** → fix it (bump base image / Go version / dependency),
     rebuild and re-scan. Do not ignore a fixable finding to make the build pass.
   - **No fix available** → leave it; it is reported but does not block.
   - **Not exploitable here** (for example, the vulnerable function is never
     called, which govulncheck shows) → add it to `.trivyignore.yaml` with
     `statement` (why) and `expired_at` (review date, at most 90 days ahead).
3. Update the **Evidence** table in the README Security section with the
   real numbers from the files. Do not copy numbers from an earlier run.
4. Show Ahmed a short summary: findings by severity, what was fixed, what
   was accepted and why. He must be able to explain each accepted finding.
5. Commit the evidence files together with any fix, in one commit.

## Rules

- Never edit scan output by hand.
- Never lower the gate (`--severity`, `--exit-code`) to get a green build;
  if the policy should change, write the reason in the README trade-offs table.

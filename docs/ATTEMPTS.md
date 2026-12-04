# Attempts, dead ends and how they were resolved

## 2026-11-28 – First pipeline run: image scan gate failed on Go stdlib CVEs

- **Goal:** first push of the repository; run the full `ci-cd` pipeline.
- **What happened:** `test`, `sca` (Trivy fs), `iac` (Checkov) and the
  container smoke test passed, but **`Image scan gate (fail on fixable
  HIGH/CRITICAL)` failed**:

  ```
  app (gobinary)
  Total: 23 (HIGH: 23, CRITICAL: 0)
  │ stdlib │ CVE-2026-111943 │ HIGH │ fixed │ v1.24.13 │ 1.26.10, 1.27.3 │ crypto/x509: ... │
  ```

  (Run: https://github.com/AhmedSHelmi/henkel-sr-devops-engineer-exercise/actions/runs/46192465426)
- **Root cause:** the image was built with Go **1.24**, which is out of
  support; the fixes were only released for 1.26 and 1.27. The Go standard
  library is compiled into the binary, so the "distroless" runtime image
  still carried them.
- **Why govulncheck passed but Trivy failed:** govulncheck only reports
  vulnerabilities in code the app actually **calls** (the service never uses
  `crypto/x509`, for example). Trivy reports every vulnerable stdlib version
  in the binary. The policy deliberately gates on Trivy: a fixable HIGH is
  fixed, not argued away, and reachability can change as code grows.
- **What I did:** bumped Go to **1.27** in both `app/Dockerfile`
  (`golang:1.27-alpine`) and `app/go.mod`, so the image build and the CI
  tests/govulncheck use the same toolchain. Dependabot's PR #2 only changed
  the Dockerfile, which would have left tests running on 1.24.
- **Outcome:** fixed in PR `fix/go-1.27-stdlib-cves`; the gate re-runs on
  the PR before merge.
- **With more time:** let Dependabot (or Renovate) own Go version bumps for
  both `go.mod` and the base image together, and pin the base image by
  digest.
- **Observation:** this is the gate working as designed: the vulnerable
  image was never pushed to ACR.

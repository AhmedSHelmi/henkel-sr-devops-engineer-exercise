---
name: validate-all
description: Run every local check for the interview-exercise repo (Go tests, Docker build, Terraform fmt/validate, Checkov, actionlint, PromQL, Mermaid) and report what passed, failed or could not run. Use before committing or before claiming anything works.
---

# Validate all

The exercise brief values **evidence of validation** and forbids claiming
work you do not understand. This skill runs every check and reports the
honest result: passed, failed, or **not run** (with the reason).

## Steps

Run from the repository root. Run each step even if an earlier one fails,
then report a table at the end.

1. **Go**
   ```bash
   (cd app && go vet ./... && go test -race -count=1 ./...)
   ```
2. **Docker image** (needs Docker and registry access)
   ```bash
   docker build --build-arg VERSION=$(git rev-parse --short HEAD) -t platform-exercise:local app/
   docker image inspect platform-exercise:local --format '{{.Size}} bytes, user={{.Config.User}}'
   docker run -d --rm --name pe-check -p 8080:8080 --read-only --cap-drop ALL platform-exercise:local
   sleep 2; curl -fsS localhost:8080/health; docker stop pe-check
   ```
   The user must be `65532:65532` and `/health` must return `{"status":"ok",...}`.
3. **Terraform** (needs Terraform >= 1.9; `-backend=false` avoids touching state)
   ```bash
   terraform -chdir=infra fmt -check -recursive
   terraform -chdir=infra init -backend=false -input=false
   terraform -chdir=infra validate
   ```
4. **Checkov** on Terraform, workflows and secrets
   ```bash
   checkov -d . --framework terraform,github_actions,secrets --compact --quiet
   ```
   Expected: 0 failed. Every skip must have a written reason in the code.
5. **Kubernetes manifests** (rendered, as the pipeline does)
   ```bash
   kubectl kustomize k8s/base > /tmp/rendered.yaml
   checkov -f /tmp/rendered.yaml --framework kubernetes --compact --quiet
   ```
   CKV_K8S_14/43 fail locally because the image digest is only set in the
   pipeline; that is expected. Anything else is a real finding.
6. **Workflows**
   ```bash
   actionlint
   ```
7. **Alert rules** (promtool if available, otherwise the Python parser)
   ```bash
   promtool check rules <(yq '.spec' docs/alerts.yaml) \
     || python3 -c "import yaml,promql_parser as p;[p.parse(r['expr']) for g in yaml.safe_load(open('docs/alerts.yaml'))['spec']['groups'] for r in g['rules']];print('PromQL OK')"
   ```
8. **Mermaid diagrams** render: use the `render-diagrams` skill.

## Report

Finish with a table: `Check | Result (pass / fail / not run) | Evidence or reason`.
Never mark a check as passed unless its command ran in this session.
If something failed and the fix is not obvious, use `log-attempt`.

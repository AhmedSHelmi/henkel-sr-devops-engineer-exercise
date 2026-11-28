# Testing guide: producing every output the brief asks for

This guide runs each test and **saves its output as evidence** in
`docs/evidence/`. Every evidence file records the command, the time and the
exit code, so reviewers can see what was run and whether it passed.

`docs/RUN.md` explains how to run the system; this guide is about
**proving** it works, including tests that are **meant to fail** (negative
tests show the controls actually block things).

## How to use it

```bash
cd platform-exercise
source scripts/evidence.sh     # loads `ev` and `redact`
```

Each test is one `ev <file> '<command>'` line. Run the tests in order;
**Expected** says what a pass looks like. If a result differs, stop, fix
it, and record what happened with the `log-attempt` skill
(`docs/ATTEMPTS.md`): the brief values that.

## Checklist: brief requirement → evidence

| Brief requirement | Evidence file(s) | Test |
|---|---|---|
| **S1** App exposes `/health` on 8080 | `s1/04-run-health.txt` | A4 |
| **S1** Efficient Dockerfile, small image | `s1/02-image-size.txt`, `s1/03-cache-proof.txt` | A2, A3 |
| **S1** Simple test in pipeline | `s1/01-go-test.txt`, `s1/30-pipeline-main.txt` | A1, C3 |
| **S1** IaC incl. identities | `s1/10-tf-validate.txt` … `s1/16-identities.txt` | A6, B1–B5 |
| **S1** Build, push, deploy, validate | `s1/30-pipeline-main.txt`, `s1/32-deployed.txt` | C3, C4 |
| **S1** Secret handling (no secrets) | `s1/16-identities.txt`, `s1/21-gh-secrets.txt` | B4, C1 |
| **S2** Non-root, minimal base image | `s1/02-image-size.txt`, `s2/05-pod-security.txt` | A2, C4 |
| **S2** Vulnerability scan output | `docs/security/*.txt` | A5 |
| **S2** SCA + image scan as pipeline steps | `s2/01-pipeline-artifacts.txt` | C3 |
| **S2** High/Critical policy enforced | `s2/10-gate-fails.txt` | D1 |
| **S2** Credentials via OIDC | `s1/16-identities.txt`, `s2/02-pr-no-azure.txt` | B4, C2 |
| **S2** Runtime hardening works | `s2/11-psa-rejects-root.txt`, `s2/12-netpol-denies.txt` | D2, D3 |
| **S3** Network diagram | `docs/network-diagram.png`, `s3/01-mermaid.txt` | A11 |
| **S4** Alert rules valid | `s4/01-promtool.txt` | A10 |
| **All** Combined doc regenerates identically | `all/01-solution-doc.txt` | A12 |

---

## Phase A – Local tests (no Azure, about 20 minutes)

### A1. Unit tests

```bash
ev s1/01-go-test.txt 'cd app && go vet ./... && go test -race -count=1 -v ./...'
```

**Expected:** 3 tests `PASS`, exit code 0.

### A2. Build the image; check size, user and layers

```bash
ev s1/02-image-size.txt '
  docker build --build-arg VERSION=$(git rev-parse --short HEAD) -t platform-exercise:local app/ &&
  docker image ls platform-exercise:local &&
  docker image inspect platform-exercise:local --format "size={{.Size}} bytes user={{.Config.User}}" &&
  docker history --no-trunc --format "{{.Size}}\t{{.CreatedBy}}" platform-exercise:local'
```

**Expected:** about 8 MB; `user=65532:65532`; history shows only the
distroless base plus one `COPY` of the binary (no Go toolchain).

### A3. Prove the layer cache works

Change only source code; the dependency step must come from cache.

```bash
echo "// cache test" >> app/main.go
ev s1/03-cache-proof.txt 'docker build --progress=plain -t platform-exercise:local app/ 2>&1 | grep -E "go mod download|go build|CACHED"'
git checkout app/main.go
```

**Expected:** `go mod download` shows **CACHED**; only the `go build` step
re-runs.

### A4. Run the container and check `/health`

```bash
ev s1/04-run-health.txt '
  docker rm -f pe >/dev/null 2>&1; docker run -d --name pe -p 8080:8080 --read-only --cap-drop ALL platform-exercise:local &&
  sleep 35 &&
  curl -fsS -i localhost:8080/health && echo &&
  curl -s -o /dev/null -w "POST /health -> %{http_code}\n" -X POST localhost:8080/health &&
  docker inspect --format "health={{.State.Health.Status}} user={{.Config.User}}" pe &&
  docker stop -t 15 pe && docker logs pe; docker rm pe'
```

**Expected:** `HTTP/1.1 200`, body `{"status":"ok","version":"<sha>"}`;
POST → `405`; `health=healthy`; logs end with `server stopped` (graceful
shutdown on SIGTERM).

### A5. Security scans (Section 2 evidence)

```bash
scripts/security-scan.sh
```

**Expected:** `docs/security/` contains `trivy-image.txt` ending with
`GATE: PASS`, plus `trivy-fs.txt`, `govulncheck.txt` ("No vulnerabilities
found") and `checkov-terraform.txt` (`Failed checks: 0`).

### A6. Terraform format and validation (no Azure access needed)

```bash
ev s1/10-tf-validate.txt '
  terraform -chdir=infra fmt -check -recursive -diff &&
  terraform -chdir=infra init -backend=false -input=false -no-color &&
  terraform -chdir=infra validate -no-color'
```

**Expected:** no format diff; `Success! The configuration is valid.`
If `validate` reports an attribute error, fix it and record it with
`log-attempt`.

### A7. Checkov on Terraform, workflows and secrets

```bash
ev s2/20-checkov-repo.txt 'checkov -d . --framework terraform,github_actions,secrets --compact --quiet'
```

**Expected:** `Failed checks: 0`; 16 skipped (each with a reason in `infra/main.tf`).

### A8. Render the Kubernetes manifests and scan them

```bash
ev s2/21-k8s-render.txt 'kubectl kustomize k8s/base'
ev s2/22-checkov-k8s.txt 'kubectl kustomize k8s/base > /tmp/rendered.yaml && checkov -f /tmp/rendered.yaml --framework kubernetes --compact --quiet'
```

**Expected:** 5 objects rendered (Deployment, Service, 2 NetworkPolicies,
PDB) in namespace `platform-exercise`. Locally, Checkov fails only
`CKV_K8S_43` (image not pinned by digest), because the digest is set by the
pipeline; C3 shows the pipeline version passing.

### A9. Lint the workflows

```bash
ev s1/20-actionlint.txt 'actionlint -verbose'
```

**Expected:** no errors.

### A10. Validate the alert rules (Section 4)

`promtool` ships with Prometheus. It expects the `groups:` part of the file:

```bash
ev s4/01-promtool.txt 'yq ".spec" docs/alerts.yaml > /tmp/rules.yaml && promtool check rules /tmp/rules.yaml'
```

**Expected:** `SUCCESS: 31 rules found`.
(Without `yq`: `python3 -c "import yaml,sys;yaml.safe_dump(yaml.safe_load(open('docs/alerts.yaml'))['spec'],sys.stdout)" > /tmp/rules.yaml`.)

### A11. Render the Mermaid diagrams (Section 3 and 4)

```bash
ev s3/01-mermaid.txt '
  for f in docs/network-design.md docs/observability.md; do
    python3 -c "import re,sys;[open(f\"/tmp/{sys.argv[2]}-{i}.mmd\",\"w\").write(b) for i,b in enumerate(re.findall(r\"\`\`\`mermaid\n(.*?)\`\`\`\",open(sys.argv[1]).read(),re.S))]" "$f" "$(basename "$f" .md)"
  done
  for m in /tmp/network-design-*.mmd /tmp/observability-*.mmd; do mmdc -q -i "$m" -o "${m%.mmd}.png" -b white && echo "ok $m"; done &&
  mmdc -q -i docs/network-diagram.mmd -o docs/network-diagram.png -b white -s 2 && echo "network-diagram.png refreshed"'
```

**Expected:** 4 `ok` lines (3 network diagrams, 1 observability diagram).
Open `docs/network-diagram.png` and check that it is readable.

### A12. Combined document regenerates identically

```bash
ev all/01-solution-doc.txt 'python3 scripts/build-solution.py && sha256sum docs/SOLUTION.md && python3 scripts/build-solution.py && sha256sum docs/SOLUTION.md'
```

**Expected:** both checksums are equal (the script is repeatable).

---

## Phase B – Infrastructure on Azure (about 30 minutes)

First do RUN.md steps 4–5 (sign in, `export ARM_SUBSCRIPTION_ID=...`), then:

### B1. State backend is idempotent

```bash
ev s1/11-tfstate-bootstrap.txt 'scripts/bootstrap-tfstate.sh northeurope && echo "--- second run ---" && scripts/bootstrap-tfstate.sh northeurope'
```

**Expected:** both runs succeed; the second creates nothing new.

### B2. Plan

```bash
[ -f infra/terraform.tfvars ] || cp infra/terraform.tfvars.example infra/terraform.tfvars   # then edit it (RUN.md step 6)
ev s1/12-tf-plan.txt 'terraform -chdir=infra init -backend-config=backend.hcl -no-color && terraform -chdir=infra plan -no-color -out=tfplan'
```

**Expected:** `Plan: 12 to add, 0 to change, 0 to destroy` (about 12).

### B3. Apply and outputs

```bash
ev s1/13-tf-apply.txt 'terraform -chdir=infra apply -no-color tfplan && terraform -chdir=infra output -no-color'
```

**Expected:** `Apply complete!` and the outputs listed.

### B4. Re-plan shows no drift

```bash
ev s1/14-tf-noop.txt 'terraform -chdir=infra plan -no-color -detailed-exitcode'
```

**Expected:** `No changes.` and exit code 0. Exit code 2 means drift:
investigate before going further.

### B5. Identities and security settings are what the README claims

```bash
ev s1/16-identities.txt '
  RG=$(terraform -chdir=infra output -raw resource_group_name)
  ACR=$(terraform -chdir=infra output -raw acr_name)
  AKS=$(terraform -chdir=infra output -raw aks_name)
  CID=$(terraform -chdir=infra output -json github_actions_variables | jq -r .AZURE_CLIENT_ID)
  echo "== ACR"; az acr show -n "$ACR" --query "{adminUserEnabled:adminUserEnabled, sku:sku.name}" -o json
  echo "== AKS"; az aks show -g "$RG" -n "$AKS" --query "{localAccountsDisabled:disableLocalAccounts, azureRbac:aadProfile.enableAzureRbac, oidcIssuer:oidcIssuerProfile.enabled, workloadIdentity:securityProfile.workloadIdentity.enabled, pluginMode:networkProfile.networkPluginMode, networkPolicy:networkProfile.networkPolicy, podCidr:networkProfile.podCidr, azurePolicy:addonProfiles.azurepolicy.enabled}" -o json
  echo "== Federated credential subjects (GitHub OIDC)"; az identity federated-credential list -g "$RG" --identity-name "id-platformex-dev-github" --query "[].subject" -o tsv
  echo "== Deploy identity role assignments"; az role assignment list --assignee "$CID" --all --query "[].{role:roleDefinitionName, scope:scope}" -o table'
```

**Expected:** `adminUserEnabled: false`; `localAccountsDisabled: true`;
`azureRbac`, `oidcIssuer`, `workloadIdentity` and `azurePolicy` true;
`networkPolicy: cilium`; exactly 2 subjects (`…:ref:refs/heads/main`,
`…:environment:dev`); exactly 3 roles: `AcrPush` (registry),
`Azure Kubernetes Service Cluster User Role` (cluster) and
`Azure Kubernetes Service RBAC Writer` (scope ends in
`/namespaces/platform-exercise`).

### B6. Namespace bootstrap is idempotent

```bash
ev s1/17-namespace.txt 'scripts/bootstrap-cluster.sh && scripts/bootstrap-cluster.sh && kubectl get ns platform-exercise --show-labels'
```

**Expected:** `pod-security.kubernetes.io/enforce=restricted` label present.

---

## Phase C – Pipeline (about 20 minutes)

Do RUN.md step 8 (push the repo, `scripts/set-github-vars.sh`, create the
`dev` environment). Set `REPO=<your-user>/platform-exercise`.

### C1. GitHub has variables and no secrets

```bash
ev s1/21-gh-secrets.txt 'echo "== variables"; gh variable list --repo '"$REPO"'; echo "== secrets (should be empty)"; gh secret list --repo '"$REPO"''
```

**Expected:** 8 variables; the secrets list is **empty**.

### C2. A pull request never touches Azure

```bash
git switch -c test/pr-check && git commit --allow-empty -m "test: PR pipeline" && git push -u origin test/pr-check
gh pr create --repo "$REPO" --fill
sleep 30 && RUN=$(gh run list --repo "$REPO" --branch test/pr-check -L 1 --json databaseId -q '.[0].databaseId')
gh run watch "$RUN" --repo "$REPO"
ev s2/02-pr-no-azure.txt 'gh run view '"$RUN"' --repo '"$REPO"' --json jobs --jq ".jobs[] | .name as \$j | .steps[] | [\$j, .name, .conclusion] | @tsv"'
gh pr close test/pr-check --repo "$REPO" --delete-branch; git switch main
```

**Expected:** `test`, `sca`, `iac` and `build` succeed. In `build`,
`Azure login (OIDC)` and `Push to ACR` are **skipped**; `deploy-dev` does
not run.

### C3. Main pipeline: build, scan, push, deploy

```bash
gh workflow run ci-cd.yaml --repo "$REPO" --ref main
sleep 10 && RUN=$(gh run list --repo "$REPO" --workflow ci-cd.yaml --branch main -L 1 --json databaseId -q '.[0].databaseId')
gh run watch "$RUN" --repo "$REPO" --exit-status
ev s1/30-pipeline-main.txt 'gh run view '"$RUN"' --repo '"$REPO"' --json url,conclusion,jobs --jq "\"url: \(.url)\nconclusion: \(.conclusion)\", (.jobs[] | [.name, .conclusion] | @tsv)"'
ev s1/31-pipeline-log.txt 'gh run view '"$RUN"' --repo '"$REPO"' --log | grep -E "Image user|status\":\"ok|Pushed|digest|rolled out|Passed checks|Failed checks|Total: " | head -60'
ev s2/01-pipeline-artifacts.txt 'rm -rf /tmp/artifacts && gh run download '"$RUN"' --repo '"$REPO"' -D /tmp/artifacts && find /tmp/artifacts -type f -exec ls -l {} \;'
```

**Expected:** every job `success`. The log excerpt shows the non-root
check, the image `/health` check, the pushed digest, `successfully rolled
out` and the Checkov results on the rendered manifests. Artifacts include
`trivy-fs.sarif`, `trivy-image.sarif`, `sbom.cdx.json` and the Checkov
report. Keep the run URL for the README.

### C4. The cluster runs exactly the scanned image, hardened

```bash
ev s1/32-deployed.txt '
  NS=platform-exercise
  kubectl -n $NS get deploy,rs,pods,svc,networkpolicy,pdb -o wide
  echo "== image running in pods"; kubectl -n $NS get pods -l app.kubernetes.io/name=platform-exercise -o jsonpath="{range .items[*]}{.status.containerStatuses[0].imageID}{\"\n\"}{end}"
  echo "== digests in ACR"; az acr manifest list-metadata -r $(terraform -chdir=infra output -raw acr_name) -n platform-exercise --query "[].{digest:digest, tags:tags}" -o table
  echo "== rollout history"; kubectl -n $NS rollout history deploy/platform-exercise
  echo "== /health through the Service"; (kubectl -n $NS port-forward svc/platform-exercise 18080:80 >/dev/null 2>&1 &) ; sleep 3; curl -fsS localhost:18080/health; echo; pkill -f "port-forward svc/platform-exercise"
  echo "== expected version"; git rev-parse --short HEAD'
ev s2/05-pod-security.txt 'kubectl -n platform-exercise get pods -l app.kubernetes.io/name=platform-exercise -o jsonpath="{.items[0].spec.securityContext}{\"\n\"}{.items[0].spec.containers[0].securityContext}{\"\n\"}automountSAToken={.items[0].spec.automountServiceAccountToken}{\"\n\"}"'
```

**Expected:** 2/2 pods ready; the pod `imageID` digest matches the ACR
digest; `/health` reports the latest commit; security contexts show
`runAsNonRoot`, `readOnlyRootFilesystem`, `drop: [ALL]`, seccomp
`RuntimeDefault` and `automountSAToken=false`.

---

## Phase D – Negative tests: controls must block (about 20 minutes)

### D1. The scan gate fails the build on fixable HIGH/CRITICAL

Use an old, vulnerable runtime base on a throwaway branch. The PR must
fail at the image gate and push nothing.

```bash
git switch -c test/scan-gate
sed -i 's#^FROM gcr.io/distroless/static-debian12:nonroot#FROM debian:10.0#' app/Dockerfile
git commit -am "test: vulnerable base image must fail the gate" && git push -u origin test/scan-gate
gh pr create --repo "$REPO" --fill
sleep 30 && RUN=$(gh run list --repo "$REPO" --branch test/scan-gate -L 1 --json databaseId -q '.[0].databaseId')
gh run watch "$RUN" --repo "$REPO"
ev s2/10-gate-fails.txt 'gh run view '"$RUN"' --repo '"$REPO"' --json conclusion,jobs --jq ".conclusion, (.jobs[] | .name as \$j | .steps[] | select(.conclusion==\"failure\" or .conclusion==\"skipped\") | [\$j, .name, .conclusion] | @tsv)"; gh run view '"$RUN"' --repo '"$REPO"' --log-failed | grep -E "Total: |CRITICAL|HIGH" | head -20'
gh pr close test/scan-gate --repo "$REPO" --delete-branch; git switch main
```

**Expected:** run conclusion `failure` at `Image scan gate (fail on
fixable HIGH/CRITICAL)`, with a count of HIGH/CRITICAL findings. Never
merge this branch.

### D2. Pod Security rejects a root / privileged pod

```bash
ev s2/11-psa-rejects-root.txt 'kubectl -n platform-exercise run psa-test --image=busybox:1.36 --restart=Never -- sleep 5; echo "(a rejection above is the expected result)"'
```

**Expected:** `Error from server (Forbidden): … violates PodSecurity
"restricted:latest"`, listing `allowPrivilegeEscalation`, `capabilities`,
`runAsNonRoot` and `seccompProfile`.

### D3. Default-deny NetworkPolicy blocks traffic from inside the namespace

A compliant test pod tries to call the app. Its own egress (even DNS) is
denied, so the call must fail.

```bash
ev s2/12-netpol-denies.txt 'kubectl -n platform-exercise run np-test --rm -i --restart=Never --image=curlimages/curl:8.11.1 --overrides='"'"'{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":100,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"np-test","image":"curlimages/curl:8.11.1","args":["-sS","-m","5","http://platform-exercise/health"],"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}'"'"'; echo "(a curl failure above is the expected result)"'
```

**Expected:** `curl: (6) Could not resolve host` or `(28) … timed out`.
Port-forward in C4 still works because it does not go through the pod network.

### D4. A failed rollout is detected and rolled back (optional)

This repeats manually what the deploy workflow does on failure.

```bash
ev s1/33-rollback.txt '
  NS=platform-exercise; D=deploy/platform-exercise
  kubectl -n $NS set image $D app=$(terraform -chdir=infra output -raw acr_login_server)/platform-exercise@sha256:0000000000000000000000000000000000000000000000000000000000000000
  kubectl -n $NS rollout status $D --timeout=60s || { echo "== rollout failed as expected, rolling back"; kubectl -n $NS rollout undo $D; kubectl -n $NS rollout status $D --timeout=120s; }
  kubectl -n $NS get pods'
```

**Expected:** the first `rollout status` times out (image cannot be
pulled); with `maxUnavailable: 0` the old pods keep serving; after
`rollout undo` the deployment is healthy again.

---

## Phase E – Tear down and record it

```bash
ev all/90-destroy.txt 'terraform -chdir=infra destroy -auto-approve -no-color'
```

Optionally also delete the state resource group (RUN.md step 11).

## Phase F – Package the evidence

```bash
redact                                   # replace GUIDs in docs/evidence/*.txt
grep -L "exit code: 0" -r docs/evidence  # files whose command did not succeed
```

The `grep` should list **nothing**. Negative tests (D1–D4) end with a
command that succeeds; their expected failure is shown in the output itself
(the `Forbidden`, `curl` or gate error). Read each one to confirm it. Then:

1. Fill the README **Evidence** table and add the green run URL from C3.
2. Add a short "Test results" note to the README: which phases were run,
   and that the environment was destroyed afterwards on purpose (cost).
3. Rebuild the combined doc and commit:
   ```bash
   python3 scripts/build-solution.py
   git add docs && git commit -m "Add test evidence and regenerate SOLUTION.md"
   git push
   ```

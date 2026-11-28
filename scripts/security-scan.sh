#!/usr/bin/env bash
# Run the same scans as the pipeline locally and save the output as evidence
# in docs/security/. Needs: docker, trivy (>= 0.60), checkov, go.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/docs/security"
IMAGE="platform-exercise:scan"
mkdir -p "$OUT"
export TRIVY_IGNOREFILE="$ROOT/.trivyignore.yaml"

stamp() { echo "# $1 – $(date -u +%FT%TZ) – $2"; }

echo ">> Building image"
docker build -q --build-arg VERSION="$(git -C "$ROOT" rev-parse --short HEAD)" -t "$IMAGE" "$ROOT/app"
docker image inspect "$IMAGE" --format 'Image size: {{.Size}} bytes, user: {{.Config.User}}' | tee "$OUT/image-info.txt"
docker image ls "$IMAGE" >> "$OUT/image-info.txt"

echo ">> Trivy image scan (all severities)"
{ stamp "Trivy image scan" "$(trivy --version | head -1)"; trivy image --scanners vuln "$IMAGE"; } | tee "$OUT/trivy-image.txt"

echo ">> Trivy image gate (fixable HIGH/CRITICAL => non-zero)"
trivy image --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 --quiet "$IMAGE" \
  && echo "GATE: PASS" | tee -a "$OUT/trivy-image.txt"

echo ">> Trivy filesystem scan (dependencies + secrets)"
{ stamp "Trivy fs scan" "$(trivy --version | head -1)"; trivy fs --scanners vuln,secret "$ROOT"; } | tee "$OUT/trivy-fs.txt"

echo ">> govulncheck"
{ stamp "govulncheck" "v1.10.0"; (cd "$ROOT/app" && go run golang.org/x/vuln/cmd/govulncheck@v1.10.0 ./...); } | tee "$OUT/govulncheck.txt"

echo ">> Checkov (Terraform)"
{ stamp "Checkov Terraform" "$(checkov --version)"; checkov -d "$ROOT/infra" --framework terraform --compact; } | tee "$OUT/checkov-terraform.txt"

echo ">> Evidence written to docs/security/"

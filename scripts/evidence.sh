#!/usr/bin/env bash
# Evidence helpers for docs/TESTING.md. Source it, don't run it:
#
#   source scripts/evidence.sh
#   ev s1/01-go-test.txt 'cd app && go test -v ./...'
#
# `ev` runs a command from the repo root, shows the output live and saves
# it to docs/evidence/<file> with the command, a UTC timestamp and the
# exit code, so the file proves what was run and whether it passed.

EVIDENCE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

ev() {
  local file="$EVIDENCE_ROOT/docs/evidence/$1" cmd="$2" rc
  mkdir -p "$(dirname "$file")"
  {
    echo "\$ $cmd"
    echo "# run at $(date -u +%FT%TZ) on $(uname -sm)"
    echo
  } > "$file"
  (cd "$EVIDENCE_ROOT" && bash -o pipefail -c "$cmd") 2>&1 | tee -a "$file"
  rc=${PIPESTATUS[0]}
  echo -e "\n# exit code: $rc" | tee -a "$file"
  return "$rc"
}

# Replace GUIDs (subscription, tenant, object and client IDs) before the
# evidence is committed. They are not secrets, but there is no need to
# publish them.
redact() {
  find "$EVIDENCE_ROOT/docs/evidence" -type f -name '*.txt' -print0 |
    xargs -0 sed -i -E 's/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/<guid-redacted>/g'
  echo "GUIDs redacted in docs/evidence/"
}

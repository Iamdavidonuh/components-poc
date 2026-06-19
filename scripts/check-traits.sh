#!/usr/bin/env bash
#
# Validates that every trait's CUE template renders correctly, offline, with no
# cluster and no real components installed. Catches CUE-evaluation bugs (e.g.
# referencing an optional field) before they ever reach a cluster.
#
# How it works:
#   1. `helm template` resolves {{ .Values }} / {{ .Chart }} / {{ .Release }} so
#      the trait YAML becomes concrete TraitDefinitions.
#   2. Each trait is attached to a throwaway stub Deployment component (so we
#      never need the real, possibly-custom, component installed anywhere).
#   3. `vela dry-run --offline` runs KubeVela's own renderer against a fake
#      Kubernetes client and fails if the CUE doesn't evaluate.
#
# Everything runs through pinned Docker images, so it behaves identically on a
# laptop and in CI with nothing installed on the host but Docker.
set -euo pipefail

VELA_IMAGE="oamdev/vela-cli:v1.9.11"   # pin to your platform's KubeVela version
HELM_IMAGE="alpine/helm:3.14.4"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

dk()   { docker run --rm -v "$ROOT":/work -w /work "$@"; }
helm() { dk "$HELM_IMAGE" "$@"; }
vela() { dk "$VELA_IMAGE" "$@"; }

rm -rf build
mkdir -p build/defs build/defs-neg

echo "==> Rendering Helm chart (resolving template values)"
helm template testrel charts/kubevela-components \
  -f tests/values.test.yaml --namespace mesh-test \
  --output-dir build/rendered >/dev/null

cp build/rendered/kubevela-components/templates/traits/*.yaml build/defs/
cp tests/component-stub.yaml build/defs/

fail=0

echo "==> POSITIVE: every trait must render offline with its fixture app"
shopt -s nullglob
for app in tests/apps/*.app.yaml; do
  name="$(basename "$app" .app.yaml)"
  if vela dry-run --offline -d build/defs -f "$app" >"build/$name.out" 2>"build/$name.err"; then
    echo "    PASS  $name"
  else
    echo "    FAIL  $name"
    grep -iE "cannot|error|_\|_" "build/$name.err" | sed 's/^/          /' | head -4 || true
    fail=1
  fi
done

# Regression test for the bug itself: each known-bad trait must be rejected, AND
# rejected for the RIGHT reason (the optional-field-reference error). A different
# failure does not count as catching this bug.
EXPECTED_BUG_ERROR="cannot reference optional field"

echo "==> REGRESSION (the bug itself): known-bad trait must be rejected with: ${EXPECTED_BUG_ERROR}"
cp tests/negative/*.trait.yaml build/defs-neg/
cp tests/component-stub.yaml build/defs-neg/
for app in tests/negative/*.app.yaml; do
  name="$(basename "$app" .app.yaml)"
  if vela dry-run --offline -d build/defs-neg -f "$app" >/dev/null 2>"build/neg-$name.err"; then
    echo "    FAIL  $name rendered but should have errored (HARNESS BROKEN)"
    fail=1
  elif grep -qiF "$EXPECTED_BUG_ERROR" "build/neg-$name.err"; then
    reason="$(grep -oiE "cannot reference optional field: [a-zA-Z]+" "build/neg-$name.err" | head -1)"
    echo "    PASS  $name correctly rejected (${reason})"
  else
    echo "    FAIL  $name errored, but NOT with the expected bug error:"
    grep -iE "cannot|error|_\|_" "build/neg-$name.err" | sed 's/^/          /' | head -4 || true
    fail=1
  fi
done

echo
if [ "$fail" -ne 0 ]; then
  echo "==> TRAIT CHECKS FAILED"
  exit 1
fi
echo "==> ALL TRAIT CHECKS PASSED"

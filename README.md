# KubeVela trait CUE checks (POC)

Validates the CUE templating inside every `TraitDefinition` **before it reaches a
cluster**, in CI, with no cluster and no real components installed.

It catches the class of bug where a trait's CUE evaluates incorrectly, for
example referencing an **optional field** (`foo?: ...`) directly, which CUE
rejects with `cannot reference optional field`. That kind of bug renders fine in
unit-by-hand testing (because the happy path supplies the field) and only blows
up when a real request omits it.

## Why this works without a cluster or custom components

- `vela dry-run --offline` runs KubeVela's **own** CUE renderer against a fake
  Kubernetes client. No cluster.
- Each trait is attached to a tiny throwaway **stub** Deployment component
  (`tests/component-stub.yaml`). A trait only needs *some* workload to attach to,
  so you never install the real (possibly custom) component. One stub covers
  every trait.
- `helm template` first resolves `{{ .Values }}` / `{{ .Chart }}` / `{{ .Release }}`
  so the trait YAML becomes a concrete `TraitDefinition`.

## Layout

```
charts/kubevela-components/
  Chart.yaml
  values.yaml
  templates/traits/
    auth-policy.yaml        # example trait (correct optional-list pattern)
    header-rewrite.yaml     # example trait
tests/
  values.test.yaml          # values used to render the chart in CI
  component-stub.yaml        # throwaway workload traits attach to
  apps/
    auth-policy.app.yaml     # fixture: required params set, optionals OMITTED
    header-rewrite.app.yaml  # fixture: all defaults
  negative/
    auth-policy-broken.trait.yaml  # known-bad trait, MUST be rejected
    auth-policy-broken.app.yaml
scripts/check-traits.sh      # the check (helm template -> offline dry-run each)
.github/workflows/trait-checks.yml
```

## Run it

```bash
bash scripts/check-traits.sh
```

Requires only Docker. It pulls pinned `alpine/helm` and `oamdev/vela-cli` images,
so it behaves identically locally and in GitHub Actions.

Expected output: every trait `PASS`, the known-bad trait `correctly rejected`,
overall `ALL TRAIT CHECKS PASSED`.

## Adding a trait

1. Drop the `TraitDefinition` in `charts/kubevela-components/templates/traits/`.
2. Add a fixture `tests/apps/<trait>.app.yaml` that attaches it to `type: stub`.
   Set the **required** params and **omit every optional one**: the minimal row
   is what catches optional-field bugs.
3. (Optional, recommended for tricky traits) add a second fixture that populates
   every optional field and list, to exercise the `for`/`if` branches.

## Fixture strategy

For each trait, the high-value row is the **minimal** one: only required params,
all optionals omitted. That is the path nobody tests by hand and the one that
triggers `cannot reference optional field`. A **maximal** row (everything set)
additionally exercises every comprehension and conditional branch.

## What it does and does not catch

- Catches: CUE evaluation errors. Optional-field references, type mismatches,
  bad comprehensions, missing required template references, malformed output.
- Does not catch: pure parameter **schema validation** issues (offline mode skips
  validation) or runtime/config problems that only appear once resources are
  provisioned. Those are a separate, later tier (in-cluster dry-run).

## Pin the version

`scripts/check-traits.sh` pins `oamdev/vela-cli:v1.9.11`. Change it to match the
KubeVela version your platform runs, since the bundled CUE version determines
exact rendering behavior. Avoid the `:latest` tag (it was a broken build during
this POC: empty output, exit 1).

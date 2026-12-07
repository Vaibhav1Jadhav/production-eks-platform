# Milestone #27 Security & Evidence Validation Report

This report records the reproducible audit and validation evidence for **Milestone #27: Immutable Artifact Promotion Across Environments** (`Build Once, Identify Immutably, Verify, Promote, Deploy`).

It adheres strictly to the repository's four-layer evidence taxonomy:
- **STATICALLY VALIDATED:** Deterministic syntax, policy, workflow, overlay, and isolated sandbox unit tests executed locally.
- **DESIGNED:** Architectural models, runtime cluster interactions, and failure-mode behaviors not executed against live infrastructure.
- **OBSERVED:** Live runtime execution against GHCR, Docker, or a Kubernetes/Argo CD cluster (`0` observed locally).
- **SKIPPED:** Checks requiring unavailable external binaries or live cloud/registry/cluster access.

---

## 1. Audit Environment & Verified Pinning Baseline

| Parameter | Value |
| :--- | :--- |
| **Feature Branch** | `feat/27-immutable-artifact-promotion` |
| **Base Commit (`main`)** | `cb194a9903d7c61274ffef351adde61c948f47f4` (`cb194a9`) |
| **Verified Base Image Digest** | `python:3.11-slim-bookworm@sha256:ef56ae98435cc40d8a27020b0b32a9941515acd5840f0fba34858bb34dd362d1` *(cross-checked via `docker-library/repo-info` and `registry-1.docker.io`)* |
| **Third-Party Actions Pinned** | 12 actions across `.github/workflows/*.yml`, each verified via `git ls-remote --tags` + HTTP 200 on `action.yml`/`action.yaml` |
| **Local Tooling Available** | `git`, `python` 3.11, Git Bash (`GNU bash`) |
| **Unavailable Local Tooling** | `docker`, `kubectl`, `kustomize`, `hadolint`, `trivy`, `syft`, `cosign`, `actionlint`, `gh`, `crane`, `PyYAML` |

---

## 2. Test Matrix Across Four Evidence Layers

| Check | Tool / Source | Command / Mechanism | Result | Evidence Classification |
| :--- | :--- | :--- | :--- | :--- |
| **Git Diff Whitespace Hygiene** | Git | `git diff --check` | **PASS** (0 errors) | **STATICALLY VALIDATED** |
| **Shell Script Syntax** | GNU bash | `bash -n scripts/{validate,promote-digest,verify-artifact-identity}.sh` | **PASS** (3/3 scripts) | **STATICALLY VALIDATED** |
| **Credential & Secret Scan** | Python 3.11 | `bash scripts/validate.sh` (Check 2) | **PASS** (0 findings) | **STATICALLY VALIDATED** |
| **YAML Structural Syntax** | Python 3.11 | `bash scripts/validate.sh` (Check 3) | **PASS** (44 YAML files valid) | **STATICALLY VALIDATED** |
| **Dockerfile & Workflow Supply-Chain Audit** | Python 3.11 | `bash scripts/validate.sh` (Check 18) | **PASS** (digest pin, SHA pins, permissions, injection guard) | **STATICALLY VALIDATED** |
| **Overlays, `PreSync` Guard & Argo CD Policy** | Python 3.11 | `bash scripts/validate.sh` (Check 19) | **PASS** (4 overlays, PDB math, `prod` manual sync) | **STATICALLY VALIDATED** |
| **Promotion & Rollback Functional Tests** | Bash + Git sandbox | `bash scripts/validate.sh` (Check 20) | **PASS** (lineage, sentinel block, history rollback) | **STATICALLY VALIDATED** |
| **Milestones #21–#26 Regression Checks** | Python 3.11 | `bash scripts/validate.sh` (Checks 4, 5, 8, 10, 12, 14, 15) | **PASS** (all prior invariants intact) | **STATICALLY VALIDATED** |
| **Hadolint Dockerfile Lint** | `hadolint` | `hadolint examples/sample-api/Dockerfile` | **SKIP** (`hadolint` not installed locally; runs in CI) | **SKIPPED** |
| **Workflow Binary Lint** | `actionlint` | `actionlint` | **SKIP** (`actionlint` not installed locally) | **SKIPPED** |
| **Kustomize Render (`workloads` & `environments`)** | `kustomize` / `kubectl` | `kustomize build kubernetes/environments/<env>` | **SKIP** (`kustomize` & `kubectl` not installed) | **SKIPPED** |
| **Kubectl Client Dry-Run** | `kubectl` | `kubectl apply --dry-run=client -k ...` | **SKIP** (`kubectl` not installed) | **SKIPPED** |
| **Docker Build, Trivy, Syft SBOM, GHCR & OIDC Attestation** | `docker` + GHCR | `build-and-publish.yml` | **SKIP** (`docker` CLI & live GHCR scoped to GitHub Actions) | **SKIPPED** |
| **Live Argo CD Sync & Pod `imageID` Verification** | Argo CD + `kubectl` | `verify-artifact-identity.sh --check-cluster` | **SKIP** (no live Argo CD/EKS cluster reachable) | **SKIPPED** |
| **Remaining #22–#26 Optional Runtime Checks** | `kubectl` / `curl` | `validate.sh` Checks 9, 11, 13, 16, 17 | **SKIP** (no live cluster or OpenBao endpoint) | **SKIPPED** |
| **Multi-Arch OCI Index vs. `imageID` Semantics** | Architecture / Script | OCI index -> platform manifest -> `config.digest` separation | **DESIGN-ASSERTION** | **DESIGNED** |
| **GitHub Protected Env vs. Argo CD Manual Sync** | Architecture / Policy | Dual-boundary production approval model | **DESIGN-ASSERTION** | **DESIGNED** |
| **Admission Enforcement (`Kyverno` / `ValidatingAdmissionPolicy`)** | Hardening Scope | Documented production hardening requirement (not implemented in cluster) | **DESIGN-ASSERTION** | **DESIGNED** |

---

## 3. Summary Totals (`scripts/validate.sh`)

- **Executed Checks Passed (`STATICALLY VALIDATED`):** **67**
- **Executed Checks Failed:** **0**
- **Skipped Checks (`SKIPPED`):** **11** (external binaries `hadolint`, `actionlint`, `docker`, `kustomize`, `kubectl`, and live cluster/registry/OpenBao endpoints)
- **Observed Live Runtime Tests (`OBSERVED`):** **0**
- **Documented Architecture Models (`DESIGNED`):** **3** matrix design groups (explicitly excluded from passed test counts)

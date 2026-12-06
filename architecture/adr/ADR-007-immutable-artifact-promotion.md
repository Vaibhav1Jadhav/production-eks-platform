# ADR-007: Immutable Artifact Promotion Across Environments

## Status

Accepted

---

## Context

In Milestones #21–#26, we hardened workload runtime behavior (health probes, `PodDisruptionBudget`, multi-AZ topology spread, `StatefulSet` identity, native Secret trust boundaries, and External Secrets Operator lifecycle management). However, even a well-configured Kubernetes workload fails reliability and auditability expectations if the delivery pipeline cannot guarantee **what code actually runs in production**.

A pervasive delivery anti-pattern occurs when teams build images separately per environment or deploy mutable tags (`:latest`, `:dev`, `:staging`, `:v1.0.0`):

1. **Tag Mutability:** A tag is a mutable registry pointer. Re-pushing `:v1.0.0` or `:staging` silently overwrites the underlying manifest bytes after QA or staging validation passed.
2. **Environment-Specific Rebuilds:** Rebuilding from Git in a production pipeline introduces dependency drift, non-deterministic compiler/OS package changes, and unverified binaries that never ran in staging.
3. **Configuration Baking:** Embedding environment-specific values (`ENVIRONMENT`, API URLs, log levels) into `Dockerfile` layers forces rebuilds across environments and breaks artifact immutability.
4. **Conflation of Desired State, Registry State, and Runtime Identity:** Merging a Git promotion commit does not mean the environment passed validation, and Argo CD reporting `Synced` does not mean Pods are healthy or running the intended digest.

This establishes the foundational Milestone #27 invariants:

$$
\text{Version Tag} \ne \text{Immutable Artifact Identity}
$$

$$
\text{Overlay Update (Git)} \ne \text{Environment Validated} \ne \text{Argo CD Synced} \ne \text{Application Healthy}
$$

---

## Decision

We adopt a **Build Once, Verify Identity, Promote by Digest, Deploy via GitOps** architecture across four separated environments (`dev` → `qa` → `staging` → `prod`).

### 1. Multi-Stage, Digest-Pinned Container Build (`examples/sample-api/Dockerfile`)
- Base images in both `builder` and `runtime` stages are pinned to the verified multi-architecture OCI image index digest:
  `python:3.11-slim-bookworm@sha256:ef56ae98435cc40d8a27020b0b32a9941515acd5840f0fba34858bb34dd362d1`
- The `builder` stage validates syntax (`py_compile`) and executes `app.py --test-mode` before copying only `/app/app.py` into the runtime stage.
- The `runtime` stage executes as non-root `10001:10001`, sets `PYTHONDONTWRITEBYTECODE=1` for `readOnlyRootFilesystem: true` compatibility, exposes an internal stdlib `HEALTHCHECK`, embeds OCI revision/source/date labels, and bakes **zero environment-specific configuration** (`ENVIRONMENT` and `LOG_LEVEL` are injected externally via per-environment `ConfigMap`s).

### 2. Primary Registry (GHCR) & Authentication Separation
- **Primary CI Registry:** GitHub Container Registry (`ghcr.io/vaibhav1jadhav/sample-api`).
- **CI Publishing Auth (`GITHUB_TOKEN`):** `.github/workflows/build-and-publish.yml` authenticates using the short-lived job `GITHUB_TOKEN` scoped strictly to `packages: write` on the `build-scan-publish` job only.
- **OIDC Authentication (Distinct from `GITHUB_TOKEN`):** Provenance (`actions/attest-build-provenance`) and SBOM (`actions/attest-sbom`) attestations mint short-lived GitHub OIDC tokens (`id-token: write`) to bind Sigstore/Fulcio identity claims (`repository`, `workflow_ref`, `sha`) to the published digest.
- **Kubernetes Image Pull Models:**
  - *Public GHCR Packages:* Anonymous OCI pull without `imagePullSecrets` (subject to GHCR anonymous pull rate limits).
  - *Private GHCR Packages:* Out-of-band `kubernetes.io/dockerconfigjson` Secret (`imagePullSecrets`) populated via a read-only `read:packages` GitHub App or fine-grained PAT synced through Milestone #26 External Secrets Operator (`ExternalSecret`). Credentials are **never** committed to Git.
- **Enterprise AWS Alternative (Documented Only):** Amazon ECR with `image_tag_mutability = "IMMUTABLE"`, GitHub OIDC (`sts:AssumeRoleWithWebIdentity`), and EKS node IAM / kubelet credential provider (eliminating `imagePullSecrets`).

### 3. Supply-Chain Controls & SHA-Pinned Workflows (`.github/workflows/`)
- All 12 third-party GitHub Actions across `ci-validate.yml`, `build-and-publish.yml`, and `promote-artifact.yml` are pinned to verified 40-character commit SHAs (mitigating mutable action tag-poisoning attacks).
- **Untrusted PR Isolation (`ci-validate.yml`):** Runs on `pull_request` with `contents: read` only (zero package, OIDC, or write permissions).
- **Single-Build Pipeline (`build-and-publish.yml`):** Runs on `push` to `main` / `workflow_dispatch` (never on `pull_request`), publishes once with `sha-<commit>` traceability tag (no `:latest`), captures the registry-returned `sha256:...` digest, scans the published digest with Trivy (`CRITICAL,HIGH`), generates an SPDX-JSON SBOM via Syft, uploads the SBOM artifact, and generates OIDC build provenance and SBOM attestations.

### 4. Gated No-Rebuild Promotion & Branch Strategy
- **Gated Progression:** `Build → Verify → Dev → QA → Staging → Production`.
- **No Rebuilding:** `promote-artifact.yml` + `scripts/promote-digest.sh` update **only** `images[].digest` inside `kubernetes/environments/<env>/kustomization.yaml`.
- **Sequential Lineage & Verified Rollback:** Promoting to `qa`, `staging`, or `prod` requires the exact same digest to already exist in the immediate upstream environment. Rollbacks (`--mode rollback`) verify the target digest appeared in `git log` history for that environment's `kustomization.yaml`.
- **Concurrency Serialization:** `concurrency: { group: "promote-${{ inputs.target_environment }}", cancel-in-progress: false }` prevents overlapping promotions to the same environment from racing without cancelling an active commit/PR.
- **Promotion PR Auth & `GITHUB_TOKEN` Limitation:** Commits/PRs created with `secrets.GITHUB_TOKEN` do not trigger downstream `on: pull_request` workflows. Therefore:
  - When `vars.PROMOTION_APP_ID` is configured, `promote-artifact.yml` uses `actions/create-github-app-token` (narrowly scoped to `contents: write`, `pull-requests: write` on this repo only) so generated `promote/*` PRs trigger `ci-validate.yml` required status checks under branch protection.
  - When no GitHub App is configured, it deterministically falls back to `GITHUB_TOKEN` paired with **mandatory inline validation** (`scripts/validate.sh` + `scripts/verify-artifact-identity.sh`) inside `promote-artifact.yml`.

### 5. Separated Kustomize Overlays, Bootstrap Safety & Argo CD Controls
- **Preserved Base:** `kubernetes/workloads/sample-api/` remains untouched, preserving all Milestones #21–#23 invariants (`namespace: sample-workloads`, `replicas: 3`, `minAvailable: 2`, `maxSkew: 1`).
- **Environment Overlays (`kubernetes/environments/{dev,qa,staging,prod}/`):** Configure environment-specific namespaces (`sample-workloads-{dev,qa,staging,prod}`), externalized `ConfigMap`s, replica counts, PDB math (`replicas > minAvailable`), and `images[].digest`.
- **All-Zero Bootstrap Sentinel & `PreSync` Guard:** Overlays initialize with `sha256:0000...0000` (`BOOTSTRAP_SENTINEL: NON-DEPLOYABLE`). `scripts/promote-digest.sh`, `scripts/verify-artifact-identity.sh`, CI workflows, and a shared Argo CD `PreSync` hook `Job` (`kubernetes/environments/_shared/bootstrap-guard/bootstrap-guard-job.yaml`, wired via Kustomize `replacements:` after `ImageTagTransformer`) all block deploying the sentinel or any mutable tag.
- **Dual Production Approval Boundary:**
  1. **GitHub Protected Environment (`prod`) + Branch Protection:** Managed by GitHub repository administrators; gates creating and merging the `prod` promotion PR into `main`.
  2. **Argo CD Manual Sync (`gitops/argocd/application-prod.yaml`) + `argocd-rbac-cm`:** Managed by platform/Argo CD administrators; `prod` omits `syncPolicy.automated`, requiring explicit operator authorization to sync merged `main` state onto the production cluster.

### 6. Multi-Layer Artifact Identity Verification (`scripts/verify-artifact-identity.sh`)
Container runtimes and registries distinguish four distinct digest concepts that must not be conflated:
1. **OCI Image Index Digest:** Multi-platform index (`application/vnd.oci.image.index.v1+json`) referenced in `kustomization.yaml` and `Deployment.spec.containers[].image`.
2. **Platform Manifest Digest:** Architecture-specific manifest (`linux/amd64` or `linux/arm64`) inside the index (`annotations["vnd.docker.reference.type"] != "attestation-manifest"`). Containerd/CRI commonly records `<repo>@sha256:<platform_manifest_or_index_digest>` in `status.containerStatuses[].imageID`.
3. **OCI Config Digest:** The `config.digest` inside a platform manifest (`docker://sha256:<config_digest>` in Docker/cri-dockerd `imageID` outputs). Never directly equal to the OCI index or manifest digest.
4. **Runtime `imageID`:** Verified against `ALLOWED_MANIFEST_DIGESTS` (for repo-digest formats matching `IMAGE_REPO`) or `ALLOWED_CONFIG_DIGESTS` (strictly for `docker://` config-digest formats after `--check-registry` resolution).

---

## Alternatives Considered

| Alternative | Technical Evaluation | Verdict |
| :--- | :--- | :--- |
| **1. Mutable Tags (`:dev`, `:staging`, `:prod`, `:v1.0.0`)** | Simple to read, but registry pointers can be overwritten after testing, destroying cryptographic equivalence between environments. | **Rejected** |
| **2. Rebuild Per Environment in CI** | Eliminates digest tracking, but produces distinct image bytes across environments and exposes production to build-time dependency drift. | **Rejected** |
| **3. Amazon ECR as Primary Registry** | Provides server-side `IMMUTABLE` tag enforcement and native EKS node IAM pulls; requires pre-provisioned AWS ECR/OIDC infrastructure not present in this GitHub-native repo. | **Documented Enterprise Alternative** |
| **4. Flux CD vs. Argo CD** | Flux offers headless GitOps controllers; Argo CD provides explicit `AppProject` resource whitelists, `PreSync` hooks, and distinct `SyncStatus` vs. `HealthStatus` semantics for `prod` manual sync. | **Argo CD Selected** |
| **5. Commit Secrets / `.dockerconfigjson` for GHCR Pulls** | Violates Milestone #25/#26 security boundaries and leaks registry tokens into Git history. | **Rejected** |

---

## Trade-offs & Consequences

### What We Gain
1. **Cryptographic Environment Equivalence:** Dev, QA, Staging, and Production run the exact same content-addressable OCI artifact.
2. **Complete Audit Trail:** Every promotion and rollback maps Git commit SHA → GHCR digest → Sigstore provenance + SBOM attestation → promotion PR → Argo CD sync.
3. **Blast-Radius Separation:** Unprivileged PRs cannot access registry/OIDC tokens; `prod` requires independent GitHub Environment approval plus Argo CD manual sync authorization.

### What We Incur
1. **Human Readability Friction:** SHA-256 digests are opaque without OCI metadata labels, commit trailers, and `scripts/verify-artifact-identity.sh`.
2. **Registry Retention Coupling:** Deleting unreferenced digests from GHCR breaks rollback to historical production artifacts unless retention policies preserve active + *N* prior production digests.
3. **Argo CD `PreSync` Scope Boundary:** `argocd.argoproj.io/hook: PreSync` protects **Argo CD-managed syncs only**; it does **not** prevent a privileged user from running `kubectl apply -k` directly against the cluster.
4. **Cluster Admission Hardening Requirement:** Enforcing `@sha256:` image references and blocking the all-zero sentinel against direct `kubectl` mutations requires a cluster-side admission controller (**Kyverno** or Kubernetes **`ValidatingAdmissionPolicy`**), which is documented here as a **production hardening requirement** rather than an implemented cluster component.

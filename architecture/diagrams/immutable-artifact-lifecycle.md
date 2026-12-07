# Immutable Artifact Promotion & Lifecycle Architecture

A container image passing validation in development and staging does not guarantee production runs the same artifact if environments reference mutable tags or trigger separate builds.

$$
\text{Build Once} \longrightarrow \text{Identify by Digest} \longrightarrow \text{Verify} \longrightarrow \text{Promote} \longrightarrow \text{Deploy via GitOps}
$$

---

## 1. End-to-End Delivery Lifecycle (`Build → Verify → Dev → QA → Staging → Prod`)

```mermaid
flowchart TD
    subgraph BUILD_STAGE["1. Build Once (GitHub Actions: build-and-publish.yml)"]
        Commit["Developer Merge to main\n(examples/sample-api/**)"]
        UnitTest["Unit & Probe Self-Test\n(app.py --test-mode + validate.sh + Hadolint)"]
        MultiStage["Multi-Stage OCI Build\nPinned base @sha256:ef56ae98...\nZero env config baked in"]
        PushGHCR["Push to GHCR via GITHUB_TOKEN\n(packages: write)\nCapture Index Digest sha256:..."]

        Commit --> UnitTest --> MultiStage --> PushGHCR
    end

    subgraph VERIFY_STAGE["2. Supply-Chain Verification"]
        Trivy["Trivy Vulnerability Scan\non @sha256:<digest>"]
        Syft["Syft SPDX-JSON SBOM\n+ Upload Artifact"]
        Attest["GitHub OIDC (id-token: write)\nProvenance & SBOM Attestations"]

        PushGHCR --> Trivy --> Syft --> Attest
    end

    subgraph PROMOTE_STAGE["3. Gated Promotion (promote-artifact.yml — ZERO Rebuilds)"]
        Dev["Dev Overlay\n(sample-workloads-dev)\nArgo CD Auto-Sync\nConfigMap: dev"]
        QA["QA Overlay\n(sample-workloads-qa)\nArgo CD Auto-Sync\nConfigMap: qa"]
        Staging["Staging Overlay\n(sample-workloads-staging)\nArgo CD Auto-Sync\nConfigMap: staging"]
        GHGate{{"Control Boundary 1:\nGitHub Protected Environment (prod)\n+ Branch Protection Merge"}}
        Prod["Prod Overlay\n(sample-workloads-prod)\nConfigMap: prod"]

        Attest -->|"Promote + Verify"| Dev
        Dev -->|"Dev Healthy + imageID Verified"| QA
        QA -->|"QA Suite Passed + imageID Verified"| Staging
        Staging -->|"Staging Sign-off"| GHGate
        GHGate -->|"Approved Promotion PR Merged"| Prod
    end

    subgraph DEPLOY_STAGE["4. Production GitOps Boundary (Argo CD)"]
        ArgoGate{{"Control Boundary 2:\nArgo CD Manual Sync\n(argocd-rbac-cm)"}}
        PreSync["PreSync Hook:\nartifact-bootstrap-guard\n(Blocks 0000...0000 & mutable tags)"]
        ProdDeploy["Production Cluster Rollout\nsample-api@sha256:<digest>"]
        RuntimeCheck["Observed Runtime Verification\nverify-artifact-identity.sh\n(spec.image + status.imageID + /ready)"]

        Prod --> ArgoGate --> PreSync --> ProdDeploy --> RuntimeCheck
    end
```

---

## 2. CI/CD Supply-Chain & Promotion PR Sequence

```mermaid
sequenceDiagram
    autonumber
    actor Dev as Developer
    participant GH as GitHub (main)
    participant BP as build-and-publish.yml
    participant GHCR as GHCR Registry
    participant OIDC as GitHub OIDC / Sigstore
    participant PR as promote-artifact.yml
    actor Approver as Prod Reviewer
    participant Argo as Argo CD

    Dev->>GH: Merge code change to main
    GH->>BP: Trigger single build (contents: read)
    BP->>BP: Run validate.sh, app.py --test-mode, Hadolint
    BP->>GHCR: Login via GITHUB_TOKEN (packages: write) & Push OCI index
    GHCR-->>BP: Return immutable sha256:<index_digest>
    BP->>GHCR: Scan @sha256:<index_digest> (Trivy) & generate SBOM (Syft)
    BP->>OIDC: Mint OIDC JWT (id-token: write) & sign Provenance + SBOM attestations

    Note over PR: Promotion updates Git digest only — NEVER rebuilds image
    Dev->>PR: Dispatch promote-artifact.yml (env=prod, digest, source_commit)
    PR->>Approver: Wait for GitHub Protected Environment (prod) approval
    Approver-->>PR: Approve production environment gate
    PR->>GHCR: Verify attestation (gh attestation verify) & OCI index
    PR->>PR: Run scripts/promote-digest.sh + inline scripts/validate.sh
    PR->>GH: Open PR on promote/prod-<digest> (App Token or GITHUB_TOKEN)
    Approver->>GH: Merge PR to main (Desired state updated)
    Note over Argo: GitHub PR merge != live deployment
    Approver->>Argo: Manual argocd app sync sample-api-prod (RBAC gated)
    Argo->>Argo: Execute PreSync artifact-bootstrap-guard Job
    Argo->>GHCR: Pull exact @sha256:<index_digest> into sample-workloads-prod
```

---

## 3. OCI Multi-Platform Digest vs. Runtime `imageID` Boundary

Understanding why naive string equality fails on multi-platform OCI images is critical for runtime identity verification (`scripts/verify-artifact-identity.sh`):

```text
Registry OCI Image Index (application/vnd.oci.image.index.v1+json)
  Digest: sha256:INDEX_DIGEST  <── Pinned in Kustomize & Pod spec.containers[].image
    ├── Platform Manifest (linux/amd64) -> Digest: sha256:AMD64_MANIFEST
    │     └── config.digest: sha256:AMD64_CONFIG (used by docker:// imageIDs)
    ├── Platform Manifest (linux/arm64) -> Digest: sha256:ARM64_MANIFEST
    │     └── config.digest: sha256:ARM64_CONFIG
    └── (Excluded) Attestation Descriptor (unknown/unknown, vnd.docker.reference.type=attestation-manifest)

Containerd / CRI Runtime on EKS Node:
  Pod status.containerStatuses[].imageID = "ghcr.io/.../sample-api@sha256:AMD64_MANIFEST" (or INDEX_DIGEST)
```

- **Never treat all digests as interchangeable:** `verify-artifact-identity.sh` resolves `ALLOWED_MANIFEST_DIGESTS` (`INDEX_DIGEST` + runnable platform manifests) separately from `ALLOWED_CONFIG_DIGESTS` (`config.digest`), and validates the exact repository prefix in `imageID`.

---

## 4. Trust Boundaries & Hardening Scope

| Boundary | Implemented Control | Explicit Limitation / Hardening Scope |
| :--- | :--- | :--- |
| **Untrusted PRs** | `ci-validate.yml` (`contents: read` only) | Cannot mint OIDC tokens or push to GHCR. |
| **Promotion Auth** | GitHub App token (`PROMOTION_APP_ID`) triggers `ci-validate.yml`; `GITHUB_TOKEN` fallback runs complete inline validation | `GITHUB_TOKEN`-created PRs do not trigger `on: pull_request` workflows automatically. |
| **Bootstrap Guard** | Argo CD `PreSync` hook (`artifact-bootstrap-guard`) + `promote-digest.sh` reject `sha256:0000...0000` | Protects Argo CD syncs only; does **not** block direct `kubectl apply -k`. |
| **Admission Enforcement** | Documented target architecture | Cluster-side **Kyverno** or **`ValidatingAdmissionPolicy`** enforcing `@sha256:` and rejecting sentinel digests is a **production hardening requirement, not an implemented cluster feature**. |
| **Live Verification** | Local static/sandbox validation (`scripts/validate.sh`) | Docker build, Kustomize render, Trivy/Syft, GHCR attestations, and Argo CD/EKS runtime checks remain **SKIPPED** offline. |

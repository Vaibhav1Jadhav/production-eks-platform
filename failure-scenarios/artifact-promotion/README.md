# Artifact Promotion Failure Scenarios & Validation Evidence

Promoting a mutable tag—or merging an overlay update—does not guarantee that production executes the exact verified artifact from staging.

```text
Version Tag ≠ Immutable Artifact Identity
Git Overlay Updated ≠ Environment Validated ≠ Argo CD Synced ≠ Application Healthy
```

---

## Scenario Index (16 Designed Scenarios)

| Document | Scenarios Covered | Evidence Status |
| :--- | :--- | :--- |
| **[Registry & Identity Failures](registry-and-identity-failures.md)** | #1 Tag overwritten after staging • #2 Prod deploys different image • #3 Digest purged from registry • #4 Private GHCR `imagePullSecrets` failure | **DESIGNED / STATICALLY VALIDATED** *(static policy checks only)* |
| **[CI & Supply-Chain Failures](ci-supply-chain-failures.md)** | #5 Trivy vulnerability scan fails • #6 Syft SBOM generation fails • #7 Provenance attestation verification fails | **DESIGNED / STATICALLY VALIDATED** *(workflow gates verified statically)* |
| **[Promotion & Governance Failures](promotion-and-governance-failures.md)** | #8 Wrong commit promoted • #9 Unexpected environment config drift • #10 Prod approval bypassed • #11 Concurrent overlapping promotions • #12 Partial multi-env promotion | **DESIGNED / STATICALLY VALIDATED** *(lineage & concurrency tested in sandbox)* |
| **[GitOps Deployment & Rollback Failures](gitops-deployment-and-rollback-failures.md)** | #13 GitOps reconciliation fails • #14 Synced but app unhealthy • #15 Unauthorized manual deployment (`kubectl`) • #16 Rollback targets unavailable/unapproved digest | **DESIGNED / STATICALLY VALIDATED** *(rollback history & PreSync guard checked)* |
| **[Validation Evidence Report](validation.md)** | Complete Milestone #27 test matrix across `STATICALLY VALIDATED`, `DESIGNED`, `OBSERVED`, and `SKIPPED` | **STATICALLY VALIDATED / AUDITED** |

---

## Evidence Classification Reference

- **DESIGNED:** Expected failure and recovery mechanics derived from OCI registry semantics, GitHub Actions trust boundaries, Kustomize overlay ordering, and Argo CD controller behavior.
- **STATICALLY VALIDATED:** Local shell/Python checks, workflow SHA pinning, overlay invariants, and isolated sandbox promotion/rollback tests executed by `scripts/validate.sh`.
- **OBSERVED:** Live runtime behavior executed against GHCR, Docker, or a Kubernetes/Argo CD cluster (`0` observed locally).
- **SKIPPED:** Checks requiring unavailable external binaries (`docker`, `kustomize`, `kubectl`, `hadolint`, `trivy`, `syft`) or live cloud/cluster infrastructure.

# Multi-Environment Kustomize Overlays (`sample-api`)

Each directory under `kubernetes/environments/` overlays [`../../workloads/sample-api`](../workloads/sample-api/) without modifying the preserved base workload invariants (#21–#23).

## Environment Matrix

| Environment | Namespace | Replicas | PDB `minAvailable` | Sync Model |
| :--- | :--- | :---: | :---: | :--- |
| **dev** | `sample-workloads-dev` | `1` | `0` | Automated (Argo CD) |
| **qa** | `sample-workloads-qa` | `2` | `1` | Automated (Argo CD) |
| **staging** | `sample-workloads-staging` | `3` | `2` (base) | Automated (Argo CD) |
| **prod** | `sample-workloads-prod` | `3` | `2` (base) | Manual Sync + GitHub Env Gate |

## Key Invariants

1. **Immutable Digest References:** Overlays specify `images[].digest: sha256:...` and never mutable `newTag` overrides.
2. **All-Zero Bootstrap Sentinel Safety:** Initial `kustomization.yaml` files contain `sha256:0000...0000` (`BOOTSTRAP_SENTINEL: NON-DEPLOYABLE`). The shared Argo CD `PreSync` hook (`../_shared/bootstrap-guard/bootstrap-guard-job.yaml`) blocks cluster deployment until a real CI-published digest is promoted.
3. **Externalized Configuration:** Environment-specific variables (`ENVIRONMENT`, `LOG_LEVEL`) live in `configmap.yaml`, never inside container image layers.
4. **Private vs. Public GHCR Pulls:** Public GHCR packages pull anonymously. Private GHCR packages require an out-of-band `docker-registry` `imagePullSecrets` entry (e.g., synced via External Secrets Operator from a `read:packages`-scoped token) and must never be committed to Git.

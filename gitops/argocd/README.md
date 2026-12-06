# Argo CD GitOps Configuration (`sample-api`)

This directory defines the single GitOps controller model for promoting immutable `sample-api` image digests across `dev`, `qa`, `staging`, and `prod`.

## Manifests

- [`project-sample-api.yaml`](project-sample-api.yaml): `AppProject` restricting source repository, target namespaces (`sample-workloads-{dev,qa,staging,prod}`), and permitted Kubernetes resource kinds.
- [`application-dev.yaml`](application-dev.yaml): Automated sync (`prune: true`, `selfHeal: true`) tracking `kubernetes/environments/dev`.
- [`application-qa.yaml`](application-qa.yaml): Automated sync (`prune: true`, `selfHeal: true`) tracking `kubernetes/environments/qa`.
- [`application-staging.yaml`](application-staging.yaml): Automated sync (`prune: true`, `selfHeal: true`) tracking `kubernetes/environments/staging`.
- [`application-prod.yaml`](application-prod.yaml): **Manual sync only** (omits `syncPolicy.automated`) tracking `kubernetes/environments/prod`.

## Control Boundaries & Policies

### 1. GitHub Approvals vs. Argo CD Production Sync Authorization
- **GitHub Protected Environment (`prod`) + Branch Protection:** Managed by GitHub repository administrators. Controls whether a digest promotion PR can be created and merged into `main`.
- **Argo CD Manual Sync + `argocd-rbac-cm`:** Managed by Kubernetes platform administrators. Controls who can run `argocd app sync sample-api-prod` to apply merged `main` state onto the live production cluster:
  ```csv
  # Illustrative argocd-rbac-cm policy separating non-prod from prod sync rights
  p, role:release-operator, applications, get, sample-api/*, allow
  p, role:release-operator, applications, sync, sample-api/sample-api-prod, allow
  ```

### 2. Automated Sync, Pruning & Self-Healing
- **Non-Production (`dev`, `qa`, `staging`):** `prune: true` removes orphaned objects deleted from Git; `selfHeal: true` reverts manual `kubectl` cluster drift back to the Git-pinned digest.
- **Production (`prod`):** Manual drift appears as `OutOfSync` without silent overwrite, allowing operators to investigate before syncing.

### 3. Bootstrap Safety (`PreSync` Guard)
Overlays initialize with the non-deployable sentinel `sha256:0000...0000`. The `PreSync` hook `artifact-bootstrap-guard` blocks Argo CD sync in all environments until a real CI-published digest is promoted.

### 4. Sync Status ≠ Application Health
- `Synced`: Cluster manifests match Git desired state.
- `Healthy`: Pods pulled the digest, passed `/startup` and `/ready` probes, and joined `EndpointSlices`.

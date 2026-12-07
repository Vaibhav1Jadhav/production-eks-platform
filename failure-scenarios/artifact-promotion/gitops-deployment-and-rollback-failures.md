# GitOps Deployment & Rollback Failure Scenarios (#13–#16)

> [!NOTE]
> **Evidence Status: DESIGNED / STATICALLY VALIDATED**
> Argo CD sync policies, `PreSync` bootstrap guard configuration, and rollback Git-history verification are checked statically in `scripts/validate.sh` Checks 19–20. Live Argo CD reconciliation and Kubernetes pod runtime checks are **SKIPPED** offline.

---

## Scenario 13: GitOps Reconciliation Fails (Argo CD Render / Guard / RBAC Error)

- **Initial Condition:** A promotion commit merges to `main`, or Argo CD attempts to sync `sample-api-<env>` while `BOOTSTRAP_SENTINEL` (`sha256:0000...0000`) is still present.
- **Symptoms:** Argo CD reports `SyncStatus: OutOfSync` or `OperationState: Failed`, with `PreSync` hook `artifact-bootstrap-guard` terminating with exit code `1` (`BLOCKED: All-zero bootstrap sentinel digest cannot be deployed to Kubernetes`), or `AppProject` rejecting an unpermitted resource kind/namespace.
- **Root Cause:**
  1. Unpromoted `BOOTSTRAP_SENTINEL` (`0000...0000`) blocked by `artifact-bootstrap-guard`.
  2. Invalid Kustomize YAML/patch syntax or resource outside `project-sample-api.yaml` whitelists.
- **Detection Method:** Inspect Argo CD sync status (`argocd app get sample-api-<env>`) and `PreSync` Job logs (`kubectl logs -n sample-workloads-<env> -l app.kubernetes.io/component=deployment-guard`).
- **Immediate Mitigation:** Never delete the `PreSync` guard to force sync; inspect exact render/guard logs.
- **Long-Term Prevention:** Run `kustomize build` and `scripts/validate.sh` in CI before merge, keep `PreSync` guard active in `_shared/bootstrap-guard`, and run `promote-artifact.yml` before enabling live sync on fresh environments.
- **Recovery / Rollback Procedure:** If blocked by sentinel, run `build-and-publish.yml` and promote a verified digest via `promote-artifact.yml`. If caused by a bad overlay patch, revert the offending Git commit and re-sync.

---

## Scenario 14: Deployment Succeeds (`Synced`) But Application Is Unhealthy (`Synced ≠ Healthy`)

- **Initial Condition:** Argo CD reconciles the promoted digest cleanly (`SyncStatus: Synced`), updating the Kubernetes `Deployment` spec.
- **Symptoms:** Argo CD reports `Synced` + `Progressing` / `Degraded`; replacement pods fail `/startup` or `/ready` probes, or enter `CrashLoopBackOff` / `ImagePullBackOff`.
- **Root Cause:** Reconciliation status confirms only that Kubernetes accepted the YAML desired state from Git. Application startup regressions, invalid `ConfigMap` values, or runtime failures still prevent readiness (#21 boundary).
- **Detection Method:** Check `argocd app get sample-api-<env>` (`SyncStatus` vs. `HealthStatus`), `kubectl rollout status deployment/sample-api -n sample-workloads-<env>`, pod `/ready` probe events, and `scripts/verify-artifact-identity.sh --check-cluster`.
- **Immediate Mitigation:** Halt promotion to the next environment (Gate 3/4/5 blocks advancing when `HealthStatus != Healthy`); preserve existing healthy replicas via PDB (`minAvailable: 2` in staging/prod) and `readinessProbe` traffic isolation.
- **Long-Term Prevention:** Require both `Synced` **and** `Healthy` plus observed `imageID` verification before promoting between environments.
- **Recovery / Rollback Procedure:** Execute rollback via `promote-artifact.yml --mode rollback` to the prior known-good `sha256:...` digest, merge, and trigger Argo CD sync.

---

## Scenario 15: Unauthorized Manual Deployment Bypassing GitOps (`kubectl set image` / Direct `kubectl apply -k`)

- **Initial Condition:** An engineer with cluster admin/namespace write RBAC runs `kubectl set image deployment/sample-api sample-api=sample-api:temp-fix -n sample-workloads-prod` or runs `kubectl apply -k` directly while the all-zero sentinel is active.
- **Symptoms:**
  - In `dev`/`qa`/`staging`: Argo CD `selfHeal: true` detects drift and reverts to Git desired state within minutes.
  - In `prod`: `application-prod.yaml` (manual sync) marks the app `OutOfSync`, leaving the unauthorized mutable tag running until an operator intervenes; direct `kubectl apply -k` ignores Argo CD `PreSync` hooks completely.
- **Root Cause:** Cluster RBAC allows direct workload mutation, and Argo CD `PreSync` hooks only govern Argo CD-initiated syncs—not out-of-band `kubectl` commands.
- **Detection Method:** Argo CD `OutOfSync` alert on `sample-api-prod`; `scripts/verify-artifact-identity.sh --env prod --digest <git_digest> --check-cluster` fails immediately (`spec.image` / `imageID` mismatch).
- **Immediate Mitigation:** Run `argocd app sync sample-api-prod` (after confirming the Git digest on `main` is valid) to overwrite the unauthorized manual change.
- **Long-Term Prevention:**
  1. Restrict human `deployments/update` and `pods/create` RBAC in `sample-workloads-prod` (GitOps controller ServiceAccount only).
  2. **Production Hardening Requirement (Not Implemented in Cluster):** Deploy a cluster-side admission controller (**Kyverno** or Kubernetes **`ValidatingAdmissionPolicy`**) in `sample-workloads-prod` requiring all Pod container images to match `ghcr.io/vaibhav1jadhav/sample-api@sha256:...` and explicitly rejecting `sha256:0000...0000`.
- **Recovery / Rollback Procedure:** Re-sync `sample-api-prod` from Git `main` via Argo CD, verify `scripts/verify-artifact-identity.sh --check-cluster` passes, and audit Kubernetes API audit logs for the manual mutation.

---

## Scenario 16: Rollback Points to an Unavailable or Unapproved Artifact

- **Initial Condition:** During an incident, an operator attempts to roll back `prod` to a digest that either (a) was never committed/approved in `prod` history, or (b) was purged from GHCR retention.
- **Symptoms:**
  - Case A (unapproved digest): `scripts/promote-digest.sh --mode rollback` exits `1`: `ERROR: Unapproved rollback target. Digest '...' has never been committed to 'kubernetes/environments/prod/kustomization.yaml'.`
  - Case B (purged digest): `gh attestation verify` or `verify-artifact-identity.sh --check-registry` fails, or pods hit `ErrImagePull`.
- **Root Cause:** Operator copied an unverified digest from a non-prod/feature build, or GHCR lifecycle cleanup deleted older production layers.
- **Detection Method:** `scripts/promote-digest.sh --mode rollback` Git-history gate (`git log -S <digest> -- kubernetes/environments/prod/kustomization.yaml`) and `--check-registry` check inside `promote-artifact.yml`.
- **Immediate Mitigation:** Consult `git log -p kubernetes/environments/prod/kustomization.yaml` to list previously committed `prod` digests and confirm the target digest is still present in GHCR before merging.
- **Long-Term Prevention:** Maintain GHCR retention for at least the last 10 `prod` digests, never rollback via mutable tags, and retain `promote-digest.sh` rollback history verification (validated by Check 20).
- **Recovery / Rollback Procedure:** Select the most recent retained, attested digest from `git log` of `prod/kustomization.yaml`, execute `promote-artifact.yml --mode rollback`, merge, and manually sync `sample-api-prod`.

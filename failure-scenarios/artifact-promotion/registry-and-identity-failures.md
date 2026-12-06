# Registry & Artifact Identity Failure Scenarios (#1–#4)

> [!NOTE]
> **Evidence Status: DESIGNED / STATICALLY VALIDATED**
> Digest-pinning invariants and identity verification script parsing are statically checked by `scripts/validate.sh`. Live GHCR pulls, registry garbage collection, and pod `ErrImagePull` states are **DESIGNED** (runtime checks **SKIPPED** offline).

---

## Scenario 1: Image Tag Is Overwritten After Staging Validation

- **Initial Condition:** Workloads reference a mutable tag (`sample-api:staging` or `:1.0.0`) rather than a `@sha256:...` digest. Staging deploys and passes QA at `10:00`.
- **Symptoms:** Production deploys `:1.0.0` at `14:00` and exhibits unexpected regressions or runtime errors despite "deploying the same tag" that passed staging.
- **Root Cause:** A second build or manual push overwrote the mutable `:1.0.0` pointer in GHCR between `10:00` and `14:00`. Because GHCR allows tag mutation by default, `:1.0.0` now resolves to different OCI manifest bytes.
- **Detection Method:** Run `scripts/verify-artifact-identity.sh --env staging --digest <expected> --check-registry --check-cluster` and compare `status.containerStatuses[].imageID` between staging and production pods.
- **Immediate Mitigation:** Halt further rollouts; query Git/CI build logs to identify the staging-validated `sha256:...` digest and deploy it explicitly via `promote-artifact.yml`.
- **Long-Term Prevention:** Enforce digest-only references in `kubernetes/environments/*/kustomization.yaml` (blocking `newTag:` in `ci-validate.yml` and `scripts/validate.sh`) and use unique commit-SHA traceability tags (`sha-<40-hex>`) in `build-and-publish.yml`.
- **Recovery / Rollback Procedure:** Run `promote-artifact.yml` (`--mode rollback`) targeting the verified staging `sha256:...` digest, merge the PR, and manually sync `sample-api-prod` in Argo CD.

---

## Scenario 2: Production Deploys a Different Image Than Staging

- **Initial Condition:** Two separate CI jobs run `docker build`—one for staging and a second rebuild for production—producing non-identical layer hashes (e.g., Debian `apt` patch update or timestamp drift).
- **Symptoms:** Staging passes all integration tests, yet production exhibits subtle dependency or behavioral differences. `status.containerStatuses[].imageID` differs between `sample-workloads-staging` and `sample-workloads-prod`.
- **Root Cause:** Rebuilding per environment violates **Build Once**. Two builds from the same Git commit produce different OCI manifest digests.
- **Detection Method:** Compare `kubernetes/environments/staging/kustomization.yaml` and `prod/kustomization.yaml` `digest:` values, and run `scripts/verify-artifact-identity.sh` against both namespaces.
- **Immediate Mitigation:** Stop production rollout; compare `org.opencontainers.image.revision` labels and `imageID` digests across environments.
- **Long-Term Prevention:** Build once in `build-and-publish.yml`; `promote-artifact.yml` has zero `docker build` steps and `scripts/validate.sh` Check 18 fails if `promote-artifact.yml` ever introduces a build command. Enforced lineage in `scripts/promote-digest.sh` requires `prod` promotion digests to match `staging`.
- **Recovery / Rollback Procedure:** Promote the exact `sha256:...` digest already running in `staging` into `prod` via `promote-artifact.yml` (or rollback `prod` to its prior approved digest).

---

## Scenario 3: Image Digest Is Unavailable in the Registry

- **Initial Condition:** `prod/kustomization.yaml` (or a rollback target) pins `ghcr.io/vaibhav1jadhav/sample-api@sha256:...`, but registry cleanup/retention purged the un-tagged or older manifest.
- **Symptoms:** New pods scaling out or rolling back stick in `ImagePullBackOff` / `ErrImagePull` with kubelet event `manifest unknown: manifest unknown`.
- **Root Cause:** Registry lifecycle/GC deleted the manifest or underlying layers referenced by Git desired state.
- **Detection Method:** `kubectl describe pod -n sample-workloads-prod` shows `Failed to pull image ... manifest unknown`; `scripts/verify-artifact-identity.sh --check-registry` fails during `crane manifest` / `imagetools inspect`.
- **Immediate Mitigation:** Check whether an active node still caches the image locally (`IfNotPresent`), pause autoscaling/rollouts, and do not delete existing healthy pods.
- **Long-Term Prevention:** Configure registry retention policies to keep all digests referenced across active GitOps overlays plus at least the last 10 approved `prod` digests; run `--check-registry` inside `promote-artifact.yml` before opening promotion PRs.
- **Recovery / Rollback Procedure:** If the target digest was permanently purged, verify and promote the nearest retained, attested `prod`-approved digest (or rebuild from the exact source commit via `build-and-publish.yml` and re-run `Dev → QA → Staging → Prod` gates).

---

## Scenario 4: Private Registry Authentication Failure (`imagePullSecrets` / GHCR)

- **Initial Condition:** The GHCR package is `private`, and a cluster environment lacks a valid `imagePullSecrets` entry (or its synced token expired / lacked `read:packages` scope).
- **Symptoms:** Pods fail scheduling/startup with `ErrImagePull` / `ImagePullBackOff` and kubelet event `401 Unauthorized` or `denied: permission_denied` against `ghcr.io`.
- **Root Cause:** Anonymous pulls fail on private GHCR packages; missing, malformed, or expired `kubernetes.io/dockerconfigjson` Secret (`ghcr-pull-secret`), or missing `imagePullSecrets` reference in `deployment-patch.yaml`.
- **Detection Method:** Inspect kubelet events (`kubectl get events -n sample-workloads-<env>`), inspect `ServiceAccount` / `Deployment` `imagePullSecrets`, and verify ExternalSecret sync status if synced via Milestone #26 ESO.
- **Immediate Mitigation:** Rotate/re-sync the read-only `read:packages` token out-of-band (via ESO `ExternalSecret` or imperative `kubectl create secret docker-registry`) without committing credentials to Git.
- **Long-Term Prevention:** Never commit `.dockerconfigjson` to Git; manage private GHCR pull tokens via Milestone #26 External Secrets Operator (`read:packages` least privilege) or use Amazon ECR + EKS node IAM credential provider in AWS environments.
- **Recovery / Rollback Procedure:** Restore valid `ghcr-pull-secret` in the target namespace, verify `kubectl get secret ghcr-pull-secret`, and allow ReplicaSet/kubelet backoff retry (or trigger rollout) without altering the pinned image digest.

# Runbook: Immutable Artifact Promotion & Rollback

## Operational Overview

- **Scope:** Building once, verifying provenance, promoting immutable SHA-256 digests (`Dev → QA → Staging → Production`), verifying running container `imageID`s, and executing verified rollbacks.
- **Core Invariants:**
  $$
  \text{Version Tag} \ne \text{Immutable Digest}
  $$
  $$
  \text{Git Overlay Updated} \ne \text{Environment Validated} \ne \text{Argo CD Synced} \ne \text{Application Healthy}
  $$

---

## 1. Initial Bootstrap (Replacing the All-Zero Sentinel)

All environment overlays initialize with `sha256:0000...0000` (`BOOTSTRAP_SENTINEL: NON-DEPLOYABLE`). Argo CD `PreSync` hook `artifact-bootstrap-guard` blocks cluster deployment until a real CI-published digest is promoted.

1. Configure GitHub Environments (`dev`, `qa`, `staging`, `prod`), adding required reviewers to `prod`.
2. *(Recommended for branch-protected PR checks)* Configure `vars.PROMOTION_APP_ID` and `secrets.PROMOTION_APP_PRIVATE_KEY` using a GitHub App scoped strictly to `contents: write` and `pull-requests: write` on this repository.
3. *(Private GHCR only)* Create out-of-band `ghcr-pull-secret` (`kubernetes.io/dockerconfigjson` with read-only `read:packages` token) in each target namespace (`sample-workloads-{dev,qa,staging,prod}`) or sync via Milestone #26 External Secrets Operator.
4. Run `build-and-publish.yml` on `main` to publish the first verified OCI index digest (`sha256:...`).

---

## 2. Build & Publish (Single Authoritative Build)

Trigger automatically on merges touching `examples/sample-api/**` or manually via `Actions → Build, Verify & Publish Artifact`:

```bash
# Inspect captured digest and source commit from the build-scan-publish job summary,
# or verify attestations locally with gh CLI:
gh attestation verify \
  "oci://ghcr.io/vaibhav1jadhav/sample-api@sha256:<INDEX_DIGEST>" \
  --owner Vaibhav1Jadhav
```

---

## 3. Promote an Immutable Artifact (`Dev → QA → Staging → Prod`)

Never rebuild the image between environments and never edit digests manually bypassing lineage checks.

### Via GitHub Actions (`promote-artifact.yml`)
Dispatch `Promote Immutable Artifact` sequentially for each stage:
1. `target_environment`: `dev` → merge PR → verify `sample-api-dev` is `Synced` & `Healthy` + `verify-artifact-identity.sh --check-cluster`.
2. `target_environment`: `qa` → merge PR → verify `sample-api-qa` is `Synced` & `Healthy` + run QA checks.
3. `target_environment`: `staging` → merge PR → verify `sample-api-staging` is `Synced` & `Healthy` + run staging validation.
4. `target_environment`: `prod` → **GitHub Protected Environment Reviewer approves job** → merge PR → **Argo CD Release Operator manually syncs `sample-api-prod`**.

### Local / CLI Equivalent (`scripts/promote-digest.sh`)
```bash
# Promotes digest without rebuilding; enforces upstream environment lineage:
bash scripts/promote-digest.sh \
  --env staging \
  --digest "sha256:<64_HEX_INDEX_DIGEST>" \
  --mode promote
```

---

## 4. Verify the Deployed Digest (Desired State vs. Runtime `imageID`)

Verify all three layers—accounting for multi-platform OCI index digests vs. node-resolved platform manifest / config digests:

```bash
bash scripts/verify-artifact-identity.sh \
  --env prod \
  --digest "sha256:<64_HEX_INDEX_DIGEST>" \
  --image ghcr.io/vaibhav1jadhav/sample-api \
  --check-registry \
  --check-cluster
```

Manual cluster spot-check:
```bash
# Compare desired Deployment spec image against actual containerd/CRI imageID:
kubectl get pods -n sample-workloads-prod -l app.kubernetes.io/name=sample-api \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[0].image}{"\t"}{.status.containerStatuses[0].imageID}{"\n"}{end}'
```

---

## 5. Roll Back to a Previously Verified Digest

1. Identify a prior production-approved digest from Git history:
   ```bash
   git log -p -n 5 -- kubernetes/environments/prod/kustomization.yaml
   ```
2. Verify the historical digest is still retained in GHCR and still passes attestation verification:
   ```bash
   gh attestation verify "oci://ghcr.io/vaibhav1jadhav/sample-api@sha256:<PRIOR_DIGEST>" --owner Vaibhav1Jadhav
   docker buildx imagetools inspect "ghcr.io/vaibhav1jadhav/sample-api@sha256:<PRIOR_DIGEST>"
   ```
3. Dispatch `promote-artifact.yml` with `target_environment=prod`, `mode=rollback`, and `image_digest=sha256:<PRIOR_DIGEST>` (or run `scripts/promote-digest.sh --env prod --digest sha256:<PRIOR_DIGEST> --mode rollback` in a PR).
4. Merge the rollback PR after `prod` approval, then trigger Argo CD manual sync:
   ```bash
   argocd app sync sample-api-prod
   argocd app wait sample-api-prod --health
   ```

---

## 6. Troubleshooting Decision Table

| Failure Area | Observed Symptom | Diagnostic Command | Root Cause & Recovery |
| :--- | :--- | :--- | :--- |
| **CI Scan / SBOM** | `build-scan-publish` fails at Trivy or Syft | Inspect GitHub Actions job logs | Fix CRITICAL/HIGH base CVE in `Dockerfile` (update pinned `python:3.11-slim-bookworm@sha256:...`), merge, rebuild. |
| **Promotion PR Checks Not Triggering** | `promote/*` PR shows waiting required `ci-validate` status | Check `pr_auth` step output (`github-token` vs `github-app`) | `GITHUB_TOKEN` PRs do not trigger `on: pull_request`. Configure `PROMOTION_APP_ID` + `PROMOTION_APP_PRIVATE_KEY` or dispatch manual check. |
| **Registry Auth (`ErrImagePull`)** | Pods fail with `401 Unauthorized` on `ghcr.io` | `kubectl describe pod <pod> -n sample-workloads-<env>` | Package is private without valid `imagePullSecrets`; sync read-only `read:packages` token via ESO/out-of-band Secret. |
| **Sentinel Blocked (`PreSync`)** | `artifact-bootstrap-guard` exits 1 | `kubectl logs -n sample-workloads-<env> -l app.kubernetes.io/component=deployment-guard` | Overlay still holds `sha256:0000...0000` or mutable tag; promote a verified CI digest via `promote-artifact.yml`. |
| **Synced ≠ Healthy** | Argo CD `Synced` + `Degraded` / `Progressing` | `kubectl get events -n sample-workloads-<env>` & check `/ready` | App failed startup/readiness probe or ConfigMap drifted; fix ConfigMap or rollback to prior verified digest. |
| **Manual Cluster Drift** | `sample-api-prod` shows `OutOfSync` | `argocd app diff sample-api-prod` | Unauthorized `kubectl set image` bypassed GitOps; run `argocd app sync sample-api-prod` and restrict RBAC / deploy admission policy. |

# Promotion & Governance Failure Scenarios (#8–#12)

> [!NOTE]
> **Evidence Status: DESIGNED / STATICALLY VALIDATED**
> Concurrency settings, environment protection bindings, `promote-digest.sh` lineage enforcement, and sentinel rejection are verified statically in `scripts/validate.sh` Checks 18–20. Live GitHub Environment approvals and PR merges are **DESIGNED** (runtime checks **SKIPPED** offline).

---

## Scenario 8: Promotion Workflow Uses the Wrong Commit

- **Initial Condition:** An operator dispatches `promote-artifact.yml` with an `image_digest` from build A while passing a mismatched `source_commit` from commit B (or promotes the digest of an older build accidentally).
- **Symptoms:** Promotion PR body/trailers claim `Source-Commit: B`, but the deployed container's `org.opencontainers.image.revision` OCI label and GitHub build provenance attestation trace to commit `A`.
- **Root Cause:** Manual input mismatch in `workflow_dispatch` inputs (`image_digest` vs. `source_commit`).
- **Detection Method:** Inspect the build provenance attestation (`gh attestation verify --format json`) or inspect the OCI image config labels (`docker buildx imagetools inspect <image>@<digest> --format '{{json .}}'`) to cross-check `org.opencontainers.image.revision` against `source_commit`.
- **Immediate Mitigation:** Close the unmerged promotion PR before merge (or halt manual sync in `sample-api-prod`).
- **Long-Term Prevention:** Copy `image_digest` and `source_commit` directly from `build-and-publish.yml` job outputs (`outputs.image_digest`, `outputs.source_commit`) and verify OCI `revision` label alignment before merging `prod` PRs.
- **Recovery / Rollback Procedure:** Close/revert the wrong promotion PR and re-run `promote-artifact.yml` with the exact verified `(image_digest, source_commit)` pair (or rollback `prod` via `--mode rollback`).

---

## Scenario 9: Environment Configuration Differs Unexpectedly

- **Initial Condition:** The exact same immutable digest runs in `staging` and `prod`, yet `prod` behaves differently at runtime (e.g., wrong `LOG_LEVEL`, accidental `SIMULATE_UNREADY: "true"`, or mismatched `ENVIRONMENT` value).
- **Symptoms:** `staging` and `prod` report identical `status.containerStatuses[].imageID`, yet `prod` sheds traffic or emits unexpected logs.
- **Root Cause:** Environment-specific `ConfigMap` (`kubernetes/environments/<env>/configmap.yaml`) or `deployment-patch.yaml` drifted independently of the container artifact.
- **Detection Method:** Diff `kubernetes/environments/staging/configmap.yaml` against `kubernetes/environments/prod/configmap.yaml`; `scripts/validate.sh` Check 19 verifies `ENVIRONMENT: "<env>"` matches each overlay directory.
- **Immediate Mitigation:** Inspect the live ConfigMap (`kubectl get configmap sample-api-env-config -n sample-workloads-prod -o yaml`) and revert any unintended configuration patch in Git.
- **Long-Term Prevention:** Keep container images 100% environment-agnostic (verified by Check 18 on `Dockerfile`), review `configmap.yaml` changes under CODEOWNERS alongside artifact promotions, and require `SIMULATE_*` flags to remain `"false"` in `prod`.
- **Recovery / Rollback Procedure:** Revert the ConfigMap change in Git, merge to `main`, sync `sample-api-prod` in Argo CD, and execute `kubectl rollout restart deployment/sample-api -n sample-workloads-prod` if ConfigMap values were consumed via `envFrom`.

---

## Scenario 10: Production Approval Is Bypassed

- **Initial Condition:** An administrator weakens branch protection on `main`, removes required reviewers from the GitHub Protected Environment (`prod`), or grants broad Argo CD `sync` permissions to non-release users.
- **Symptoms:** A digest lands in `prod` without dual independent authorization (CI Environment approval + Argo CD manual sync).
- **Root Cause:** Governance drift in repository settings, missing CODEOWNERS enforcement on `kubernetes/environments/prod/`, or switching `application-prod.yaml` to `syncPolicy.automated`.
- **Detection Method:** `scripts/validate.sh` Check 19 fails if `gitops/argocd/application-prod.yaml` contains `automated:`; GitHub audit logs record environment protection changes or direct pushes bypassing PRs.
- **Immediate Mitigation:** Freeze production syncs, audit recent commits on `kubernetes/environments/prod/kustomization.yaml`, and verify whether the running digest matches an approved `staging` artifact.
- **Long-Term Prevention:** Enforce GitHub Protected Environment required reviewers on `prod`, protect `main` with PR reviews + CODEOWNERS, keep `application-prod.yaml` manual-sync only, and restrict `argocd-rbac-cm` `sync` rights for `sample-api/sample-api-prod`.
- **Recovery / Rollback Procedure:** If an unapproved digest was deployed, immediately rollback via `promote-artifact.yml --mode rollback` to the last authorized `prod` digest and restore GitHub/Argo CD protections.

---

## Scenario 11: Concurrent Overlapping Promotions Race on Target Environment

- **Initial Condition:** Two operators trigger `promote-artifact.yml` nearly simultaneously for the same environment (`staging`) with two different digests (`D1` and `D2`).
- **Symptoms:** Without concurrency serialization, two branches race against `main`, or one run aborts mid-PR leaving stale branches/conflicts.
- **Root Cause:** Parallel `workflow_dispatch` invocations mutating the same `kubernetes/environments/<env>/kustomization.yaml`.
- **Detection Method:** GitHub Actions workflow run queue shows multiple queued runs in `concurrency.group: promote-<env>`; PR conflict occurs if an earlier promotion PR remains unmerged when the second runs.
- **Immediate Mitigation:** `promote-artifact.yml` enforces `concurrency: { group: "promote-${{ inputs.target_environment }}", cancel-in-progress: false }`, serializing runs without killing an active commit/PR. Close any superseded open promotion PR before merging the newer one.
- **Long-Term Prevention:** Keep `cancel-in-progress: false` per target environment (verified by Check 18) and merge or close open `promote/<env>-*` PRs before dispatching the next promotion.
- **Recovery / Rollback Procedure:** Close stale/conflicting `promote/<env>-*` PRs, verify `main` holds the intended upstream digest, and dispatch one clean `promote-artifact.yml` run.

---

## Scenario 12: Partial Multi-Environment Promotion Leaves Environments Inconsistent

- **Initial Condition:** A digest `D2` is promoted cleanly to `dev` and `qa`, fails QA integration tests, or an operator attempts to promote `D2` straight to `prod` while `staging` still runs `D1`.
- **Symptoms:** `dev` and `qa` run `D2`, `staging` runs `D1`, and attempting `promote-artifact.yml --env prod --digest D2` fails with `Promotion lineage violation`.
- **Root Cause:** Sequential lineage gate in `scripts/promote-digest.sh` detects that `staging/kustomization.yaml` still pins `D1` (`!= D2`), blocking skip-level promotion.
- **Detection Method:** `scripts/promote-digest.sh` exits non-zero: `ERROR: Promotion lineage violation. 'prod' requires digest 'D2' to match 'staging' ('D1').`
- **Immediate Mitigation:** Do **not** manually edit `prod/kustomization.yaml` to bypass `staging`. Keep `prod` safely on `D1` while diagnosing why `D2` stopped at `qa`.
- **Long-Term Prevention:** Enforce sequential lineage checks in `scripts/promote-digest.sh` (verified by Check 20) and require runtime verification (`verify-artifact-identity.sh`) at each stage before advancing.
- **Recovery / Rollback Procedure:** Either fix `D2` (building `D3` from `main` and advancing `Dev → QA → Staging → Prod`) or rollback `dev`/`qa` to `D1` via `--mode rollback` so all non-prod environments realign with `staging`/`prod`.

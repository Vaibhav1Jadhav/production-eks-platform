# CI & Supply-Chain Gate Failure Scenarios (#5–#7)

> [!NOTE]
> **Evidence Status: DESIGNED / STATICALLY VALIDATED**
> Workflow gates, SHA pinning, and permissions are statically verified by `scripts/validate.sh` Check 18. Live Trivy, Syft, and Sigstore OIDC attestation execution is scoped to GitHub Actions and **SKIPPED** locally.

---

## Scenario 5: Vulnerability Scanning Fails (Trivy Gate)

- **Initial Condition:** `build-and-publish.yml` pushes `ghcr.io/vaibhav1jadhav/sample-api@sha256:<digest>` and runs `aquasecurity/trivy-action` (`severity: CRITICAL,HIGH`, `ignore-unfixed: true`, `exit-code: "1"`).
- **Symptoms:** The `build-scan-publish` job fails at the Trivy step; no SBOM attestation or build provenance attestation is generated, and the digest is blocked from promotion.
- **Root Cause:** A newly disclosed fixable `HIGH` or `CRITICAL` CVE exists in the base Debian Bookworm layer or Python runtime packages inside the published image.
- **Detection Method:** GitHub Actions job failure log from `aquasecurity/trivy-action` listing CVE ID, affected package, installed version, and fixed version.
- **Immediate Mitigation:** Do **not** weaken `exit-code: "1"` or promote the unverified digest manually. Keep existing `prod` running its previously approved digest.
- **Long-Term Prevention:** Enable Dependabot/Renovate digest updates for `python:3.11-slim-bookworm@sha256:...` in `examples/sample-api/Dockerfile` so patched base image digests trigger clean rebuilds automatically.
- **Recovery / Rollback Procedure:** Update the pinned base-image digest in `Dockerfile` to a patched official `docker-library/repo-info` digest, merge to `main`, let `build-and-publish.yml` produce a clean verified digest, and promote through `Dev → QA → Staging → Prod`.

---

## Scenario 6: SBOM Generation Fails (Syft Gate)

- **Initial Condition:** `build-and-publish.yml` attempts to generate `sbom.spdx.json` with `anchore/sbom-action` against the published `@sha256:<digest>`.
- **Symptoms:** `Generate SPDX-JSON SBOM with Syft` fails (e.g., transient GHCR pull error, format error, or missing registry credentials), halting `Upload SBOM artifact` and `Generate OIDC SBOM Attestation`.
- **Root Cause:** Registry connectivity timeout, missing `~/.docker/config.json` auth for private GHCR packages, or unsupported manifest descriptor format.
- **Detection Method:** Workflow step failure in `build-and-publish.yml`; absence of `sample-api-sbom-<sha>` artifact and SBOM attestation on the digest.
- **Immediate Mitigation:** Re-run the `build-and-publish.yml` job if transient; inspect `docker/login-action` status if `401 Unauthorized`.
- **Long-Term Prevention:** Keep `docker/login-action` (`GITHUB_TOKEN`) ahead of Syft and enforce `attest-sbom` dependency on `sbom.spdx.json` so un-inventoried artifacts never enter promotion.
- **Recovery / Rollback Procedure:** Re-run `build-and-publish.yml` cleanly on the target commit; if SBOM generation fails due to Dockerfile changes, fix and re-merge to `main`.

---

## Scenario 7: Artifact Provenance Verification Fails

- **Initial Condition:** `promote-artifact.yml` runs `gh attestation verify oci://ghcr.io/vaibhav1jadhav/sample-api@<digest> --owner Vaibhav1Jadhav` before modifying any environment overlay.
- **Symptoms:** `gh attestation verify` exits non-zero (`no attestations found` or `owner/signer mismatch`), aborting `promote-artifact.yml` before `promote-digest.sh` executes.
- **Root Cause:**
  1. An operator attempted to promote an image built locally (`docker push` from a laptop) or from a fork/unauthorized workflow rather than `build-and-publish.yml`.
  2. `id-token: write` or `attestations: write` failed during build, or `image_digest` contains a typo / platform manifest digest instead of the attested OCI index digest.
- **Detection Method:** Non-zero exit from `gh attestation verify` in `promote-artifact.yml` logs.
- **Immediate Mitigation:** Reject the promotion immediately; never bypass `gh attestation verify`.
- **Long-Term Prevention:** Require all deployable images to originate exclusively from `build-and-publish.yml` on `main` using GitHub OIDC (`id-token: write`), and always supply the top-level OCI index digest returned by `build-push-action`.
- **Recovery / Rollback Procedure:** Verify the exact OCI index digest emitted by the `build-and-publish.yml` run on `main`, or trigger a fresh `build-and-publish.yml` run and promote the newly attested digest.

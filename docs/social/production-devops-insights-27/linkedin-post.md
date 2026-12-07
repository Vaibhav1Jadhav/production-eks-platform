# Production DevOps Insights #27: LinkedIn Post

**Topic:** Immutable Artifact Promotion Across Environments
**Hook:** Staging passed every test. So why did production run different code?
**Target URL:** `https://github.com/Vaibhav1Jadhav/production-eks-platform`

---

## Post Content

Staging passed every test. So why did production run different code?

In many Kubernetes pipelines, CI builds a new container image for each environment, or promotes a mutable version tag like `:v1.4.0` or `:staging`.

It feels safe because the tag string looks identical across manifests.

The hidden risk is that tags are mutable registry pointers, and environment-specific rebuilds create completely different image bytes. A silent dependency update or overwritten tag means production never actually runs the artifact validated in staging.

What keeps artifact identity intact is separating build from promotion:

1. Build once in CI from a digest-pinned multi-stage Dockerfile, with zero environment configuration baked into image layers.
2. Push to the registry (GHCR), capture the immutable `sha256:...` digest, scan that digest with Trivy, generate an SPDX SBOM, and bind OIDC build provenance attestations.
3. Promote that exact `sha256:...` digest sequentially across `Dev → QA → Staging → Production` overlays via GitOps PRs, injecting environment configuration externally via ConfigMaps.

There is an important operational boundary here: updating a Kustomize digest in Git is desired state, not validation. And Argo CD reporting `Synced` does not prove application health—or even that a direct `kubectl apply` could not bypass Argo CD `PreSync` guards without cluster-side admission enforcement.

Design delivery around three independent gates: immutable digest identity, protected environment approvals before production Git merges, and manual Argo CD sync paired with runtime `imageID` verification (accounting for OCI multi-platform index vs. platform manifest digests).

Tags describe intent. Digests prove identity.

Reference architecture and static validation suite:
https://github.com/Vaibhav1Jadhav/production-eks-platform

#ProductionDevOpsInsights #Kubernetes #GitOps #ArgoCD #SupplyChainSecurity #PlatformEngineering #DevOps

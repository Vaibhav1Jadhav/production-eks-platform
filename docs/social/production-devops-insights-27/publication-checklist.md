# Publication Checklist: Production DevOps Insights #27

Pre-flight checklist for publishing Milestone #27 on LinkedIn after the PR is reviewed and merged to `main`.

- [x] **Structure & Tone:** Follows Production Problem → Initial Assumption → Hidden Risk → Technical Mechanism → Better Architecture → Trade-off/Boundary → Engineering Judgment → Key Takeaway (~240 words, < 3,000 chars).
- [x] **No Unverified Runtime Claims:** Does not claim live EKS, GHCR, or Argo CD runtime execution where only local static/sandbox validation ran.
- [x] **Technical Alignment:** Matches `ADR-007`, `immutable-artifact-lifecycle.md`, `.github/workflows/*.yml`, `kubernetes/environments/**`, `gitops/argocd/**`, and `scripts/{promote-digest,verify-artifact-identity}.sh`.
- [x] **Visual Asset Ready:** `docs/social/production-devops-insights-27/production-devops-insights-27.png` (`1400 x 788` PNG) inspected for legibility, alignment, spelling, and zero fake metrics.
- [x] **Publishing Rule:** Wait until PR is merged into `main` before publishing to LinkedIn so the repository link resolves to `main`.

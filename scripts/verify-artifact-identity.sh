#!/usr/bin/env bash
# ==============================================================================
# Same-Artifact Identity Verification Script
# Verifies artifact identity across three explicit boundaries:
#   1. Kustomize desired state (Git overlay digest + rendered manifests)
#   2. Registry OCI Image Index, platform manifest digests, and config digests
#   3. Observed Kubernetes runtime Pod spec.image & status.containerStatuses[].imageID
#
# Strictly separates:
#   - ALLOWED_MANIFEST_DIGESTS: OCI index digest + runnable platform manifest digests
#   - ALLOWED_CONFIG_DIGESTS:   OCI image config.digest inside each platform manifest
# Never compares a config digest interchangeably with a manifest/index digest.
# ==============================================================================

set -euo pipefail

SENTINEL_DIGEST="sha256:0000000000000000000000000000000000000000000000000000000000000000"
TARGET_ENV=""
EXPECTED_DIGEST=""
IMAGE_REPO="ghcr.io/vaibhav1jadhav/sample-api"
ENV_ROOT="kubernetes/environments"
CHECK_REGISTRY="false"
CHECK_CLUSTER="false"
ALLOW_SENTINEL="false"

usage() {
  cat <<'EOF'
Usage:
  scripts/verify-artifact-identity.sh --env <dev|qa|staging|prod> --digest <sha256:...> [options]

Options:
  --env <env>             Environment overlay: dev, qa, staging, or prod (required)
  --digest <digest>       Expected OCI index or manifest sha256:<64-hex> (required)
  --image <repo>          Registry image repository (default: ghcr.io/vaibhav1jadhav/sample-api)
  --env-root <path>       Overlays directory (default: kubernetes/environments)
  --check-registry        Inspect live registry OCI index, platform manifests & config digests
  --check-cluster         Inspect live Kubernetes pods (spec.image & status.imageID)
  --allow-sentinel        Permit all-zero sentinel ONLY for unpromoted desired-state syntax checks
  -h, --help              Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --env)
      TARGET_ENV="${2:-}"
      shift 2
      ;;
    --digest)
      EXPECTED_DIGEST="${2:-}"
      shift 2
      ;;
    --image)
      IMAGE_REPO="${2:-}"
      shift 2
      ;;
    --env-root)
      ENV_ROOT="${2:-}"
      shift 2
      ;;
    --check-registry)
      CHECK_REGISTRY="true"
      shift
      ;;
    --check-cluster)
      CHECK_CLUSTER="true"
      shift
      ;;
    --allow-sentinel)
      ALLOW_SENTINEL="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument '$1'" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [ -z "$TARGET_ENV" ] || [ -z "$EXPECTED_DIGEST" ]; then
  echo "ERROR: --env and --digest are required." >&2
  usage >&2
  exit 1
fi

if ! printf '%s' "$EXPECTED_DIGEST" | grep -Eq '^sha256:[a-f0-9]{64}$'; then
  echo "ERROR: Invalid expected digest format '$EXPECTED_DIGEST'." >&2
  exit 1
fi

if [ "$EXPECTED_DIGEST" = "$SENTINEL_DIGEST" ] && [ "$ALLOW_SENTINEL" != "true" ]; then
  echo "ERROR: All-zero bootstrap sentinel is non-deployable and rejected." >&2
  exit 1
fi

OVERLAY_DIR="$ENV_ROOT/$TARGET_ENV"
KUST_FILE="$OVERLAY_DIR/kustomization.yaml"
if [ ! -f "$KUST_FILE" ]; then
  echo "ERROR: Overlay kustomization.yaml not found: $KUST_FILE" >&2
  exit 1
fi

if command -v python >/dev/null 2>&1; then
  PYTHON_CMD="python"
elif command -v python3 >/dev/null 2>&1; then
  PYTHON_CMD="python3"
else
  echo "ERROR: Python interpreter required." >&2
  exit 1
fi

# ------------------------------------------------------------------------------
# Layer 1: Git Desired-State Verification (STATICALLY VALIDATED)
# ------------------------------------------------------------------------------
echo "[Layer 1: Desired State] Inspecting $KUST_FILE..."
DESIRED_DIGEST=$("$PYTHON_CMD" - "$KUST_FILE" "$IMAGE_REPO" <<'PY'
import re, sys

kust_path, expected_repo = sys.argv[1], sys.argv[2]
with open(kust_path, "r", encoding="utf-8") as f:
    text = f.read()

if re.search(r'^\s*newTag\s*:', text, flags=re.MULTILINE):
    print("ERR: mutable newTag detected", file=sys.stderr)
    sys.exit(1)

repo_match = re.search(r'^\s*newName:\s*(\S+)', text, flags=re.MULTILINE)
if not repo_match or repo_match.group(1) != expected_repo:
    print(f"ERR: newName mismatch (expected {expected_repo})", file=sys.stderr)
    sys.exit(1)

dig_match = re.search(r'^\s*digest:\s*(sha256:[a-f0-9]{64})', text, flags=re.MULTILINE)
if not dig_match:
    print("ERR: missing valid sha256 digest", file=sys.stderr)
    sys.exit(1)

print(dig_match.group(1))
PY
)

if [ "$DESIRED_DIGEST" != "$EXPECTED_DIGEST" ]; then
  echo "FAIL [STATICALLY VALIDATED]: Desired-state digest '$DESIRED_DIGEST' != expected '$EXPECTED_DIGEST'." >&2
  exit 1
fi
echo "PASS [STATICALLY VALIDATED]: $KUST_FILE pins $IMAGE_REPO@$DESIRED_DIGEST."

# Optional Kustomize render verification
if command -v kustomize >/dev/null 2>&1 || command -v kubectl >/dev/null 2>&1; then
  if command -v kustomize >/dev/null 2>&1; then
    RENDERED=$(kustomize build "$OVERLAY_DIR")
  else
    RENDERED=$(kubectl kustomize "$OVERLAY_DIR")
  fi
  if printf '%s' "$RENDERED" | grep -q "${IMAGE_REPO}@${EXPECTED_DIGEST}"; then
    echo "PASS [STATICALLY VALIDATED]: Rendered Kustomize Deployment references ${IMAGE_REPO}@${EXPECTED_DIGEST}."
  else
    echo "FAIL [STATICALLY VALIDATED]: Rendered Kustomize output missing expected digest reference." >&2
    exit 1
  fi
else
  echo "SKIP [SKIPPED]: kustomize/kubectl not installed; rendered overlay check skipped."
fi

# ------------------------------------------------------------------------------
# Layer 2: Registry OCI Index, Platform Manifests & Config Digest Resolution
# ------------------------------------------------------------------------------
ALLOWED_MANIFEST_DIGESTS="$EXPECTED_DIGEST"
ALLOWED_CONFIG_DIGESTS=""

fetch_manifest() {
  local ref="$1"
  if command -v crane >/dev/null 2>&1; then
    crane manifest "$ref"
  elif command -v docker >/dev/null 2>&1; then
    docker buildx imagetools inspect "$ref" --raw
  else
    return 1
  fi
}

if [ "$CHECK_REGISTRY" = "true" ]; then
  echo "[Layer 2: Registry OCI Index] Querying ${IMAGE_REPO}@${EXPECTED_DIGEST}..."
  if command -v crane >/dev/null 2>&1 || command -v docker >/dev/null 2>&1; then
    RAW_MANIFEST=$(fetch_manifest "${IMAGE_REPO}@${EXPECTED_DIGEST}")
    PARSED=$("$PYTHON_CMD" - "$RAW_MANIFEST" <<'PY'
import json, sys

doc = json.loads(sys.argv[1])
manifest_digests = []
config_digest = ""

if "manifests" in doc:
    for m in doc["manifests"]:
        plat = m.get("platform", {})
        ann = m.get("annotations", {})
        # Exclude attestation manifests (unknown/unknown or attestation-manifest annotation)
        if ann.get("vnd.docker.reference.type") == "attestation-manifest":
            continue
        os_val = plat.get("os", "")
        arch_val = plat.get("architecture", "")
        if not os_val or os_val == "unknown" or not arch_val or arch_val == "unknown":
            continue
        d = m.get("digest", "")
        if d.startswith("sha256:"):
            manifest_digests.append(d)
elif "config" in doc:
    d = doc["config"].get("digest", "")
    if d.startswith("sha256:"):
        config_digest = d

print("MANIFESTS=" + ",".join(manifest_digests))
print("CONFIG=" + config_digest)
PY
)
    CHILD_MANIFESTS=$(printf '%s\n' "$PARSED" | sed -n 's/^MANIFESTS=//p' | tr ',' ' ')
    SINGLE_CONFIG=$(printf '%s\n' "$PARSED" | sed -n 's/^CONFIG=//p')

    if [ -n "$CHILD_MANIFESTS" ]; then
      ALLOWED_MANIFEST_DIGESTS="$EXPECTED_DIGEST $CHILD_MANIFESTS"
      for cm in $CHILD_MANIFESTS; do
        CHILD_RAW=$(fetch_manifest "${IMAGE_REPO}@${cm}" || true)
        if [ -n "$CHILD_RAW" ]; then
          CFG_D=$("$PYTHON_CMD" -c 'import json,sys; d=json.loads(sys.argv[1]); print(d.get("config",{}).get("digest",""))' "$CHILD_RAW")
          if [ -n "$CFG_D" ]; then
            ALLOWED_CONFIG_DIGESTS="${ALLOWED_CONFIG_DIGESTS:+$ALLOWED_CONFIG_DIGESTS }$CFG_D"
          fi
        fi
      done
    elif [ -n "$SINGLE_CONFIG" ]; then
      ALLOWED_CONFIG_DIGESTS="$SINGLE_CONFIG"
    fi
    echo "PASS [OBSERVED]: Registry manifest verified. Allowed manifest digests: $ALLOWED_MANIFEST_DIGESTS | Allowed config digests: ${ALLOWED_CONFIG_DIGESTS:-none}"
  else
    echo "SKIP [SKIPPED]: Neither crane nor docker CLI available; registry OCI index resolution skipped."
  fi
else
  echo "SKIP [SKIPPED]: --check-registry not enabled; live registry OCI index check skipped."
fi

# ------------------------------------------------------------------------------
# Layer 3: Observed Runtime Workload Identity (Pod spec.image vs. imageID)
# ------------------------------------------------------------------------------
if [ "$CHECK_CLUSTER" = "true" ]; then
  NS="sample-workloads-${TARGET_ENV}"
  echo "[Layer 3: Cluster Runtime] Inspecting running pods in namespace '$NS'..."
  if ! command -v kubectl >/dev/null 2>&1 || ! kubectl cluster-info >/dev/null 2>&1; then
    echo "SKIP [SKIPPED]: kubectl unavailable or cluster unreachable; observed runtime imageID verification skipped."
    exit 0
  fi

  POD_JSON=$(kubectl get pods -n "$NS" -l app.kubernetes.io/name=sample-api -o json)
  "$PYTHON_CMD" - "$POD_JSON" "$IMAGE_REPO" "$EXPECTED_DIGEST" "$ALLOWED_MANIFEST_DIGESTS" "$ALLOWED_CONFIG_DIGESTS" <<'PY'
import json, re, sys

pods = json.loads(sys.argv[1]).get("items", [])
repo = sys.argv[2]
expected_index = sys.argv[3]
allowed_manifests = set(sys.argv[4].split())
allowed_configs = set(sys.argv[5].split()) if sys.argv[5].strip() else set()

if not pods:
    print("FAIL [OBSERVED]: Zero running sample-api pods found in namespace.", file=sys.stderr)
    sys.exit(1)

for pod in pods:
    name = pod["metadata"]["name"]
    if pod.get("status", {}).get("phase") != "Running":
        print(f"FAIL [OBSERVED]: Pod {name} phase is {pod.get('status', {}).get('phase')}, expected Running.", file=sys.stderr)
        sys.exit(1)

    spec_imgs = [c["image"] for c in pod["spec"]["containers"] if c["name"] == "sample-api"]
    if not spec_imgs or spec_imgs[0] != f"{repo}@{expected_index}":
        print(f"FAIL [OBSERVED]: Pod {name} spec.image={spec_imgs} != {repo}@{expected_index}", file=sys.stderr)
        sys.exit(1)

    statuses = [s for s in pod.get("status", {}).get("containerStatuses", []) if s["name"] == "sample-api"]
    if not statuses or not statuses[0].get("ready") or not statuses[0].get("state", {}).get("running"):
        print(f"FAIL [OBSERVED]: Pod {name} container sample-api is not ready/running.", file=sys.stderr)
        sys.exit(1)

    image_id = statuses[0].get("imageID", "")
    # Match containerd/CRI repo-digest forms vs docker:// config-digest form strictly
    repo_match = re.fullmatch(r'(?:docker-pullable://)?' + re.escape(repo) + r'@(sha256:[a-f0-9]{64})', image_id)
    cfg_match = re.fullmatch(r'docker://(sha256:[a-f0-9]{64})', image_id)

    if repo_match:
        d = repo_match.group(1)
        if d not in allowed_manifests:
            print(f"FAIL [OBSERVED]: Pod {name} runtime repoDigest {d} not in allowed manifests {sorted(allowed_manifests)}", file=sys.stderr)
            sys.exit(1)
        print(f"PASS [OBSERVED]: Pod {name} spec={expected_index} | imageID={image_id} (verified manifest/index digest)")
    elif cfg_match:
        d = cfg_match.group(1)
        if not allowed_configs:
            print(f"FAIL [OBSERVED]: Pod {name} reported config digest {image_id}, but --check-registry did not resolve config digests.", file=sys.stderr)
            sys.exit(1)
        if d not in allowed_configs:
            print(f"FAIL [OBSERVED]: Pod {name} config digest {d} not in allowed config digests {sorted(allowed_configs)}", file=sys.stderr)
            sys.exit(1)
        print(f"PASS [OBSERVED]: Pod {name} spec={expected_index} | imageID={image_id} (verified config digest)")
    else:
        print(f"FAIL [OBSERVED]: Pod {name} imageID '{image_id}' has unexpected repository prefix or missing sha256 digest.", file=sys.stderr)
        sys.exit(1)
PY
else
  echo "SKIP [SKIPPED]: --check-cluster not enabled; observed runtime pod imageID verification skipped."
fi
#!/usr/bin/env bash
# ==============================================================================
# Immutable Artifact Promotion & Rollback Script
# Promotes a verified SHA-256 digest across dev -> qa -> staging -> prod
# without rebuilding the container image.
# ==============================================================================

set -euo pipefail

SENTINEL_DIGEST="sha256:0000000000000000000000000000000000000000000000000000000000000000"
TARGET_ENV=""
DIGEST=""
MODE="promote"
ENV_ROOT="kubernetes/environments"
VERIFY_ONLY="false"

usage() {
  cat <<'EOF'
Usage:
  scripts/promote-digest.sh --env <dev|qa|staging|prod> --digest <sha256:...> [options]

Options:
  --env <env>          Target environment: dev, qa, staging, or prod (required)
  --digest <digest>    Immutable OCI digest sha256:<64-hex> (required)
  --mode <mode>        Operation mode: promote (default) or rollback
  --env-root <path>    Base path for overlays (default: kubernetes/environments)
  --verify-only        Validate preconditions without modifying files
  -h, --help           Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --env)
      TARGET_ENV="${2:-}"
      shift 2
      ;;
    --digest)
      DIGEST="${2:-}"
      shift 2
      ;;
    --mode)
      MODE="${2:-}"
      shift 2
      ;;
    --env-root)
      ENV_ROOT="${2:-}"
      shift 2
      ;;
    --verify-only)
      VERIFY_ONLY="true"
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

if [ -z "$TARGET_ENV" ] || [ -z "$DIGEST" ]; then
  echo "ERROR: --env and --digest are required." >&2
  usage >&2
  exit 1
fi

case "$TARGET_ENV" in
  dev|qa|staging|prod) ;;
  *)
    echo "ERROR: Invalid environment '$TARGET_ENV'. Must be dev, qa, staging, or prod." >&2
    exit 1
    ;;
esac

case "$MODE" in
  promote|rollback) ;;
  *)
    echo "ERROR: Invalid mode '$MODE'. Must be promote or rollback." >&2
    exit 1
    ;;
esac

if ! printf '%s' "$DIGEST" | grep -Eq '^sha256:[a-f0-9]{64}$'; then
  echo "ERROR: Invalid digest '$DIGEST'. Expected format sha256:<64 lowercase hex chars>." >&2
  exit 1
fi

if [ "$DIGEST" = "$SENTINEL_DIGEST" ]; then
  echo "ERROR: Refusing all-zero bootstrap sentinel digest ($SENTINEL_DIGEST). It is non-deployable." >&2
  exit 1
fi

TARGET_FILE="$ENV_ROOT/$TARGET_ENV/kustomization.yaml"
if [ ! -f "$TARGET_FILE" ]; then
  echo "ERROR: Target overlay file not found: $TARGET_FILE" >&2
  exit 1
fi

extract_digest() {
  local file_path="$1"
  local line
  line=$(grep -E '^\s*digest:\s*sha256:[a-f0-9]{64}' "$file_path" | head -n 1 || true)
  if [ -z "$line" ]; then
    echo ""
    return 0
  fi
  printf '%s' "$line" | sed -E 's/.*(sha256:[a-f0-9]{64}).*/\1/'
}

# Enforce sequential promotion lineage or verified rollback history
if [ "$MODE" = "promote" ]; then
  UPSTREAM_ENV=""
  case "$TARGET_ENV" in
    dev)     UPSTREAM_ENV="" ;;
    qa)      UPSTREAM_ENV="dev" ;;
    staging) UPSTREAM_ENV="qa" ;;
    prod)    UPSTREAM_ENV="staging" ;;
  esac

  if [ -n "$UPSTREAM_ENV" ]; then
    UPSTREAM_FILE="$ENV_ROOT/$UPSTREAM_ENV/kustomization.yaml"
    if [ ! -f "$UPSTREAM_FILE" ]; then
      echo "ERROR: Upstream overlay file not found: $UPSTREAM_FILE" >&2
      exit 1
    fi
    UPSTREAM_DIGEST=$(extract_digest "$UPSTREAM_FILE")
    if [ -z "$UPSTREAM_DIGEST" ] || [ "$UPSTREAM_DIGEST" = "$SENTINEL_DIGEST" ]; then
      echo "ERROR: Upstream environment '$UPSTREAM_ENV' does not have a valid non-sentinel digest." >&2
      exit 1
    fi
    if [ "$UPSTREAM_DIGEST" != "$DIGEST" ]; then
      echo "ERROR: Promotion lineage violation. '$TARGET_ENV' requires digest '$DIGEST' to match '$UPSTREAM_ENV' ('$UPSTREAM_DIGEST')." >&2
      exit 1
    fi
    echo "Lineage verified: '$UPSTREAM_ENV' already pins $DIGEST."
  fi
elif [ "$MODE" = "rollback" ]; then
  # Confirm the requested rollback digest existed in Git history for this environment
  if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "ERROR: Rollback verification requires a Git repository history." >&2
    exit 1
  fi
  HIST_COUNT=$(git log --oneline -S "$DIGEST" -- "$TARGET_FILE" | wc -l | tr -d ' ')
  if [ "$HIST_COUNT" -eq 0 ]; then
    echo "ERROR: Unapproved rollback target. Digest '$DIGEST' has never been committed to '$TARGET_FILE'." >&2
    exit 1
  fi
  echo "Rollback lineage verified: $DIGEST found in Git history for $TARGET_FILE ($HIST_COUNT commit(s))."
fi

if [ "$VERIFY_ONLY" = "true" ]; then
  echo "Verification succeeded (--verify-only); no files modified."
  exit 0
fi

if command -v python >/dev/null 2>&1; then
  PYTHON_CMD="python"
elif command -v python3 >/dev/null 2>&1; then
  PYTHON_CMD="python3"
else
  echo "ERROR: Python interpreter required to safely update $TARGET_FILE." >&2
  exit 1
fi

"$PYTHON_CMD" - "$TARGET_FILE" "$DIGEST" <<'PY'
import re
import sys

path, new_digest = sys.argv[1], sys.argv[2]
with open(path, "r", encoding="utf-8") as f:
    content = f.read()

if re.search(r'^\s*newTag\s*:', content, flags=re.MULTILINE):
    print(f"ERROR: Mutable newTag found in {path}; digest-only pinning required.", file=sys.stderr)
    sys.exit(1)

pattern = re.compile(r'^([ \t]*digest:[ \t]*)sha256:[a-f0-9]{64}(?:[ \t]*#.*)?$', re.MULTILINE)
matches = pattern.findall(content)
if len(matches) != 1:
    print(f"ERROR: Expected exactly 1 digest line in {path}, found {len(matches)}.", file=sys.stderr)
    sys.exit(1)

updated = pattern.sub(rf'\g<1>{new_digest}', content, count=1)
with open(path, "w", encoding="utf-8", newline="\n") as f:
    f.write(updated)
PY

echo "Updated $TARGET_FILE -> $DIGEST (mode=$MODE, no image rebuild)."

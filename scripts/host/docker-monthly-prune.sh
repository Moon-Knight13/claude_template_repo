#!/usr/bin/env bash
# Conservative Docker cleanup for dev-container hosts.
#
# Safe by design:
#   - Never touches running containers or volumes
#   - Only removes containers/cache older than 7 days
#   - Removes dangling (untagged) images only via standard prune
#   - Explicitly removes stale vsc-* images >30 days old that standard
#     prune skips (they're tagged, so `docker image prune` ignores them)
#
# Intended to run monthly via the companion systemd user timer, but safe
# to invoke manually at any time.
set -euo pipefail

LOG_PREFIX="[docker-prune]"

log() { echo "$LOG_PREFIX $(date '+%Y-%m-%d %H:%M:%S') $*"; }

if ! command -v docker &>/dev/null; then
    log "docker not found — nothing to do"
    exit 0
fi

if ! docker info &>/dev/null 2>&1; then
    log "Docker daemon not reachable — skipping"
    exit 0
fi

log "Starting conservative Docker cleanup"

# 1. Exited containers older than 7 days (also catches Created-state)
log "Pruning stopped containers older than 7 days..."
docker container prune -f --filter "until=168h" 2>&1 | tail -1

# 2. Dangling (untagged) images only — standard safe prune
log "Pruning dangling images..."
docker image prune -f 2>&1 | tail -1

# 3. Stale vsc-* images: tagged, so standard prune never touches them.
#    Remove those >30 days old and not referenced by any container.
log "Checking for stale vsc-* images older than 30 days..."
CUTOFF=""
CUTOFF=$(date -d '30 days ago' '+%Y-%m-%dT%H:%M:%S' 2>/dev/null) \
    || CUTOFF=$(date -v-30d '+%Y-%m-%dT%H:%M:%S' 2>/dev/null) \
    || true

if [[ -n "$CUTOFF" ]]; then
    REFERENCED_IMAGES=$(docker ps -a --format '{{.Image}}' | sort -u)

    while IFS= read -r line; do
        IMAGE_ID=$(echo "$line" | awk '{print $1}')
        CREATED=$(echo "$line" | awk '{print $2}')
        REPO_TAG=$(echo "$line" | awk '{print $3}')

        [[ -z "$IMAGE_ID" ]] && continue
        [[ "$CREATED" > "$CUTOFF" ]] && continue

        if echo "$REFERENCED_IMAGES" | grep -qF "$REPO_TAG"; then
            log "  Skipping $REPO_TAG (still referenced by a container)"
            continue
        fi
        if echo "$REFERENCED_IMAGES" | grep -qF "$IMAGE_ID"; then
            log "  Skipping $REPO_TAG (image ID referenced by a container)"
            continue
        fi

        log "  Removing stale image: $REPO_TAG (created $CREATED)"
        docker rmi "$IMAGE_ID" 2>&1 || true
    done < <(docker images --format '{{.ID}} {{.CreatedAt}} {{.Repository}}:{{.Tag}}' \
             | grep 'vsc-' || true)
else
    log "  Could not compute date cutoff — skipping vsc-* cleanup"
fi

# 4. Build cache older than 7 days — keeps recent layers for fast rebuilds
log "Pruning build cache older than 7 days..."
docker builder prune -f --filter "until=168h" 2>&1 | tail -1

log "Cleanup complete"

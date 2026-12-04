#!/usr/bin/env bash

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

# Log to stderr so MCP stdio protocol isn't polluted
log() { echo "$@" >&2; }

HEALTH_URL="http://localhost:8088/health"
MAX_AGE_DAYS="${SEARXNG_MAX_IMAGE_AGE_DAYS:-14}"

wait_ready() {
  local i
  for i in $(seq 1 30); do
    if curl -s "$HEALTH_URL" > /dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

# Keep the local image fresh: if it is older than MAX_AGE_DAYS, pull the
# latest release and recreate the container. If the new image fails the
# health check, roll back to the tagged backup image.
if docker image inspect searxng/searxng:latest >/dev/null 2>&1; then
  created="$(docker image inspect searxng/searxng:latest --format '{{.Created}}' 2>/dev/null)"
  created_epoch="$(date -d "$created" +%s 2>/dev/null || true)"
  age_days=$(( ( $(date +%s) - ${created_epoch:-0} ) / 86400 ))
  if [ -n "$created_epoch" ] && [ "$age_days" -gt "$MAX_AGE_DAYS" ]; then
    log "SearXNG image is ${age_days} days old (> ${MAX_AGE_DAYS}); pulling latest..."
    backup_tag="searxng/searxng:backup-$(date +%Y%m%d%H%M%S)"
    docker tag searxng/searxng:latest "$backup_tag"
    if docker compose pull && docker compose up -d && wait_ready; then
      log "SearXNG updated to the latest image."
    else
      log "Warning: new image failed to start healthy; rolling back to $backup_tag"
      docker tag "$backup_tag" searxng/searxng:latest
      docker compose up -d --force-recreate
      wait_ready || log "Warning: rollback also failed health check; run: docker compose logs"
    fi
  fi
else
  log "No local SearXNG image found; pulling..."
  docker compose pull || log "Warning: docker compose pull failed"
fi

# Try to start SearXNG if not already running
if curl -s "$HEALTH_URL" > /dev/null 2>&1; then
  log "SearXNG is already running."
else
  log "Starting SearXNG container..."
  if ! docker compose up -d >&2; then
    log "Warning: Failed to start SearXNG via Docker."
    log "Start manually: docker compose up -d"
  fi

  # Wait for SearXNG to be ready
  log "Waiting for SearXNG to be ready on port 8088..."
  if ! wait_ready; then
    log "Warning: SearXNG did not become ready in 30 seconds."
    log "Check with: docker compose logs"
  fi
fi

log "Starting MCP server..."
exec uv run web-search-mcp

#!/usr/bin/env bash
set -euo pipefail

# Lightweight startup timing — logged to CloudWatch so slow-boot causes are visible without
# needing another debug cycle if this ever regresses again.
_t0=$(date +%s)
_mark() { echo "==> [timing] $1: $(( $(date +%s) - _t0 ))s elapsed"; }

OPENCLAW_DIR="${HOME}/.openclaw"
STATE_PREFIX="openclaw-state"
FORUM_POSTS_FILE="/app/data/forum-posts.jsonl"

if [ -n "${STATE_BUCKET:-}" ]; then
  # Restore OpenClaw state (agent memory, cron schedules)
  echo "==> Restoring OpenClaw state from s3://${STATE_BUCKET}/${STATE_PREFIX}/"
  aws s3 sync "s3://${STATE_BUCKET}/${STATE_PREFIX}/" "${OPENCLAW_DIR}/" --quiet || true
  _mark "state restore done"

  mkdir -p /app/data
  echo "==> Restoring forum-posts log from s3://${STATE_BUCKET}/forum-posts.jsonl"
  aws s3 cp "s3://${STATE_BUCKET}/forum-posts.jsonl" "${FORUM_POSTS_FILE}" --quiet 2>/dev/null || true
  _mark "forum-posts restore done"
fi

mkdir -p "${OPENCLAW_DIR}"
OPENCLAW_CONFIG="${OPENCLAW_DIR}/openclaw.json"

if [ -f "${OPENCLAW_CONFIG}" ]; then
  # Config restored from S3 — patch deployment-owned fields; leave agent-set fields (e.g. memorySearch) intact.
  # Auth token is supplied via the OPENCLAW_GATEWAY_TOKEN env var (OpenClaw reads it directly per
  # docs.openclaw.ai/gateway's auth precedence table), so it's not written into this config file.
  jq --arg chatid "${TELEGRAM_CHAT_ID}" \
    '.channels.telegram.allowFrom = [$chatid]
     | .agents.defaults.model.primary = "anthropic/claude-haiku-4-5"
     | .gateway.mode = "local"
     | .gateway.http.endpoints.chatCompletions.enabled = true' \
    "${OPENCLAW_CONFIG}" > /tmp/openclaw.json && mv /tmp/openclaw.json "${OPENCLAW_CONFIG}"
  _mark "config patched (restored path)"
else
  # First start — write default config
  cat > "${OPENCLAW_CONFIG}" <<EOF
{
  "gateway": {
    "mode": "local",
    "http": { "endpoints": { "chatCompletions": { "enabled": true } } }
  },
  "channels": {
    "telegram": {
      "enabled": true,
      "dmPolicy": "allowlist",
      "allowFrom": ["${TELEGRAM_CHAT_ID}"]
    }
  },
  "agents": {
    "defaults": {
      "model": { "primary": "anthropic/claude-haiku-4-5" }
    }
  }
}
EOF
  _mark "config written (first-start path)"
fi

# Register Telegram channel (secondary channel — the React frontend is the primary interface)
openclaw channels add \
  --channel telegram \
  --token "${TELEGRAM_BOT_TOKEN}" \
  2>/dev/null || true
_mark "telegram channel added"

# Groq's plugin is baked into the image at build time (see Dockerfile) rather than installed
# here on every boot — that download was slow/variable enough to blow past the ALB health
# check's unhealthy threshold before the gateway even started listening.

# Register skills with OpenClaw (--force updates if already installed)
for skill in medical-records forum-post-approval; do
  openclaw skills install --force "/app/skills/${skill}" 2>/dev/null || \
    openclaw skills install "/app/skills/${skill}" 2>/dev/null || true
done
_mark "skills installed"

_sync_state() {
  if [ -n "${STATE_BUCKET:-}" ]; then
    aws s3 sync "${OPENCLAW_DIR}/" "s3://${STATE_BUCKET}/${STATE_PREFIX}/" --quiet || true
    [ -f "${FORUM_POSTS_FILE}" ] && \
      aws s3 cp "${FORUM_POSTS_FILE}" "s3://${STATE_BUCKET}/forum-posts.jsonl" --quiet || true
  fi
}
# Medical records deliberately do NOT go through this sync loop — the S3-backed store
# (src/health-store/s3-store.ts) writes one object per record directly to S3 on every
# store/get call, the same way job-scout's S3StateStore talks to S3 directly.

# Background periodic sync to S3 every 5 minutes
if [ -n "${STATE_BUCKET:-}" ]; then
  ( while true; do sleep 300; _sync_state; done ) &
fi

# Graceful shutdown: sync state to S3 on SIGTERM before OpenClaw exits
_shutdown() {
  echo "==> SIGTERM received — syncing state to S3..."
  _sync_state
  kill "${OPENCLAW_PID}" 2>/dev/null || true
  wait "${OPENCLAW_PID}" 2>/dev/null || true
}
trap _shutdown SIGTERM SIGINT

# Start OpenClaw daemon (backgrounded so the trap above can fire).
# --bind only accepts an enum ("loopback"|"lan"|"tailnet"|"auto"|"custom") — a literal IP like
# "0.0.0.0" is rejected outright ("Invalid --bind"), confirmed the hard way against a live
# deploy. "lan" binds to the container's network interface explicitly, without relying on
# "auto"'s container-detection heuristic (which may or may not recognize ECS Fargate).
# OPENCLAW_GATEWAY_TOKEN (env var, set by ECS/docker-compose) supplies the bearer token auth.
_mark "about to exec openclaw gateway run"
openclaw gateway run --port "${OPENCLAW_GATEWAY_PORT:-18789}" --bind lan &
OPENCLAW_PID=$!
wait "${OPENCLAW_PID}"

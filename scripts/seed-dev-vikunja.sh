#!/usr/bin/env bash
# Seed the local dev Vikunja with sample projects, labels, and tasks.
# Safe to run more than once: registering an existing user is a no-op, but each run creates the projects and tasks again.
# For a clean slate, run scripts/reset-dev-vikunja.sh first.
#
# Refuses to run against anything other than localhost by default. Override with VIKUNJA_URL only if you know what you're doing.
#
# Talks to the v2 API, like the app: creates are POST, and a task update is a
# PATCH carrying only the fields that change.

set -euo pipefail

VIKUNJA_URL="${VIKUNJA_URL:-http://localhost:3456}"
USERNAME="${VIKUNJA_USER:-devuser}"
PASSWORD="${VIKUNJA_PASSWORD:-devpassword}"
EMAIL="${VIKUNJA_EMAIL:-devuser@dev.local}"

# Safety: only allow localhost / 127.0.0.1 unless explicitly overridden
if [[ "$VIKUNJA_URL" != http://localhost:* && "$VIKUNJA_URL" != http://127.0.0.1:* ]]; then
  if [[ "${ALLOW_NON_LOCAL:-}" != "1" ]]; then
    echo "Refusing to seed against $VIKUNJA_URL (not localhost). Set ALLOW_NON_LOCAL=1 to override." >&2
    exit 1
  fi
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "jq is required. Install with: brew install jq" >&2
  exit 1
fi

API="$VIKUNJA_URL/api/v2"

echo "→ Seeding $VIKUNJA_URL"

# Wait for Vikunja to be ready
for i in {1..30}; do
  if curl -fsS "$API/info" >/dev/null 2>&1; then
    break
  fi
  if [ "$i" = "30" ]; then
    echo "Vikunja never became ready at $VIKUNJA_URL. Is it running?" >&2
    exit 1
  fi
  sleep 1
done

# Register user (ignore failure: the user may already exist)
curl -fsS -X POST "$API/register" \
  -H 'Content-Type: application/json' \
  -d "{\"username\":\"$USERNAME\",\"password\":\"$PASSWORD\",\"email\":\"$EMAIL\"}" \
  >/dev/null 2>&1 || true

# Log in
TOKEN=$(curl -fsS -X POST "$API/login" \
  -H 'Content-Type: application/json' \
  -d "{\"username\":\"$USERNAME\",\"password\":\"$PASSWORD\"}" | jq -r .token)

if [ -z "$TOKEN" ] || [ "$TOKEN" = "null" ]; then
  echo "Login failed for $USERNAME. If you reset the volume, the user may need registering again: re-run this script." >&2
  exit 1
fi

auth=(-H "Authorization: Bearer $TOKEN")

create_project() {
  local title="$1" desc="$2"
  curl -fsS -X POST "$API/projects" "${auth[@]}" \
    -H 'Content-Type: application/json' \
    -d "{\"title\":\"$title\",\"description\":\"$desc\"}" | jq -r .id
}

create_task() {
  local project_id="$1" body="$2"
  curl -fsS -X POST "$API/projects/$project_id/tasks" "${auth[@]}" \
    -H 'Content-Type: application/json' \
    -d "$body" | jq -r .id
}

create_label() {
  local title="$1" color="$2"
  curl -fsS -X POST "$API/labels" "${auth[@]}" \
    -H 'Content-Type: application/json' \
    -d "{\"title\":\"$title\",\"hex_color\":\"$color\"}" | jq -r .id
}

complete_task() {
  # A merge patch: every field left out of the body is kept.
  local task_id="$1"
  curl -fsS -X PATCH "$API/tasks/$task_id" "${auth[@]}" \
    -H 'Content-Type: application/json' \
    -d '{"done":true}' >/dev/null
}

echo "→ Creating projects"
WORK=$(create_project "Work" "Day job tasks")
HOME=$(create_project "Home" "Personal stuff")
SIDE=$(create_project "Side projects" "Tinkering")

echo "→ Creating labels"
URGENT=$(create_label "urgent" "ff4d4f")
WAITING=$(create_label "waiting" "fadb14")
DEEP=$(create_label "deep-work" "1890ff")

echo "→ Creating tasks"
# Mix of: due dates, priorities, descriptions, and completed tasks for testing filters/history.
TOMORROW=$(date -u -v+1d +"%Y-%m-%dT09:00:00Z" 2>/dev/null || date -u -d "+1 day" +"%Y-%m-%dT09:00:00Z")
NEXT_WEEK=$(date -u -v+7d +"%Y-%m-%dT09:00:00Z" 2>/dev/null || date -u -d "+7 days" +"%Y-%m-%dT09:00:00Z")
YESTERDAY=$(date -u -v-1d +"%Y-%m-%dT09:00:00Z" 2>/dev/null || date -u -d "-1 day" +"%Y-%m-%dT09:00:00Z")

create_task "$WORK" "{\"title\":\"Write quarterly report\",\"priority\":3,\"due_date\":\"$TOMORROW\",\"description\":\"Focus on Q1 wins and Q2 plan.\"}" >/dev/null
create_task "$WORK" "{\"title\":\"Review PR #847\",\"priority\":2,\"due_date\":\"$TOMORROW\"}" >/dev/null
create_task "$WORK" "{\"title\":\"1:1 prep: manager\",\"priority\":2,\"due_date\":\"$NEXT_WEEK\"}" >/dev/null
DONE_ID=$(create_task "$WORK" "{\"title\":\"Send invoice: March\",\"priority\":1,\"due_date\":\"$YESTERDAY\"}")
complete_task "$DONE_ID"

create_task "$HOME" "{\"title\":\"Book dentist\",\"priority\":1}" >/dev/null
create_task "$HOME" "{\"title\":\"Renew passport\",\"priority\":4,\"due_date\":\"$NEXT_WEEK\",\"description\":\"Photos already in the Drive folder.\"}" >/dev/null

create_task "$SIDE" "{\"title\":\"Try the focus-time outbox (#62)\",\"priority\":2,\"description\":\"Local SwiftData → homelab service.\"}" >/dev/null
create_task "$SIDE" "{\"title\":\"Polish onboarding copy\",\"priority\":1}" >/dev/null

echo ""
echo "✓ Done."
echo ""
echo "  URL:      $VIKUNJA_URL"
echo "  Web UI:   $VIKUNJA_URL"
echo "  Login:    $USERNAME / $PASSWORD"
echo ""
echo "Point mDone at $VIKUNJA_URL in the login screen."

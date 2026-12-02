#!/usr/bin/env bash
# Jira gate for the API regression workflow.
#
# Decides whether the regression should run: it runs only when Jira has at least one
# issue matching JIRA_JQL. Writes the found issues (with links) to the job summary.
#
# Inputs (env):
#   JIRA_BASE_URL     e.g. https://example.atlassian.net
#   JIRA_EMAIL        Atlassian account email (secret)
#   JIRA_API_TOKEN    Atlassian API token (secret)
#   JIRA_JQL          JQL to search
#   GITHUB_OUTPUT     set by GitHub Actions (outputs: should_run, issue_count)
#   GITHUB_STEP_SUMMARY  set by GitHub Actions (markdown summary)
#
# Fails (exit 1) with an explicit ::error:: when secrets are missing, when the
# credentials do not produce a real authenticated session, or when the search fails.
set -euo pipefail

: "${GITHUB_OUTPUT:=/dev/null}"
: "${GITHUB_STEP_SUMMARY:=/dev/stdout}"
BASE="${JIRA_BASE_URL%/}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() {
  echo "::error title=Jira gate::$1"
  {
    echo "## ❌ Jira gate failed"
    echo
    echo "$1"
  } >> "$GITHUB_STEP_SUMMARY"
  exit 1
}

# --- 1. Secrets must be present: a scheduled run must not be skipped silently. ---
missing=()
[ -n "${JIRA_EMAIL:-}" ] || missing+=("JIRA_EMAIL")
[ -n "${JIRA_API_TOKEN:-}" ] || missing+=("JIRA_API_TOKEN")
if [ "${#missing[@]}" -gt 0 ]; then
  fail "Missing repository secret(s): ${missing[*]}. Add them in Settings → Secrets and variables → Actions (see README)."
fi
[ -n "$BASE" ] || fail "JIRA_BASE_URL is not set."
[ -n "${JIRA_JQL:-}" ] || fail "JIRA_JQL is not set."

# curl wrapper: writes body to $1, headers to $1.headers, prints HTTP status.
jira() {
  local out="$1"; shift
  curl -sS --max-time 30 \
    -u "${JIRA_EMAIL}:${JIRA_API_TOKEN}" \
    -H 'Accept: application/json' \
    -D "${out}.headers" -o "$out" -w '%{http_code}' \
    "$@" || true
}

login_reason() {
  # Jira reports failed basic auth in this header even when it answers anonymously with 200.
  grep -i '^x-seraph-loginreason:' "$1.headers" | tail -1 | cut -d: -f2- | tr -d ' \r' || true
}

# --- 2. Prove the credentials give a real authenticated session. ---
code="$(jira "$TMP/myself.json" "$BASE/rest/api/3/myself")"
reason="$(login_reason "$TMP/myself.json")"
if [ "$code" != "200" ]; then
  fail "Authentication check GET /rest/api/3/myself returned HTTP $code${reason:+ (X-Seraph-LoginReason: $reason)}. Check JIRA_EMAIL and JIRA_API_TOKEN."
fi
case "$reason" in
  *FAILED*|*DENIED*) fail "Jira answered /myself but rejected the credentials (X-Seraph-LoginReason: $reason).";;
esac
account_id="$(jq -r '.accountId // empty' "$TMP/myself.json" 2>/dev/null || true)"
account_type="$(jq -r '.accountType // empty' "$TMP/myself.json" 2>/dev/null || true)"
active="$(jq -r '.active // empty' "$TMP/myself.json" 2>/dev/null || true)"
if [ -z "$account_id" ] || [ "$active" != "true" ]; then
  fail "GET /rest/api/3/myself did not return an active account (accountId='${account_id}', active='${active}'). This is not a real login — Jira may be answering anonymously."
fi
display_name="$(jq -r '.displayName // "unknown"' "$TMP/myself.json")"
echo "Authenticated to Jira as ${display_name} (accountType=${account_type}, accountId=${account_id})"

# --- 3. Search with the enhanced JQL endpoint (all pages). ---
: > "$TMP/issues.jsonl"
token=""
page=0
while :; do
  page=$((page + 1))
  body="$(jq -n --arg jql "$JIRA_JQL" --arg token "$token" \
    '{jql: $jql, fields: ["summary", "status", "issuetype"], maxResults: 100}
     + (if $token == "" then {} else {nextPageToken: $token} end)')"
  code="$(jira "$TMP/search.json" -X POST -H 'Content-Type: application/json' \
    --data "$body" "$BASE/rest/api/3/search/jql")"
  reason="$(login_reason "$TMP/search.json")"
  if [ "$code" != "200" ]; then
    msg="$(jq -r '[.errorMessages[]?, (.errors // {} | to_entries[] | "\(.key): \(.value)")] | join("; ")' "$TMP/search.json" 2>/dev/null || true)"
    fail "Search POST /rest/api/3/search/jql returned HTTP $code. ${msg}"
  fi
  case "$reason" in
    *FAILED*|*DENIED*) fail "Search ran without a valid login (X-Seraph-LoginReason: $reason) — results would be anonymous.";;
  esac
  jq -c '.issues[]?' "$TMP/search.json" >> "$TMP/issues.jsonl"
  token="$(jq -r '.nextPageToken // empty' "$TMP/search.json")"
  is_last="$(jq -r 'if has("isLast") then .isLast else true end' "$TMP/search.json")"
  if [ "$is_last" = "true" ] || [ -z "$token" ] || [ "$page" -ge 20 ]; then break; fi
done

count="$(wc -l < "$TMP/issues.jsonl" | tr -d ' ')"
should_run=false
[ "$count" -gt 0 ] && should_run=true
echo "should_run=${should_run}" >> "$GITHUB_OUTPUT"
echo "issue_count=${count}" >> "$GITHUB_OUTPUT"

# --- 4. Job summary. ---
{
  echo "## Jira gate"
  echo
  echo "- Jira: ${BASE} (authenticated as **${display_name}**)"
  echo "- JQL: \`${JIRA_JQL}\`"
  echo "- Found: **${count}** ticket(s)"
  echo
  if [ "$count" -gt 0 ]; then
    echo "| Ticket | Type | Status | Summary |"
    echo "|---|---|---|---|"
    jq -r --arg base "$BASE" \
      '"| [\(.key)](\($base)/browse/\(.key)) | \(.fields.issuetype.name // "") | \(.fields.status.name // "") | \((.fields.summary // "") | gsub("\\|"; "\\|")) |"' \
      "$TMP/issues.jsonl"
    echo
    echo "➡️ Regression **will run**."
  else
    echo "➡️ No matching tickets — regression **skipped** for this run."
  fi
} >> "$GITHUB_STEP_SUMMARY"

echo "Jira gate: ${count} ticket(s) found, should_run=${should_run}"

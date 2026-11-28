#!/usr/bin/env bash
#
# verify-console.sh — end-to-end check of the /api/* proxy routes.
#
# Submits four pay events for a throwaway worker through the apex domain,
# then polls the three read endpoints until they answer. Exits non-zero on
# the first failure, so it is safe to run unattended.
#
# Usage:
#   bash verify-console.sh                          # against www.payroll-credit.com
#   BASE=http://localhost bash verify-console.sh    # against the local stack
#
set -uo pipefail

# www is the canonical host. The bare apex 301-redirects here, and the static
# page checks below expect 200 rather than 301, so the default must be www.
BASE="${BASE:-https://www.payroll-credit.com}"
USER_ID="verify-$(date +%s)-thinfile"
TIMEOUT_S=40
POLL_S=2

pass=0
fail=0

say()  { printf '%s\n' "$*"; }
ok()   { printf '  \033[32mok\033[0m    %s\n' "$*"; pass=$((pass + 1)); }
bad()  { printf '  \033[31mFAIL\033[0m  %s\n' "$*"; fail=$((fail + 1)); }

jget() {
  # jget <json> <key>  — prints the first string value for <key>, or nothing.
  #
  # Deliberately depends on nothing but grep and sed. An earlier version used
  # python3, which Git Bash on Windows does not ship: the call failed silently
  # and every field came back empty, which reads as a broken pipeline rather
  # than a broken script. jq is not assumed either, for the same reason.
  #
  # Only string values are handled, which covers every key this script reads.
  printf '%s' "$1" | tr -d '\r\n' \
    | grep -o "\"$2\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" \
    | head -1 \
    | sed 's/.*:[[:space:]]*"//; s/"$//'
}

say ""
say "Base URL : $BASE"
say "Worker   : $USER_ID"
say ""

# ---------------------------------------------------------------- 1. pages
say "Static pages"
for p in "/" "/console/"; do
  # No -f: with it, curl exits non-zero on 4xx and prints nothing, so a 404
  # would be reported as "no response" — which is the one thing we need to tell
  # apart from a 404 while testing locally.
  code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 "$BASE$p" 2>/dev/null)
  if [ "$code" = "200" ]; then ok "GET $p -> 200"; else bad "GET $p -> ${code:-no response}"; fi
done

# ------------------------------------------------------------- 2. ingestion
say ""
say "Submitting four pay events through /api/events"
i=0
for period in "2026-04-01 2026-04-15" "2026-05-01 2026-05-15" \
              "2026-05-16 2026-05-31" "2026-06-01 2026-06-15"; do
  i=$((i + 1))
  set -- $period
  body=$(printf '{"userId":"%s","employerName":"Verify Script Co",
                  "payPeriodStart":"%s","payPeriodEnd":"%s",
                  "grossPay":2800.00,"netPay":2200.00,
                  "payFrequency":"BIWEEKLY","sourceProvider":"Rippling"}' \
                  "$USER_ID" "$1" "$2")
  code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 20 \
           -X POST "$BASE/api/events" \
           -H 'Content-Type: application/json' \
           --data-binary "$body" 2>/dev/null)
  if [ "$code" = "202" ] || [ "$code" = "200" ]; then
    ok "event $i -> $code"
  else
    bad "event $i -> ${code:-no response}"
  fi
done

# ----------------------------------------------------------------- 3. reads
poll() {
  # poll <label> <path> <key-to-report>
  local label="$1" path="$2" key="$3"
  local waited=0 code resp
  while [ "$waited" -lt "$TIMEOUT_S" ]; do
    resp=$(curl -sS --max-time 15 -w $'\n%{http_code}' "$BASE$path" 2>/dev/null)
    code="${resp##*$'\n'}"
    resp="${resp%$'\n'*}"
    if [ "$code" = "200" ]; then
      printf '  \033[32mok\033[0m    %s -> 200 after %ss  (%s=%s)\n' \
        "$label" "$waited" "$key" "$(jget "$resp" "$key")"
      pass=$((pass + 1))
      LAST_BODY="$resp"
      return 0
    fi
    sleep "$POLL_S"
    waited=$((waited + POLL_S))
  done
  bad "$label -> no 200 within ${TIMEOUT_S}s (last status ${code:-none})"
  LAST_BODY=""
  return 1
}

say ""
say "Polling read endpoints (timeout ${TIMEOUT_S}s each)"
poll "income  " "/api/income/$USER_ID"   "incomeStabilityLabel"
poll "decision" "/api/decision/$USER_ID" "decision"
decision_body="$LAST_BODY"
poll "profile " "/api/profile/$USER_ID"  "thinFileClassification"
profile_body="$LAST_BODY"

# ---------------------------------------------------------- 4. assertions
say ""
say "Checks that matter for the demo"

reasoning=$(jget "$decision_body" "reasoning")
if [ -n "$reasoning" ]; then
  ok "decision carries a stored reason"
  say "        \"$reasoning\""
else
  bad "decision has no reasoning field — the console's main panel will be empty"
fi

cls=$(jget "$profile_body" "thinFileClassification")
if [ "$cls" = "THIN_FILE" ]; then
  ok "thin-file path exercised (classification THIN_FILE)"
else
  bad "expected THIN_FILE for a -thinfile worker, got '${cls:-nothing}'"
fi

# -------------------------------------------------------------- 5. summary
say ""
if [ "$fail" -eq 0 ]; then
  printf '\033[32m%s checks passed.\033[0m The console at %s/console/ is ready.\n\n' \
    "$pass" "$BASE"
  exit 0
else
  printf '\033[31m%s passed, %s failed.\033[0m\n\n' "$pass" "$fail"
  exit 1
fi

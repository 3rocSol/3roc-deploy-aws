#!/usr/bin/env bash
# ══════════════════════════════════════════════════════════════════════════════
# 3ROC Desk — AWS Health Check (Linux / macOS)
# ══════════════════════════════════════════════════════════════════════════════
set -euo pipefail

PLATFORM_URL=""
QUIET=0

# Parse args
while [[ $# -gt 0 ]]; do
    case "$1" in
        --url)    PLATFORM_URL="$2"; shift 2 ;;
        --quiet)  QUIET=1; shift ;;
        *)        shift ;;
    esac
done

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; WHITE='\033[1;37m'; RESET='\033[0m'

PASS=0; FAIL=0; WARN=0
START_TIME=$(date +%s)

pass() { echo -e "  ${GREEN}[PASS]${RESET} $1 ${WHITE}($2)${RESET}"; ((PASS++)); }
fail() { echo -e "  ${RED}[FAIL]${RESET} $1\n         Reason: $2\n         Fix:    $3"; ((FAIL++)); }
warn() { echo -e "  ${YELLOW}[WARN]${RESET} $1 — $2"; ((WARN++)); }

check_http() {
    local name="$1" url="$2" fix="${3:-}"
    local resp
    if resp=$(curl -sf --max-time 15 -w '\n%{http_code}' "$url" 2>/dev/null); then
        local body  http_code
        body=$(echo "$resp" | head -n -1)
        http_code=$(echo "$resp" | tail -n1)
        if [[ "$http_code" == "200" ]]; then
            local status
            status=$(echo "$body" | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('status','ok'))" 2>/dev/null || echo "ok")
            pass "$name" "$status"
        else
            fail "$name" "HTTP $http_code" "$fix"
        fi
    else
        fail "$name" "connection failed" "$fix"
    fi
}

if [[ $QUIET -eq 0 ]]; then
    clear
    echo -e "${CYAN}  3ROC Desk — AWS Health Check${RESET}"
    echo -e "${CYAN}  ═══════════════════════════════════════════${RESET}\n"
fi

if [[ -z "$PLATFORM_URL" ]]; then
    read -rp "Platform URL: " PLATFORM_URL
fi
PLATFORM_URL="${PLATFORM_URL%/}"

echo -e "  Checking: ${WHITE}$PLATFORM_URL${RESET}"
echo -e "  Time:     $(date '+%H:%M:%S')\n"

# ── 1. Microservices ──────────────────────────────────────────────────────────
echo -e "  ┌── Microservices ──────────────────────────────────┐"
check_http "API Gateway"           "$PLATFORM_URL/health"                  "aws logs tail /3roc/<slug>/api-gateway --follow"
check_http "Auth Service"          "$PLATFORM_URL/api/auth/health"         "aws logs tail /3roc/<slug>/auth-service --follow"
check_http "Ticket Service"        "$PLATFORM_URL/api/tickets/health"      "aws logs tail /3roc/<slug>/ticket-service --follow"
check_http "SLA Service"           "$PLATFORM_URL/api/sla/health"          "aws logs tail /3roc/<slug>/sla-service --follow"
check_http "Notification Service"  "$PLATFORM_URL/api/notifications/health" "aws logs tail /3roc/<slug>/notification-service --follow"
check_http "AI Service"            "$PLATFORM_URL/api/ai/health"           "aws logs tail /3roc/<slug>/ai-service --follow"
check_http "KB Service"            "$PLATFORM_URL/api/kb/health"           "aws logs tail /3roc/<slug>/kb-service --follow"
check_http "Project Service"       "$PLATFORM_URL/api/projects/health"     "aws logs tail /3roc/<slug>/project-service --follow"
check_http "Billing Service"       "$PLATFORM_URL/api/billing/health"      "aws logs tail /3roc/<slug>/billing-service --follow"
check_http "Report Service"        "$PLATFORM_URL/api/reports/health"      "aws logs tail /3roc/<slug>/report-service --follow"
check_http "File Service"          "$PLATFORM_URL/api/files/health"        "aws logs tail /3roc/<slug>/file-service --follow"
check_http "Admin Service"         "$PLATFORM_URL/api/admin/health"        "aws logs tail /3roc/<slug>/admin-service --follow"
echo -e "  └───────────────────────────────────────────────────┘\n"

# ── 2. Frontend ───────────────────────────────────────────────────────────────
echo -e "  ┌── Frontend ────────────────────────────────────────┐"
check_http "Next.js Frontend" "$PLATFORM_URL" "aws logs tail /3roc/<slug>/web --follow"
echo -e "  └───────────────────────────────────────────────────┘\n"

# ── 3. Infrastructure ─────────────────────────────────────────────────────────
echo -e "  ┌── Infrastructure ──────────────────────────────────┐"
check_http "Database (RDS PostgreSQL)"   "$PLATFORM_URL/api/admin/health/database" \
    "Check Secrets Manager /3roc/<slug>/database-url and RDS SG on port 5432"
check_http "Cache (ElastiCache Redis)"  "$PLATFORM_URL/api/admin/health/redis" \
    "Check Secrets Manager /3roc/<slug>/redis-url and ElastiCache SG on port 6379"
check_http "Storage (Amazon S3)"        "$PLATFORM_URL/api/admin/health/storage" \
    "Verify ECS task role has s3:GetObject/PutObject and bucket exists"
echo -e "  └───────────────────────────────────────────────────┘\n"

# ── 4. Licence ────────────────────────────────────────────────────────────────
echo -e "  ┌── Licence & Security ──────────────────────────────┐"
LICENCE_RESP=$(curl -sf --max-time 15 "$PLATFORM_URL/api/licence/status" 2>/dev/null || echo '{}')
LICENCE_STATUS=$(echo "$LICENCE_RESP" | python3 -c "import sys,json; print(json.load(sys.stdin).get('status','UNKNOWN'))" 2>/dev/null || echo "UNKNOWN")

case "$LICENCE_STATUS" in
    VALID)         pass "Licence" "valid" ;;
    EXPIRING_SOON) warn "Licence" "expiring soon — renew at licence@3roc.co.uk" ;;
    GRACE_PERIOD)  warn "Licence" "grace period — renew IMMEDIATELY at licence@3roc.co.uk" ;;
    SUSPENDED)     fail "Licence" "SUSPENDED" "Contact support@3roc.co.uk immediately" ;;
    *)             warn "Licence" "status: $LICENCE_STATUS — check PLATFORM_LICENCE_KEY in Secrets Manager" ;;
esac
echo -e "  └───────────────────────────────────────────────────┘\n"

# ── Summary ───────────────────────────────────────────────────────────────────
END_TIME=$(date +%s)
DURATION=$((END_TIME - START_TIME))
TOTAL=$((PASS + FAIL + WARN))

if [[ $FAIL -gt 0 ]]; then
    COLOUR="$RED"
elif [[ $WARN -gt 0 ]]; then
    COLOUR="$YELLOW"
else
    COLOUR="$GREEN"
fi

LINE="══════════════════════════════════════════════════════"
echo -e "${COLOUR}${LINE}${RESET}"
echo -e "${COLOUR}  Health Check Complete  (${DURATION}s)${RESET}"
echo -e "${COLOUR}  ${PASS}/${TOTAL} passed   ${FAIL} failed   ${WARN} warnings${RESET}"
echo -e "${COLOUR}${LINE}${RESET}\n"

[[ $FAIL -eq 0 ]] || { echo -e "  For troubleshooting: docs/AWS-DEPLOYMENT.md\n"; exit 1; }
exit 0

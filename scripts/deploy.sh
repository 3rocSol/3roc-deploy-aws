#!/usr/bin/env bash
# ══════════════════════════════════════════════════════════════════════════════
# 3ROC Desk — AWS Deployment Script (Linux / macOS)
# ══════════════════════════════════════════════════════════════════════════════
set -euo pipefail

VERSION="1.0.0"
REGION="${REGION:-eu-west-2}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"

# ── Colours ───────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; WHITE='\033[1;37m'; RESET='\033[0m'

ok()   { echo -e "  ${GREEN}✓${RESET} $1"; }
warn() { echo -e "  ${YELLOW}⚠${RESET} $1"; }
fail() { echo -e "  ${RED}✗${RESET} $1"; exit 1; }
step() {
    echo -e "\n${CYAN}══════════════════════════════════════════════════════════${RESET}"
    echo -e "${CYAN}  $1${RESET}"
    echo -e "${CYAN}══════════════════════════════════════════════════════════${RESET}\n"
}

# ── Banner ────────────────────────────────────────────────────────────────────
clear
echo -e "${CYAN}"
cat << 'EOF'
  ____  ____   ___   ____   ____            _
 |___ \|  _ \ / _ \ / ___| |  _ \  ___  ___| | __
   __) | |_) | | | | |     | | | |/ _ \/ __| |/ /
  / __/|  _ <| |_| | |___  | |_| |  __/\__ \   <
 |_____|_| \_\\___/ \____| |____/ \___||___/_|\_\

 AWS Deployment Script  —  v1.0.0
EOF
echo -e "${RESET}"
echo -e " Deploy a complete 3ROC Desk instance to AWS in under 30 minutes.\n"

# ── Step 1: Prerequisites ─────────────────────────────────────────────────────
step "Step 1: Checking Prerequisites"

command -v aws    &>/dev/null || fail "AWS CLI not installed. See: https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html"
command -v docker &>/dev/null || fail "Docker not installed. See: https://docs.docker.com/get-docker/"
command -v openssl &>/dev/null || fail "openssl not found. Install: brew install openssl (macOS) or apt install openssl (Ubuntu)"
ok "AWS CLI found"
ok "Docker found"
ok "openssl found"

# Check AWS credentials
if ! CALLER_IDENTITY=$(aws sts get-caller-identity --output json 2>/dev/null); then
    warn "AWS CLI not configured. Launching 'aws configure'..."
    aws configure
    CALLER_IDENTITY=$(aws sts get-caller-identity --output json)
fi

ACCOUNT_ID=$(echo "$CALLER_IDENTITY" | python3 -c "import sys,json; print(json.load(sys.stdin)['Account'])")
AWS_ARN=$(echo "$CALLER_IDENTITY"    | python3 -c "import sys,json; print(json.load(sys.stdin)['Arn'])")
ok "AWS account: $ACCOUNT_ID"
ok "IAM identity: $AWS_ARN"

export AWS_DEFAULT_REGION="$REGION"
aws configure set region "$REGION" 2>/dev/null || true
ok "Region: $REGION"

# ── Step 2: Gather parameters ─────────────────────────────────────────────────
step "Step 2: Configuration"

MSP_NAME="${MSP_NAME:-}"
MSP_SLUG="${MSP_SLUG:-}"
ADMIN_EMAIL="${ADMIN_EMAIL:-}"
LICENCE_KEY="${LICENCE_KEY:-}"

if [[ -z "$MSP_NAME" ]]; then
    read -rp "Your company / MSP full name (e.g. 'Acme IT Services'): " MSP_NAME
fi
if [[ -z "$MSP_SLUG" ]]; then
    SUGGESTED=$(echo "$MSP_NAME" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-' | sed 's/--*/-/g; s/^-//; s/-$//' | cut -c1-20)
    read -rp "Company slug — URL-safe, max 20 chars [${SUGGESTED}]: " MSP_SLUG
    MSP_SLUG="${MSP_SLUG:-$SUGGESTED}"
fi
if [[ -z "$ADMIN_EMAIL" ]]; then
    read -rp "Admin email address: " ADMIN_EMAIL
fi
if [[ -z "$LICENCE_KEY" ]]; then
    read -rp "3ROC licence key (from licence@3roc.co.uk): " LICENCE_KEY
fi

STACK_NAME="3roc-$MSP_SLUG"

echo ""
echo "  Deployment summary:"
echo "  ├─ Company:    $MSP_NAME"
echo "  ├─ Slug:       $MSP_SLUG"
echo "  ├─ Admin:      $ADMIN_EMAIL"
echo "  ├─ Stack:      $STACK_NAME"
echo "  ├─ Region:     $REGION"
echo "  └─ Account:    $ACCOUNT_ID"
echo ""

read -rp "Proceed with deployment? (Y/n): " CONFIRM
if [[ -n "$CONFIRM" && "${CONFIRM,,}" != "y" ]]; then
    echo "Deployment cancelled."
    exit 0
fi

# ── Step 3: Generate secrets ──────────────────────────────────────────────────
step "Step 3: Generating Secrets"

TMP_PRIV=$(mktemp); TMP_PUB=$(mktemp)
openssl genrsa -out "$TMP_PRIV" 4096 2>/dev/null
openssl rsa -in "$TMP_PRIV" -pubout -out "$TMP_PUB" 2>/dev/null
JWT_PRIVATE_KEY=$(awk '{printf "%s\\n", $0}' "$TMP_PRIV")
JWT_PUBLIC_KEY=$(awk '{printf "%s\\n", $0}' "$TMP_PUB")
rm -f "$TMP_PRIV" "$TMP_PUB"
ok "RSA-4096 JWT key pair generated"

COOKIE_SECRET=$(openssl rand -hex 32)
CSRF_SECRET=$(openssl rand -hex 32)
DB_PASSWORD=$(openssl rand -base64 18 | tr -d '=/+' | head -c 24)
ok "Cookie + CSRF secrets generated"
ok "Database password generated"

# ── Step 4: Upload CloudFormation template to S3 ──────────────────────────────
step "Step 4: Uploading CloudFormation Template"

CF_BUCKET="3roc-${MSP_SLUG}-cf-templates-${ACCOUNT_ID}"
echo "  Using S3 bucket: $CF_BUCKET"

if ! aws s3api head-bucket --bucket "$CF_BUCKET" 2>/dev/null; then
    echo "  Creating S3 bucket..."
    if [[ "$REGION" == "us-east-1" ]]; then
        aws s3api create-bucket --bucket "$CF_BUCKET" --region "$REGION" --output none
    else
        aws s3api create-bucket --bucket "$CF_BUCKET" --region "$REGION" \
            --create-bucket-configuration LocationConstraint="$REGION" --output none
    fi
    aws s3api put-bucket-versioning --bucket "$CF_BUCKET" \
        --versioning-configuration Status=Enabled --output none
    ok "S3 bucket created"
else
    ok "S3 bucket exists"
fi

TEMPLATE_KEY="cloudformation/main.yaml"
aws s3 cp "$REPO_DIR/cloudformation/main.yaml" "s3://$CF_BUCKET/$TEMPLATE_KEY" --output none
ok "CloudFormation template uploaded"
TEMPLATE_URL="https://$CF_BUCKET.s3.$REGION.amazonaws.com/$TEMPLATE_KEY"

# ── Step 5: Deploy CloudFormation Stack ───────────────────────────────────────
step "Step 5: Deploying AWS Infrastructure (15-25 minutes)"

DEPLOY_PARAMS=(
    "ParameterKey=MspName,ParameterValue=$MSP_NAME"
    "ParameterKey=MspSlug,ParameterValue=$MSP_SLUG"
    "ParameterKey=AdminEmail,ParameterValue=$ADMIN_EMAIL"
    "ParameterKey=LicenceKey,ParameterValue=$LICENCE_KEY"
    "ParameterKey=JwtPrivateKey,ParameterValue=$JWT_PRIVATE_KEY"
    "ParameterKey=JwtPublicKey,ParameterValue=$JWT_PUBLIC_KEY"
    "ParameterKey=CookieSecret,ParameterValue=$COOKIE_SECRET"
    "ParameterKey=CsrfSecret,ParameterValue=$CSRF_SECRET"
    "ParameterKey=DBPassword,ParameterValue=$DB_PASSWORD"
)

if aws cloudformation describe-stacks --stack-name "$STACK_NAME" --output none 2>/dev/null; then
    echo "  Updating existing stack '$STACK_NAME'..."
    if aws cloudformation update-stack \
        --stack-name "$STACK_NAME" \
        --template-url "$TEMPLATE_URL" \
        --parameters "${DEPLOY_PARAMS[@]}" \
        --capabilities CAPABILITY_NAMED_IAM \
        --output none 2>/dev/null; then
        echo "  Waiting for update to complete..."
        aws cloudformation wait stack-update-complete --stack-name "$STACK_NAME"
    else
        warn "No changes to deploy or update in progress"
    fi
else
    echo "  Creating new stack '$STACK_NAME'..."
    aws cloudformation create-stack \
        --stack-name "$STACK_NAME" \
        --template-url "$TEMPLATE_URL" \
        --parameters "${DEPLOY_PARAMS[@]}" \
        --capabilities CAPABILITY_NAMED_IAM \
        --on-failure ROLLBACK \
        --output none

    echo "  Waiting for stack creation (~15-25 min)..."
    aws cloudformation wait stack-create-complete --stack-name "$STACK_NAME"
fi

ok "AWS infrastructure deployed"

# Parse stack outputs
get_output() {
    aws cloudformation describe-stacks --stack-name "$STACK_NAME" --output json |
        python3 -c "import sys,json; outputs={o['OutputKey']:o['OutputValue'] for o in json.load(sys.stdin)['Stacks'][0]['Outputs']}; print(outputs.get('$1',''))"
}

PLATFORM_URL=$(get_output PlatformUrl)
ALB_URL=$(get_output ALBUrl)
ECR_BASE=$(get_output ECRRepository)
RDS_ENDPOINT=$(get_output RDSEndpoint)
REDIS_ENDPOINT=$(get_output RedisEndpoint)
ECS_CLUSTER=$(get_output ECSClusterName)

ok "Platform URL:    $PLATFORM_URL"
ok "ALB URL:         $ALB_URL"
ok "ECR Base:        $ECR_BASE"
ok "RDS Endpoint:    $RDS_ENDPOINT"

# ── Step 6: Push Docker Images to ECR ────────────────────────────────────────
step "Step 6: Pushing Docker Images to ECR"

aws ecr get-login-password --region "$REGION" | \
    docker login --username AWS --password-stdin "$ECR_BASE" 2>/dev/null
ok "ECR login successful"

SOURCE_REGISTRY="ghcr.io/3rocsol"
SERVICES=(api-gateway auth-service ticket-service sla-service notification-service
          ai-service kb-service project-service billing-service report-service
          file-service admin-service web)

for SVC in "${SERVICES[@]}"; do
    SOURCE="$SOURCE_REGISTRY/3roc-$SVC:latest"
    DEST="$ECR_BASE/3roc-$MSP_SLUG/$SVC:latest"
    docker pull "$SOURCE" --quiet
    docker tag  "$SOURCE" "$DEST"
    docker push "$DEST" --quiet
    ok "$SVC"
done

# ── Step 7: Run migrations ────────────────────────────────────────────────────
step "Step 7: Running Database Migrations"

echo "  Waiting for ECS services to start (90 seconds)..."
sleep 90

API_URL="${ALB_URL%/}"
curl -sf -X POST "$API_URL/api/admin/migrate" \
    -H "X-Deploy-Secret: ${JWT_PUBLIC_KEY:0:32}" \
    --max-time 120 && ok "Migrations completed" || \
    warn "Migration endpoint unreachable — run manually if needed"

# ── Step 8: Health check ──────────────────────────────────────────────────────
step "Step 8: Health Check"
bash "$SCRIPT_DIR/health-check.sh" --url "$PLATFORM_URL" --quiet || true

# ── Success summary ───────────────────────────────────────────────────────────
LINE="════════════════════════════════════════════════════════════"
echo -e "\n${GREEN}${LINE}${RESET}"
echo -e "${GREEN}  3ROC DESK DEPLOYMENT COMPLETE${RESET}"
echo -e "${GREEN}${LINE}${RESET}\n"
echo -e "  ${WHITE}Platform URL:${RESET}    $PLATFORM_URL"
echo -e "  ${WHITE}Admin login:${RESET}     $ADMIN_EMAIL"
echo -e "  ${WHITE}ALB URL:${RESET}         $ALB_URL"
echo -e "  ${WHITE}ECR Registry:${RESET}    $ECR_BASE"
echo -e "  ${WHITE}AWS Stack:${RESET}       $STACK_NAME (region: $REGION)"
echo -e "  ${WHITE}RDS Endpoint:${RESET}    $RDS_ENDPOINT"
echo ""
echo -e "  ${YELLOW}NEXT STEPS:${RESET}"
echo "  1. Log in and change your password immediately"
echo "  2. Configure your organisation settings"
echo "  3. Invite your team members"
echo "  4. Read the getting started guide:"
echo "     https://docs.3roc.co.uk/getting-started"
echo ""
echo -e "  ${YELLOW}USEFUL COMMANDS:${RESET}"
echo "  View logs:  aws logs tail /3roc/$MSP_SLUG/api-gateway --follow"
echo "  ECS status: aws ecs list-services --cluster $ECS_CLUSTER"
echo "  Destroy:    aws cloudformation delete-stack --stack-name $STACK_NAME"
echo ""
echo -e "  ${YELLOW}SUPPORT:${RESET}"
echo "  Technical: support@3roc.co.uk"
echo "  Licence:   licence@3roc.co.uk"
echo -e "\n${GREEN}${LINE}${RESET}\n"

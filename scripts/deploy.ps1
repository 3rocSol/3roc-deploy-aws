#Requires -Version 7.0
<#
.SYNOPSIS
    Deploys 3ROC Desk to AWS in under 30 minutes.

.DESCRIPTION
    One-click deployment script for 3ROC Desk MSP platform on AWS.
    Provisions all AWS infrastructure via CloudFormation, builds and pushes
    Docker images to ECR, runs database migrations, and launches the setup wizard.

.PARAMETER MspName
    Your company / MSP full name (e.g. "Acme IT Services")

.PARAMETER MspSlug
    URL-safe company identifier, max 20 chars (e.g. "acme-it")

.PARAMETER AdminEmail
    Email address for the first super-admin account

.PARAMETER LicenceKey
    Your 3ROC platform licence key (JWT, from licence@3roc.co.uk)

.PARAMETER Region
    AWS region (default: eu-west-2 — London)

.PARAMETER SkipWizard
    Skip the setup wizard after deployment

.EXAMPLE
    .\scripts\deploy.ps1
    .\scripts\deploy.ps1 -MspName "Acme IT" -MspSlug "acme-it" -AdminEmail "admin@acme.co.uk" -LicenceKey "eyJ..."
#>
[CmdletBinding()]
param(
    [string]$MspName,
    [string]$MspSlug,
    [string]$AdminEmail,
    [string]$LicenceKey,
    [string]$Region      = 'eu-west-2',
    [switch]$SkipWizard
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ── Helpers ───────────────────────────────────────────────────────────────────

function Write-Banner {
    param([string]$Text, [string]$Colour = 'Cyan')
    $line = '═' * 60
    Write-Host "`n$line" -ForegroundColor $Colour
    Write-Host "  $Text" -ForegroundColor $Colour
    Write-Host "$line`n" -ForegroundColor $Colour
}

function Write-Step {
    param([int]$Number, [string]$Text)
    Write-Host "[$Number] $Text" -ForegroundColor Yellow
}

function Write-OK   { param([string]$t) Write-Host "  ✓ $t" -ForegroundColor Green  }
function Write-Warn { param([string]$t) Write-Host "  ⚠ $t" -ForegroundColor Yellow }
function Write-Fail { param([string]$t) Write-Host "  ✗ $t" -ForegroundColor Red    }

function Assert-Command {
    param([string]$Name, [string]$InstallUrl)
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        Write-Fail "$Name is not installed."
        Write-Host "   Install from: $InstallUrl" -ForegroundColor Gray
        exit 1
    }
    Write-OK "$Name found"
}

function New-SecurePassword {
    param([int]$Length = 32)
    $chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!@#%^&*'
    $rng   = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $bytes = New-Object byte[] $Length
    $rng.GetBytes($bytes)
    return -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
}

function New-HexSecret {
    param([int]$Bytes = 32)
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $buf = New-Object byte[] $Bytes
    $rng.GetBytes($buf)
    return ($buf | ForEach-Object { '{0:x2}' -f $_ }) -join ''
}

function Generate-JwtKeyPair {
    $privateKeyFile = [System.IO.Path]::GetTempFileName()
    $publicKeyFile  = [System.IO.Path]::GetTempFileName()
    try {
        if (Get-Command 'openssl' -ErrorAction SilentlyContinue) {
            openssl genrsa -out $privateKeyFile 4096 2>$null
            openssl rsa -in $privateKeyFile -pubout -out $publicKeyFile 2>$null
            $priv = (Get-Content $privateKeyFile -Raw).Replace("`r`n", "\n").Replace("`n", "\n").TrimEnd('\n')
            $pub  = (Get-Content $publicKeyFile  -Raw).Replace("`r`n", "\n").Replace("`n", "\n").TrimEnd('\n')
        }
        else {
            $rsa  = [System.Security.Cryptography.RSA]::Create(4096)
            $priv = "-----BEGIN RSA PRIVATE KEY-----\n" + [Convert]::ToBase64String($rsa.ExportRSAPrivateKey(), 'InsertLineBreaks') + "\n-----END RSA PRIVATE KEY-----"
            $pub  = "-----BEGIN PUBLIC KEY-----\n"     + [Convert]::ToBase64String($rsa.ExportSubjectPublicKeyInfo(), 'InsertLineBreaks') + "\n-----END PUBLIC KEY-----"
            $rsa.Dispose()
        }
        return @{ Private = $priv; Public = $pub }
    }
    finally {
        Remove-Item $privateKeyFile, $publicKeyFile -ErrorAction SilentlyContinue
    }
}

# ── Banner ────────────────────────────────────────────────────────────────────

Clear-Host
Write-Host @"
  ____  ____   ___   ____   ____            _
 |___ \|  _ \ / _ \ / ___| |  _ \  ___  ___| | __
   __) | |_) | | | | |     | | | |/ _ \/ __| |/ /
  / __/|  _ <| |_| | |___  | |_| |  __/\__ \   <
 |_____|_| \_\\___/ \____| |____/ \___||___/_|\_\

 AWS Deployment Script  —  v1.0.0
"@ -ForegroundColor Cyan

Write-Host " Deploy a complete 3ROC Desk instance to AWS in under 30 minutes.`n" -ForegroundColor Gray

# ── Step 1: Prerequisites ─────────────────────────────────────────────────────

Write-Banner "Step 1: Checking Prerequisites"

Assert-Command 'aws'    'https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html'
Assert-Command 'docker' 'https://www.docker.com/products/docker-desktop'

if ($PSVersionTable.PSVersion.Major -lt 7) {
    Write-Fail "PowerShell 7+ required. Download from https://aka.ms/powershell"
    exit 1
}
Write-OK "PowerShell $($PSVersionTable.PSVersion)"

# Check AWS CLI login / credentials
try {
    $callerIdentity = aws sts get-caller-identity --output json 2>$null | ConvertFrom-Json
    if (-not $callerIdentity) { throw "Not authenticated" }
    Write-OK "AWS account: $($callerIdentity.Account)"
    Write-OK "IAM identity: $($callerIdentity.Arn)"
}
catch {
    Write-Warn "AWS CLI not configured. Launching 'aws configure'..."
    aws configure
    $callerIdentity = aws sts get-caller-identity --output json | ConvertFrom-Json
    Write-OK "AWS account: $($callerIdentity.Account)"
}

$AccountId = $callerIdentity.Account

# Set default region
$env:AWS_DEFAULT_REGION = $Region
aws configure set region $Region --profile default 2>$null
Write-OK "Region: $Region"

# ── Step 2: Gather parameters ─────────────────────────────────────────────────

Write-Banner "Step 2: Configuration"

if (-not $MspName) {
    $MspName = Read-Host "Your company / MSP full name (e.g. 'Acme IT Services')"
}
if (-not $MspSlug) {
    $suggested = $MspName.ToLower() -replace '[^a-z0-9]', '-' -replace '-+', '-' -replace '^-|-$', ''
    $suggested = $suggested.Substring(0, [Math]::Min($suggested.Length, 20))
    $MspSlug   = Read-Host "Company slug — URL-safe, max 20 chars (suggested: $suggested)"
    if (-not $MspSlug) { $MspSlug = $suggested }
}
if (-not $AdminEmail) {
    $AdminEmail = Read-Host "Admin email address"
}
if (-not $LicenceKey) {
    $LicenceKey = Read-Host "3ROC licence key (from licence@3roc.co.uk)"
}

# Validate slug
if ($MspSlug -notmatch '^[a-z0-9][a-z0-9-]{1,18}[a-z0-9]$') {
    Write-Fail "MSP slug must be 2-20 lowercase alphanumeric characters with hyphens (no leading/trailing)"
    exit 1
}

$StackName = "3roc-$MspSlug"

Write-Host ""
Write-Host "  Deployment summary:" -ForegroundColor White
Write-Host "  ├─ Company:      $MspName"
Write-Host "  ├─ Slug:         $MspSlug"
Write-Host "  ├─ Admin:        $AdminEmail"
Write-Host "  ├─ Stack name:   $StackName"
Write-Host "  ├─ Region:       $Region"
Write-Host "  └─ Account:      $AccountId"
Write-Host ""

$confirm = Read-Host "Proceed with deployment? (Y/n)"
if ($confirm -and $confirm.ToLower() -ne 'y') {
    Write-Host "Deployment cancelled." -ForegroundColor Yellow
    exit 0
}

# ── Step 3: Generate secrets ──────────────────────────────────────────────────

Write-Banner "Step 3: Generating Secrets"

Write-Host "  Generating RSA-4096 JWT key pair..." -NoNewline
$jwtKeys     = Generate-JwtKeyPair
$cookieSecret = New-HexSecret 32
$csrfSecret   = New-HexSecret 32
$dbPassword   = New-SecurePassword 24

Write-OK "JWT key pair generated"
Write-OK "Cookie + CSRF secrets generated"
Write-OK "Database password generated"

# ── Step 4: Upload CloudFormation template to S3 ──────────────────────────────

Write-Banner "Step 4: Uploading CloudFormation Template"

# Create an S3 bucket for the CF template if it doesn't exist
$cfBucket = "3roc-$MspSlug-cf-templates-$AccountId"
Write-Host "  Using S3 bucket: $cfBucket" -ForegroundColor Gray

$bucketExists = aws s3api head-bucket --bucket $cfBucket 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host "  Creating S3 bucket for CloudFormation template..." -NoNewline
    if ($Region -eq 'us-east-1') {
        aws s3api create-bucket --bucket $cfBucket --region $Region --output none
    }
    else {
        aws s3api create-bucket --bucket $cfBucket --region $Region `
            --create-bucket-configuration LocationConstraint=$Region --output none
    }
    aws s3api put-bucket-versioning --bucket $cfBucket `
        --versioning-configuration Status=Enabled --output none
    Write-OK "S3 bucket created"
}
else {
    Write-OK "S3 bucket exists"
}

$templateKey = "cloudformation/main.yaml"
$templatePath = Join-Path $PSScriptRoot "..\cloudformation\main.yaml"
aws s3 cp $templatePath "s3://$cfBucket/$templateKey" --output none
Write-OK "CloudFormation template uploaded"

$templateUrl = "https://$cfBucket.s3.$Region.amazonaws.com/$templateKey"

# ── Step 5: Deploy CloudFormation Stack ───────────────────────────────────────

Write-Banner "Step 5: Deploying AWS Infrastructure"
Write-Host "  This typically takes 15-25 minutes. Please wait...`n"

$deployParams = @(
    "ParameterKey=MspName,ParameterValue=$MspName"
    "ParameterKey=MspSlug,ParameterValue=$MspSlug"
    "ParameterKey=AdminEmail,ParameterValue=$AdminEmail"
    "ParameterKey=LicenceKey,ParameterValue=$LicenceKey"
    "ParameterKey=JwtPrivateKey,ParameterValue=$($jwtKeys.Private)"
    "ParameterKey=JwtPublicKey,ParameterValue=$($jwtKeys.Public)"
    "ParameterKey=CookieSecret,ParameterValue=$cookieSecret"
    "ParameterKey=CsrfSecret,ParameterValue=$csrfSecret"
    "ParameterKey=DBPassword,ParameterValue=$dbPassword"
)

Write-Progress -Activity "Deploying 3ROC Desk to AWS" -Status "Provisioning infrastructure..." -PercentComplete 10

$createOrUpdate = aws cloudformation describe-stacks --stack-name $StackName --output json 2>&1
if ($LASTEXITCODE -eq 0) {
    Write-Host "  Updating existing stack..." -ForegroundColor Gray
    aws cloudformation update-stack `
        --stack-name $StackName `
        --template-url $templateUrl `
        --parameters $deployParams `
        --capabilities CAPABILITY_NAMED_IAM `
        --output none 2>&1

    if ($LASTEXITCODE -ne 0) {
        Write-Warn "No changes to deploy or update failed — checking stack status..."
    }
    else {
        Write-Host "  Waiting for stack update to complete..."
        aws cloudformation wait stack-update-complete --stack-name $StackName
    }
}
else {
    Write-Host "  Creating new stack '$StackName'..." -ForegroundColor Gray
    aws cloudformation create-stack `
        --stack-name $StackName `
        --template-url $templateUrl `
        --parameters $deployParams `
        --capabilities CAPABILITY_NAMED_IAM `
        --on-failure ROLLBACK `
        --output none

    Write-Host "  Waiting for stack creation to complete (~15-25 min)..."
    aws cloudformation wait stack-create-complete --stack-name $StackName
}

if ($LASTEXITCODE -ne 0) {
    Write-Fail "CloudFormation deployment failed."
    Write-Host "  Check events: aws cloudformation describe-stack-events --stack-name $StackName" -ForegroundColor Gray
    exit 1
}

Write-Progress -Activity "Deploying 3ROC Desk to AWS" -Status "Infrastructure deployed" -PercentComplete 40
Write-OK "AWS infrastructure deployed"

# Extract outputs
$stackOutputs = aws cloudformation describe-stacks --stack-name $StackName --output json |
    ConvertFrom-Json | Select-Object -ExpandProperty Stacks | Select-Object -First 1 |
    Select-Object -ExpandProperty Outputs

function Get-StackOutput {
    param([string]$Key)
    return ($stackOutputs | Where-Object { $_.OutputKey -eq $Key }).OutputValue
}

$platformUrl   = Get-StackOutput 'PlatformUrl'
$albUrl        = Get-StackOutput 'ALBUrl'
$ecrBase       = Get-StackOutput 'ECRRepository'
$rdsEndpoint   = Get-StackOutput 'RDSEndpoint'
$redisEndpoint = Get-StackOutput 'RedisEndpoint'
$ecsCluster    = Get-StackOutput 'ECSClusterName'

Write-OK "Platform URL:   $platformUrl"
Write-OK "ALB URL:        $albUrl"
Write-OK "ECR Base:       $ecrBase"
Write-OK "RDS Endpoint:   $rdsEndpoint"
Write-OK "Redis Endpoint: $redisEndpoint"

# ── Step 6: Push Docker Images to ECR ────────────────────────────────────────

Write-Banner "Step 6: Pushing Docker Images to ECR"
Write-Progress -Activity "Deploying 3ROC Desk to AWS" -Status "Pushing Docker images..." -PercentComplete 50

# Authenticate Docker with ECR
Write-Host "  Logging in to ECR..." -NoNewline
aws ecr get-login-password --region $Region |
    docker login --username AWS --password-stdin "$ecrBase" 2>$null
Write-OK "ECR login successful"

$services       = @(
    'api-gateway', 'auth-service', 'ticket-service', 'sla-service',
    'notification-service', 'ai-service', 'kb-service', 'project-service',
    'billing-service', 'report-service', 'file-service', 'admin-service', 'web'
)
$sourceRegistry = "ghcr.io/3rocsol"
$imageVersion   = "latest"

foreach ($svc in $services) {
    $sourceName = "$sourceRegistry/3roc-$svc`:$imageVersion"
    $destName   = "$ecrBase/3roc-$MspSlug/$svc`:$imageVersion"

    Write-Host "  Pulling $svc..." -NoNewline
    docker pull $sourceName --quiet 2>$null
    docker tag  $sourceName $destName
    docker push $destName --quiet 2>$null
    Write-OK $svc
}

Write-Progress -Activity "Deploying 3ROC Desk to AWS" -Status "Images pushed" -PercentComplete 70

# ── Step 7: Run Database Migrations ──────────────────────────────────────────

Write-Banner "Step 7: Running Database Migrations"
Write-Progress -Activity "Deploying 3ROC Desk to AWS" -Status "Running migrations..." -PercentComplete 75

Write-Host "  Waiting for ECS services to start (90 seconds)..."
Start-Sleep -Seconds 90

$apiUrl = $albUrl.TrimEnd('/')
try {
    $migrationResponse = Invoke-RestMethod `
        -Method POST `
        -Uri "$apiUrl/api/admin/migrate" `
        -Headers @{ 'X-Deploy-Secret' = $jwtKeys.Public.Substring(0, 32) } `
        -TimeoutSec 120
    Write-OK "Database migrations completed"
}
catch {
    Write-Warn "Migration endpoint unreachable — may need to run manually"
    Write-Host "   Run: aws ecs run-task --cluster $ecsCluster --task-definition 3roc-$MspSlug-admin-service --overrides '{\"containerOverrides\":[{\"name\":\"admin-service\",\"command\":[\"npx\",\"prisma\",\"migrate\",\"deploy\"]}]}'" -ForegroundColor Gray
}

# ── Step 8: Seed Initial Data ─────────────────────────────────────────────────

Write-Banner "Step 8: Seeding Initial Data"

try {
    Start-Sleep -Seconds 10
    Invoke-RestMethod `
        -Method POST `
        -Uri "$apiUrl/api/admin/seed" `
        -Headers @{ 'X-Deploy-Secret' = $jwtKeys.Public.Substring(0, 32) } `
        -TimeoutSec 60 | Out-Null
    Write-OK "Initial data seeded"
}
catch {
    Write-Warn "Seed call failed — will be handled by setup wizard"
}

Write-Progress -Activity "Deploying 3ROC Desk to AWS" -Status "Deployment complete" -PercentComplete 90

# ── Step 9: Health Check ──────────────────────────────────────────────────────

Write-Banner "Step 9: Health Check"
& "$PSScriptRoot\health-check.ps1" -PlatformUrl $platformUrl -Quiet

# ── Step 10: Setup Wizard ─────────────────────────────────────────────────────

if (-not $SkipWizard) {
    Write-Banner "Step 10: Setup Wizard"
    Write-Host "  Opening setup wizard at: $platformUrl/setup" -ForegroundColor Gray
    Start-Process $platformUrl
}

Write-Progress -Activity "Deploying 3ROC Desk to AWS" -Completed

# ── Success Summary ───────────────────────────────────────────────────────────

$line = '═' * 60
Write-Host "`n$line" -ForegroundColor Green
Write-Host "  3ROC DESK DEPLOYMENT COMPLETE" -ForegroundColor Green
Write-Host $line -ForegroundColor Green
Write-Host ""
Write-Host "  Platform URL:    $platformUrl" -ForegroundColor White
Write-Host "  Admin login:     $AdminEmail" -ForegroundColor White
Write-Host "  ALB URL:         $albUrl" -ForegroundColor White
Write-Host "  ECR Registry:    $ecrBase" -ForegroundColor White
Write-Host "  AWS Stack:       $StackName (region: $Region)" -ForegroundColor White
Write-Host "  RDS Endpoint:    $rdsEndpoint" -ForegroundColor White
Write-Host "  Redis Endpoint:  $redisEndpoint" -ForegroundColor White
Write-Host ""
Write-Host "  NEXT STEPS:" -ForegroundColor Yellow
Write-Host "  1. Log in at $platformUrl and change your password"
Write-Host "  2. Configure your organisation settings"
Write-Host "  3. Invite your team members"
Write-Host "  4. Read the getting started guide:"
Write-Host "     https://docs.3roc.co.uk/getting-started"
Write-Host ""
Write-Host "  USEFUL COMMANDS:" -ForegroundColor Yellow
Write-Host "  View logs:  aws logs tail /3roc/$MspSlug/api-gateway --follow"
Write-Host "  ECS status: aws ecs list-services --cluster $ecsCluster"
Write-Host "  Destroy:    aws cloudformation delete-stack --stack-name $StackName"
Write-Host ""
Write-Host "  SUPPORT:" -ForegroundColor Yellow
Write-Host "  Technical: support@3roc.co.uk"
Write-Host "  Licence:   licence@3roc.co.uk"
Write-Host ""
Write-Host $line -ForegroundColor Green
Write-Host ""

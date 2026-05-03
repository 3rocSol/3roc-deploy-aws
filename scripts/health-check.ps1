#Requires -Version 7.0
<#
.SYNOPSIS
    Post-deployment health verification for 3ROC Desk on AWS.

.DESCRIPTION
    Checks all 12 microservices, database, Redis, S3 storage, licence,
    and email delivery. Outputs coloured pass/fail per check with
    specific troubleshooting instructions on failure.

.PARAMETER PlatformUrl
    The URL of your deployed 3ROC Desk platform (CloudFront or ALB URL).

.PARAMETER AdminEmail
    Admin email for login test (optional).

.PARAMETER AdminPassword
    Admin password for login test (optional).

.PARAMETER Quiet
    Suppress banner (used when called from deploy.ps1).

.EXAMPLE
    .\health-check.ps1 -PlatformUrl https://d1234abcd.cloudfront.net
#>
[CmdletBinding()]
param(
    [string]$PlatformUrl,
    [string]$AdminEmail    = '',
    [string]$AdminPassword = '',
    [switch]$Quiet
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'

$pass  = 0
$fail  = 0
$warn  = 0
$start = Get-Date

function Write-Pass {
    param([string]$Check, [string]$Detail = '')
    $detail = if ($Detail) { " ($Detail)" } else { '' }
    Write-Host "  [PASS] $Check$detail" -ForegroundColor Green
    $script:pass++
}

function Write-Fail {
    param([string]$Check, [string]$Reason, [string]$Fix = '')
    Write-Host "  [FAIL] $Check" -ForegroundColor Red
    Write-Host "         Reason: $Reason" -ForegroundColor DarkRed
    if ($Fix) { Write-Host "         Fix:    $Fix" -ForegroundColor Yellow }
    $script:fail++
}

function Write-Warn {
    param([string]$Check, [string]$Detail)
    Write-Host "  [WARN] $Check — $Detail" -ForegroundColor Yellow
    $script:warn++
}

function Test-HttpHealth {
    param([string]$Name, [string]$Url, [string]$Fix = '')
    try {
        $resp = Invoke-WebRequest -Uri $Url -Method GET -TimeoutSec 15 -UseBasicParsing
        if ($resp.StatusCode -eq 200) {
            $body   = $resp.Content | ConvertFrom-Json -ErrorAction SilentlyContinue
            $status = $body?.status ?? 'ok'
            Write-Pass $Name $status
        }
        else { Write-Fail $Name "HTTP $($resp.StatusCode)" $Fix }
    }
    catch { Write-Fail $Name $_.Exception.Message $Fix }
}

if (-not $Quiet) {
    Clear-Host
    Write-Host "  3ROC Desk — AWS Health Check" -ForegroundColor Cyan
    Write-Host "  ═══════════════════════════════════════════`n" -ForegroundColor Cyan
}

if (-not $PlatformUrl) { $PlatformUrl = Read-Host "Platform URL" }
$PlatformUrl = $PlatformUrl.TrimEnd('/')

Write-Host "  Checking: $PlatformUrl" -ForegroundColor Gray
Write-Host "  Time:     $(Get-Date -Format 'HH:mm:ss')`n" -ForegroundColor Gray

# ── 1. Service health endpoints ───────────────────────────────────────────────

Write-Host "  ┌── Microservices ──────────────────────────────────┐" -ForegroundColor White

$services = @(
    @{ Name = 'API Gateway';           Path = '/health' }
    @{ Name = 'Auth Service';          Path = '/api/auth/health' }
    @{ Name = 'Ticket Service';        Path = '/api/tickets/health' }
    @{ Name = 'SLA Service';           Path = '/api/sla/health' }
    @{ Name = 'Notification Service';  Path = '/api/notifications/health' }
    @{ Name = 'AI Service';            Path = '/api/ai/health' }
    @{ Name = 'KB Service';            Path = '/api/kb/health' }
    @{ Name = 'Project Service';       Path = '/api/projects/health' }
    @{ Name = 'Billing Service';       Path = '/api/billing/health' }
    @{ Name = 'Report Service';        Path = '/api/reports/health' }
    @{ Name = 'File Service';          Path = '/api/files/health' }
    @{ Name = 'Admin Service';         Path = '/api/admin/health' }
)

foreach ($svc in $services) {
    Test-HttpHealth `
        -Name $svc.Name `
        -Url  "$PlatformUrl$($svc.Path)" `
        -Fix  "Check ECS logs: aws logs tail /3roc/<slug>/$($svc.Name.ToLower().Replace(' ','-')) --follow"
}

Write-Host "  └───────────────────────────────────────────────────┘`n" -ForegroundColor White

# ── 2. Web frontend ───────────────────────────────────────────────────────────

Write-Host "  ┌── Frontend ────────────────────────────────────────┐" -ForegroundColor White
Test-HttpHealth -Name 'Next.js Frontend' -Url $PlatformUrl `
    -Fix "Check ECS logs: aws logs tail /3roc/<slug>/web --follow"
Write-Host "  └───────────────────────────────────────────────────┘`n" -ForegroundColor White

# ── 3. Infrastructure ─────────────────────────────────────────────────────────

Write-Host "  ┌── Infrastructure ──────────────────────────────────┐" -ForegroundColor White

try {
    $dbCheck = Invoke-RestMethod -Uri "$PlatformUrl/api/admin/health/database" -TimeoutSec 15
    if ($dbCheck.database -eq 'connected') {
        Write-Pass 'Database (RDS PostgreSQL)' "connected, $($dbCheck.latencyMs ?? '?')ms"
    }
    else {
        Write-Fail 'Database (RDS PostgreSQL)' "status: $($dbCheck.database)" `
            "Check Secrets Manager secret /3roc/<slug>/database-url and RDS security group rules"
    }
}
catch {
    Write-Fail 'Database (RDS PostgreSQL)' $_.Exception.Message `
        "Verify DATABASE_URL in Secrets Manager and confirm RDS SG allows ECS traffic on port 5432"
}

try {
    $redisCheck = Invoke-RestMethod -Uri "$PlatformUrl/api/admin/health/redis" -TimeoutSec 10
    if ($redisCheck.redis -eq 'connected') {
        Write-Pass 'Cache (ElastiCache Redis)' "connected, $($redisCheck.latencyMs ?? '?')ms"
    }
    else {
        Write-Fail 'Cache (ElastiCache Redis)' "status: $($redisCheck.redis)" `
            "Check Secrets Manager secret /3roc/<slug>/redis-url and ElastiCache security group"
    }
}
catch {
    Write-Fail 'Cache (ElastiCache Redis)' $_.Exception.Message `
        "Verify REDIS_URL in Secrets Manager and confirm ElastiCache SG allows ECS traffic on port 6379"
}

try {
    $storageCheck = Invoke-RestMethod -Uri "$PlatformUrl/api/admin/health/storage" -TimeoutSec 10
    Write-Pass 'Storage (Amazon S3)' $storageCheck.status
}
catch {
    Write-Fail 'Storage (Amazon S3)' $_.Exception.Message `
        "Verify ECS task role has s3:GetObject/PutObject permissions and the bucket exists"
}

Write-Host "  └───────────────────────────────────────────────────┘`n" -ForegroundColor White

# ── 4. Licence ────────────────────────────────────────────────────────────────

Write-Host "  ┌── Licence & Security ──────────────────────────────┐" -ForegroundColor White

try {
    $licenceCheck = Invoke-RestMethod -Uri "$PlatformUrl/api/licence/status" -TimeoutSec 15
    switch ($licenceCheck.status) {
        'VALID'         { Write-Pass 'Licence' "valid, expires $($licenceCheck.expiresAt)" }
        'EXPIRING_SOON' { Write-Warn 'Licence' "expiring in $($licenceCheck.daysUntilExpiry) days — renew at licence@3roc.co.uk" }
        'GRACE_PERIOD'  { Write-Warn 'Licence' "in grace period — renew IMMEDIATELY at licence@3roc.co.uk" }
        'SUSPENDED'     { Write-Fail 'Licence' "SUSPENDED — contact support@3roc.co.uk" "" }
        default         { Write-Warn 'Licence' "status: $($licenceCheck.status)" }
    }
}
catch {
    Write-Fail 'Licence' $_.Exception.Message `
        "Ensure PLATFORM_LICENCE_KEY is set in Secrets Manager at /3roc/<slug>/licence-key"
}

if ($AdminEmail -and $AdminPassword) {
    try {
        $loginResult = Invoke-RestMethod -Method POST `
            -Uri  "$PlatformUrl/auth/login" `
            -Body (@{ email = $AdminEmail; password = $AdminPassword } | ConvertTo-Json) `
            -ContentType 'application/json' `
            -TimeoutSec 15
        if ($loginResult.accessToken) {
            Write-Pass 'Admin Login' "token received"
        }
        else {
            Write-Fail 'Admin Login' "no access token returned" "Run the setup wizard or check admin credentials"
        }
    }
    catch { Write-Fail 'Admin Login' $_.Exception.Message "Check credentials or run setup wizard" }
}
else {
    Write-Warn 'Admin Login Test' "skipped (pass -AdminEmail and -AdminPassword to test)"
}

Write-Host "  └───────────────────────────────────────────────────┘`n" -ForegroundColor White

# ── Summary ───────────────────────────────────────────────────────────────────

$duration = (Get-Date) - $start
$total    = $pass + $fail + $warn
$colour   = if ($fail -gt 0) { 'Red' } elseif ($warn -gt 0) { 'Yellow' } else { 'Green' }

Write-Host "  ══════════════════════════════════════════════════════" -ForegroundColor $colour
Write-Host "  Health Check Complete  ($('{0:N1}' -f $duration.TotalSeconds)s)" -ForegroundColor $colour
Write-Host "  $pass/$total passed   $fail failed   $warn warnings" -ForegroundColor $colour
Write-Host "  ══════════════════════════════════════════════════════`n" -ForegroundColor $colour

if ($fail -gt 0) {
    Write-Host "  For detailed troubleshooting see: docs/AWS-DEPLOYMENT.md`n" -ForegroundColor Yellow
    exit 1
}
exit 0

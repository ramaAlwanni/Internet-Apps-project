<#
  Proof for Requirement 6 (Data Protection in logs):
  "No passwords or secrets appear in logs."

  What it does:
  1) Emits a test log entry (inside backend container) containing sensitive fields
     (password/token/authorization/api_key/secret) + a unique marker.
  2) Reads the resulting log lines from storage log files and/or docker logs.
  3) Verifies sensitive raw values are NOT present and [REDACTED] is present.

  Optional live check:
  - Sends a wrong-password sign-in request and verifies the password value is not found.

  Usage:
    powershell -ExecutionPolicy Bypass -File .\scripts\verify-log-redaction.ps1
    powershell -ExecutionPolicy Bypass -File .\scripts\verify-log-redaction.ps1 -BaseUrl http://localhost:8080
#>
param(
    [string]$BaseUrl = 'http://localhost:8080'
)

$ErrorActionPreference = 'Stop'

function Write-Section([string]$Title) {
    Write-Host ""
    Write-Host "=== $Title ==="
}

function Assert-LastExit([string]$Step) {
    if ($LASTEXITCODE -ne 0) { throw "$Step failed (exit code $LASTEXITCODE)." }
}

Write-Section "Data protection / log redaction proof"
$marker = "redaction-proof-" + [guid]::NewGuid().ToString()
$secretPassword = "SuperSecretPassword!123"
$secretToken = "tok_live_ABC123SECRET"
$secretAuth = "Bearer very-secret-bearer-token"
$secretApiKey = "api_key_SECRET_999"

Write-Host "Marker: $marker"
Write-Host "This script will verify these raw values do NOT appear in logs:"
Write-Host " - $secretPassword"
Write-Host " - $secretToken"
Write-Host " - $secretAuth"
Write-Host " - $secretApiKey"

# Ensure backend is running
$backend = docker compose ps -q backend 2>$null
if ([string]::IsNullOrWhiteSpace($backend)) {
    throw "backend container is not running. Start the stack first (docker compose up -d)."
}

Write-Section "1) Emit a log entry containing sensitive fields (inside backend container)"
$php = @"
\Illuminate\Support\Facades\Log::info('redaction.proof', [
    'marker' => '$marker',
    'email' => 'user@example.test',
    'password' => '$secretPassword',
    'password_confirmation' => '$secretPassword',
    'token' => '$secretToken',
    'authorization' => '$secretAuth',
    'api_key' => '$secretApiKey',
    'nested' => [
        'secret' => 'nested-secret-value',
        'refresh_token' => 'refresh-secret-value',
    ],
]);
echo 'LOG_EMITTED';
"@

$ErrorActionPreferencePrev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'; $raw = ($php | docker compose exec -T backend php artisan tinker 2>&1 | ForEach-Object { $_.ToString() }) -join "`n"; $ErrorActionPreference = $ErrorActionPreferencePrev
$exit = $LASTEXITCODE
$rawLines = $raw | ForEach-Object { $_.ToString() }
$rawLines | ForEach-Object { Write-Host $_ }
if ($exit -ne 0) {
    Write-Warning "tinker command failed. If you see class/config errors, rebuild backend image after logging changes: docker compose build backend && docker compose up -d"
    throw "Could not emit test log entry."
}

Write-Section "2) Find the emitted log line"
$matches = @()

# Local log files (active when LOG_STACK includes daily and volume is mounted)
$laravelLogs = Get-ChildItem .\storage\logs\laravel-*.log -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 2
if ($laravelLogs) {
    foreach ($f in $laravelLogs) {
        $hits = Select-String -Path $f.FullName -Pattern $marker -SimpleMatch -ErrorAction SilentlyContinue
        if ($hits) {
            foreach ($h in $hits) { $matches += "[file:$($f.Name)] $($h.Line)" }
        }
    }
} else {
    Write-Host "No storage/logs/laravel-*.log files found."
}

# Docker logs fallback
$dockerOut = docker compose logs --tail=400 backend 2>&1
$dockerHits = $dockerOut | ForEach-Object { $_.ToString() } | Where-Object { $_ -like "*$marker*" }
foreach ($h in $dockerHits) { $matches += "[docker:backend] $h" }

if (-not $matches -or $matches.Count -eq 0) {
    Write-Warning "Marker not found in local log files or docker logs."
    Write-Warning "Make sure logging changes are active (rebuild/recreate backend)."
    Write-Host "Expected after rebuild: docker compose build backend inventory-service; docker compose up -d --scale backend=3 --scale rabbitmq-worker=3"
    exit 1
}

Write-Host "Found $($matches.Count) matching log line(s):"
foreach ($m in $matches) { Write-Host $m }

Write-Section "3) Redaction assertions"
$allText = ($matches -join "`n")
$leaks = @()
foreach ($secret in @($secretPassword,$secretToken,$secretAuth,$secretApiKey,'nested-secret-value','refresh-secret-value')) {
    if ($allText.Contains($secret)) { $leaks += $secret }
}
$hasRedacted = $allText.Contains('[REDACTED]')
$hasMarker = $allText.Contains($marker)

if ($hasMarker -and $hasRedacted -and $leaks.Count -eq 0) {
    Write-Host "PASS: sensitive values are redacted."
    Write-Host " - marker found: yes"
    Write-Host " - [REDACTED] found: yes"
    Write-Host " - raw secrets found: no"
} else {
    Write-Host "FAIL:"
    Write-Host " - marker found: $hasMarker"
    Write-Host " - [REDACTED] found: $hasRedacted"
    if ($leaks.Count -gt 0) {
        Write-Host " - leaked values:"
        foreach ($l in $leaks) { Write-Host "   - $l" }
    }
    exit 1
}

Write-Section "4) Optional live check: wrong-password login should not leak password"
$badPassword = "WrongPassword-DO-NOT-LEAK-123"
try {
    $body = @{ email = 'admin@example.test'; password = $badPassword } | ConvertTo-Json
    $resp = Invoke-WebRequest -UseBasicParsing -Uri "$BaseUrl/api/v1/users/sign-in" -Method Post -ContentType 'application/json' -Body $body -ErrorAction SilentlyContinue
    Write-Host "Login HTTP status: $($resp.StatusCode)"
} catch {
    $r = $_.Exception.Response
    if ($r) { Write-Host "Login HTTP status: $([int]$r.StatusCode) (expected 401/422)" } else { Write-Host "Login request failed: $($_.Exception.Message)" }
}
Start-Sleep -Seconds 2
$leakHits = @()
$laravelLogs2 = Get-ChildItem .\storage\logs\laravel-*.log -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 2
if ($laravelLogs2) {
    foreach ($f in $laravelLogs2) {
        $hits = Select-String -Path $f.FullName -Pattern $badPassword -SimpleMatch -ErrorAction SilentlyContinue
        if ($hits) { $leakHits += $hits.Line }
    }
}
$dockerLeak = docker compose logs --tail=200 backend 2>&1 | ForEach-Object { $_.ToString() } | Where-Object { $_ -like "*$badPassword*" }
foreach ($h in $dockerLeak) { $leakHits += $h }

if ($leakHits.Count -eq 0) {
    Write-Host "PASS: wrong-password value was not found in backend logs."
} else {
    Write-Host "FAIL: wrong-password value leaked into logs:"
    $leakHits | ForEach-Object { Write-Host $_ }
    exit 1
}

Write-Section "Result"
Write-Host "PASS: log redaction/data-protection checks passed."

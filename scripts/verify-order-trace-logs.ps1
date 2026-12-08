<#
  End-to-end log trace proof for Requirement 6 (Monitoring & Observability).

  Flow:
  1) Customer login (email/password).
  2) Place ONE order containing multiple products with a known X-Correlation-ID.
  3) Wait for outbox publisher + worker.
  4) Print matching log lines for the same correlation_id (Laravel/inventory/worker).
  
  Usage:
    powershell -ExecutionPolicy Bypass -File .\scripts\verify-order-trace-logs.ps1 -CustomerEmail "user@example.com" -CustomerPassword "password" -ProductIds "1001,1002"
    powershell -ExecutionPolicy Bypass -File .\scripts\verify-order-trace-logs.ps1 -CustomerEmail "user@example.com" -CustomerPassword "password" -ProductIds "1001,1002,1003" -QuantityPerItem 1
#>
param(
    [string]$BaseUrl = 'http://localhost:8080',
    [string]$CustomerEmail = 'customer1@example.test',
    [string]$CustomerPassword = 'password',
    [string]$ProductIds = '1001,1002',
    [int]$QuantityPerItem = 1,
    [string]$OutputFile = '.\storage\logs\order-trace-proof.txt'
)

$ErrorActionPreference = 'Stop'
if ($QuantityPerItem -lt 1) { throw "-QuantityPerItem must be >= 1" }


$script:CorrelationId = [guid]::NewGuid().ToString()
$script:exitCode = 1
$script:ReportLines = New-Object System.Collections.Generic.List[string]

function Write-LineReport([string]$Text = '') {
    Write-Host $Text
    $script:ReportLines.Add($Text)
}
function Write-Section([string]$Title) { Write-LineReport ''; Write-LineReport "=== $Title ===" }

function Invoke-JsonPost([string]$Url, [hashtable]$Headers, [object]$Body) {
    $json = $Body | ConvertTo-Json -Depth 10
    try {
        $resp = Invoke-WebRequest -UseBasicParsing -Uri $Url -Method Post -Headers $Headers -ContentType 'application/json' -Body $json
        return @{ Status = [int]$resp.StatusCode; Body = $resp.Content }
    } catch {
        $status = $null; $text = $null
        try { if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $text = [string]$_.ErrorDetails.Message } } catch {}
        try {
            $r = $_.Exception.Response
            if ($r) {
                try { $status = [int]$r.StatusCode.value__ } catch { try { $status = [int]$r.StatusCode } catch {} }
                if (-not $text) {
                    try { $stream = $r.GetResponseStream(); if ($stream) { $sr = New-Object System.IO.StreamReader($stream); $text = $sr.ReadToEnd(); $sr.Close() } } catch {}
                }
            }
        } catch {}
        if ($status -or $text) { if (-not $status) { $status = 0 }; if (-not $text) { $text = $_.Exception.Message }; return @{ Status = [int]$status; Body = $text } }
        throw
    }
}

function Get-JsonValue([object]$Obj, [string[]]$Path) {
    $cur = $Obj
    foreach ($p in $Path) { if ($null -eq $cur) { return $null }; $prop = $cur.PSObject.Properties[$p]; if ($null -eq $prop) { return $null }; $cur = $prop.Value }
    return $cur
}

try {
    $ids = @($ProductIds -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' } | ForEach-Object { [int]$_ })
    if ($ids.Count -lt 1) { throw "Provide at least one product id in -ProductIds (e.g. '1001,1002')" }

    Write-Section "Setup"
    Write-LineReport "BaseUrl        : $BaseUrl"
    Write-LineReport "Customer email : $CustomerEmail"
    Write-LineReport "Product IDs    : $($ids -join ', ')"
    Write-LineReport "Qty per item   : $QuantityPerItem"
    Write-LineReport "Correlation ID : $($script:CorrelationId)"

    Write-Section "1) Customer login"
    $login = Invoke-JsonPost "$BaseUrl/api/v1/users/sign-in" @{} @{ email = $CustomerEmail; password = $CustomerPassword }
    if ($login.Status -ne 200) { throw "Login failed ($($login.Status)): $($login.Body)" }
    $loginJson = $login.Body | ConvertFrom-Json
    $token = Get-JsonValue $loginJson @('data','token')
    if (-not $token) { $token = Get-JsonValue $loginJson @('data','access_token') }
    if (-not $token) { throw "Could not extract token. Response: $($login.Body)" }
    Write-LineReport "Login OK."

    Write-Section "2) Place ONE order (multiple products) with X-Correlation-ID"
    $items = @($ids | ForEach-Object { @{ product_id = $_; quantity = $QuantityPerItem } })
    $headers = @{ Authorization = "Bearer $token"; Accept = 'application/json'; 'X-Correlation-ID' = $script:CorrelationId }
    $orderResp = Invoke-JsonPost "$BaseUrl/api/v1/orders" $headers @{ items = $items }
    Write-LineReport "HTTP status: $($orderResp.Status)"
    Write-LineReport "Response: $($orderResp.Body)"
    if ($orderResp.Status -ne 201 -and $orderResp.Status -ne 200) { throw "Order creation failed (expected 201)." }
    $orderJson = $orderResp.Body | ConvertFrom-Json
    $orderId = [int](Get-JsonValue $orderJson @('data','id'))
    if (-not $orderId) { $orderId = [int](Get-JsonValue $orderJson @('data','order','id')) }
    if ($orderId) { Write-LineReport "Order ID: $orderId" }

    Write-Section "3) Wait for outbox publisher + worker"
    Write-LineReport "Waiting 20 seconds..."
    Start-Sleep -Seconds 20

    $pattern = $script:CorrelationId
    Write-Section "4) Trace from local log files"
    $laravelLogs = Get-ChildItem .\storage\logs\laravel-*.log -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 2
    if ($laravelLogs) {
        foreach ($f in $laravelLogs) {
            Write-LineReport "--- $($f.FullName) ---"
            $hits = @(Select-String -Path $f.FullName -Pattern $pattern -SimpleMatch -ErrorAction SilentlyContinue)
            if ($hits.Count -gt 0) { $hits | ForEach-Object { Write-LineReport $_.Line } } else { Write-LineReport "(no match)" }
        }
    } else {
        Write-LineReport "No laravel-*.log files found under storage/logs (logging config may not be active/rebuilt yet)."
    }

    $invLog = ".\storage\logs\inventory\inventory-service.log"
    if (Test-Path $invLog) {
        Write-LineReport "--- $invLog ---"
        $hits = @(Select-String -Path $invLog -Pattern $pattern -SimpleMatch -ErrorAction SilentlyContinue)
        if ($hits.Count -gt 0) { $hits | ForEach-Object { Write-LineReport $_.Line } } else { Write-LineReport "(no match)" }
    } else {
        Write-LineReport "No inventory log file found at $invLog"
    }

    Write-Section "5) Trace from docker compose logs"
    foreach ($svc in @('backend','inventory-service','rabbitmq-worker','order-email-outbox-publisher')) {
        Write-LineReport "--- docker compose logs --tail=300 $svc ---"
        $out = docker compose logs --tail=300 $svc 2>&1
        $matches = $out | ForEach-Object { $_.ToString() } | Where-Object { $_ -like "*$pattern*" }
        if ($matches) { $matches | ForEach-Object { Write-Host $_ } } else { Write-LineReport "(no match)" }
    }

    Write-Section "6) What to look for (same correlation_id)"
    Write-LineReport "Correlation ID : $pattern"
    if ($orderId) { Write-LineReport "Order ID       : $orderId" }
    Write-LineReport "Expected:"
    Write-LineReport " - inventory-service: inventory.grpc_request_received ... ReserveStockBatch (correlation_id=$pattern)"
    Write-LineReport " - inventory-service: inventory.grpc_request_received ... CommitReservation  (correlation_id=$pattern)"
    Write-LineReport " - rabbitmq-worker:   email.processing_started (order_id=$orderId, correlation_id=$pattern)"
    Write-LineReport " - rabbitmq-worker:   email.sent_successfully (order_id=$orderId, correlation_id=$pattern)"
    Write-LineReport "Note: Laravel middleware sets correlation context; explicit app logs appear on worker/errors. Docker logs may show full trace even if file logging not rebuilt."

    $script:exitCode = 0
}
catch {
    Write-LineReport ''; Write-LineReport "ERROR: $($_.Exception.Message)" -ForegroundColor Red; $script:ReportLines.Add("ERROR: $($_.Exception.Message)")
    $script:exitCode = 1
}
finally {
    try {
        $outDir = Split-Path -Parent $OutputFile
        if ($outDir -and -not (Test-Path $outDir)) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
        $script:ReportLines | Set-Content -Path $OutputFile -Encoding UTF8
        Write-Host "Saved report to: $OutputFile"
    } catch {
        Write-Host "Could not save report: $($_.Exception.Message)"
    }
    exit $script:exitCode
}








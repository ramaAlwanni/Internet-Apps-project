[CmdletBinding()]
param(
    [string]$CorrelationId,
    [string]$OrderId,
    [string]$BackendInstance,
    [int]$Minutes = 30,
    [string]$OutputFile = "observability-order-report.txt"
)

$ErrorActionPreference = "Continue"

function Write-Section([string]$Title) {
    Write-Host ""
    Write-Host ("=" * 78) -ForegroundColor DarkCyan
    Write-Host $Title -ForegroundColor Cyan
    Write-Host ("=" * 78) -ForegroundColor DarkCyan
}

function Write-Result([string]$Name, [bool]$Passed, [string]$Details = "") {
    $label = if ($Passed) { "PASS" } else { "CHECK" }
    $color = if ($Passed) { "Green" } else { "Yellow" }
    Write-Host ("[{0}] {1}" -f $label, $Name) -ForegroundColor $color
    if ($Details) { Write-Host $Details }
}

function Invoke-Compose([string[]]$Arguments) {
    & docker compose @Arguments 2>&1
}

Write-Host "Internet Apps - Order Observability Verification" -ForegroundColor Green
Write-Host "This script is read-only. It does not stop, restart, or modify services." -ForegroundColor Gray

if (-not $CorrelationId) {
    $CorrelationId = Read-Host "Paste X-Correlation-ID from the browser Network response headers"
}
if (-not $OrderId) {
    $OrderId = Read-Host "Enter the created Order ID"
}
if (-not $BackendInstance) {
    $BackendInstance = Read-Host "Paste X-Backend-Instance from Network (optional, press Enter to skip)"
}

$CorrelationId = $CorrelationId.Trim()
$OrderId = $OrderId.Trim()
$report = New-Object System.Collections.Generic.List[string]
function Capture([string]$Text) {
    $report.Add($Text)
    Write-Host $Text
}

$started = Get-Date
Capture "Internet Apps Observability Report"
Capture ("Generated: {0}" -f $started.ToString("s"))
Capture ("Order ID: {0}" -f $OrderId)
Capture ("Correlation ID: {0}" -f $CorrelationId)
Capture ("Backend instance from browser: {0}" -f ($(if ($BackendInstance) { $BackendInstance } else { "not provided" })))

Write-Section "1. Docker services and scaled replicas"
$composePs = Invoke-Compose @("ps", "--format", "table")
$composePs | Tee-Object -Variable psOutput | Out-Host
$psText = ($psOutput | Out-String)
Capture "`n--- docker compose ps ---`n$psText"

$backendCount = @($psOutput | Select-String -Pattern "backend[-_]\d+|backend-1|backend-2|backend-3").Count
$workerCount = @($psOutput | Select-String -Pattern "rabbitmq-worker[-_]\d+|rabbitmq-worker-1|rabbitmq-worker-2|rabbitmq-worker-3").Count
Write-Result "Docker Compose status collected" ($psOutput.Count -gt 0)
Write-Result "Three backend replicas visible (best-effort name check)" ($backendCount -ge 3) "Detected matching backend lines: $backendCount"
Write-Result "Three RabbitMQ workers visible (best-effort name check)" ($workerCount -ge 3) "Detected matching worker lines: $workerCount"

Write-Section "2. Prometheus target health"
try {
    $encoded = [uri]::EscapeDataString('up{job=~"laravel|inventory-service|rabbitmq|rabbitmq-queues"}')
    $prom = Invoke-RestMethod "http://localhost:9091/api/v1/query?query=$encoded"
    $promJson = $prom.data.result | ConvertTo-Json -Depth 10
    Capture "`n--- Prometheus up query ---`n$promJson"
    $promJson | Out-Host
    $allUp = @($prom.data.result | Where-Object { $_.value[1] -ne "1" }).Count -eq 0
    Write-Result "Prometheus targets returned" (@($prom.data.result).Count -gt 0)
    Write-Result "Returned targets are UP" $allUp
} catch {
    Write-Result "Prometheus API reachable" $false $_.Exception.Message
}

Write-Section "3. HTTP metrics endpoint"
try {
    $metrics = Invoke-WebRequest "http://localhost:8080/api/metrics" -UseBasicParsing
    $hasHttpMetric = $metrics.Content -match "internet_apps_http_requests_total"
    Write-Result "Laravel /api/metrics returns HTTP $($metrics.StatusCode)" ($metrics.StatusCode -eq 200)
    Write-Result "Laravel HTTP metric exists" $hasHttpMetric
    Capture "Laravel metrics endpoint status: $($metrics.StatusCode)"
} catch {
    Write-Result "Laravel metrics endpoint reachable" $false $_.Exception.Message
}

Write-Section "4. RabbitMQ queue state"
$queueOutput = Invoke-Compose @("exec", "-T", "rabbitmq", "rabbitmqctl", "list_queues", "name", "consumers", "messages", "messages_ready", "messages_unacknowledged")
$queueText = ($queueOutput | Out-String)
$queueOutput | Out-Host
Capture "`n--- RabbitMQ queues ---`n$queueText"
$mainQueueLine = $queueOutput | Select-String "order_emails_queue"
Write-Result "order_emails_queue exists" ($null -ne $mainQueueLine)
if ($mainQueueLine) { Write-Host "Queue line: $mainQueueLine" }

try {
    $detailed = Invoke-WebRequest "http://localhost:15692/metrics/detailed?family=queue_coarse_metrics&queue=%5Eorder_emails_queue%24" -UseBasicParsing
    $readyLine = $detailed.Content -split "`n" | Where-Object { $_ -match "rabbitmq_detailed_queue_messages_ready.*order_emails_queue" }
    Capture "`n--- Detailed queue metric ---`n$($readyLine -join "`n")"
    $readyLine | Out-Host
    Write-Result "RabbitMQ detailed queue metric exists" ($null -ne $readyLine)
} catch {
    Write-Result "RabbitMQ detailed metrics reachable" $false $_.Exception.Message
}

Write-Section "5. Outbox record"
    $outboxCode = "`$o=Modules\Order\Models\OrderEmailOutbox::where('order_id',$OrderId)->latest()->first(); dump(`$o?->toArray());"
$outboxOutput = Invoke-Compose @("exec", "-T", "backend", "php", "artisan", "tinker", "--execute=$outboxCode")
$outboxText = ($outboxOutput | Out-String)
$outboxOutput | Out-Host
Capture "`n--- Outbox lookup ---`n$outboxText"
$hasOutboxCorrelation = $outboxText -match [regex]::Escape($CorrelationId)
$published = $outboxText -match "published"
Write-Result "Outbox record found or returned data" ($outboxText.Length -gt 0)
Write-Result "Outbox contains the same Correlation ID" $hasOutboxCorrelation
Write-Result "Outbox status is published" $published

Write-Section "6. Correlation ID in application logs"
$services = @("backend", "inventory-service", "rabbitmq-worker", "order-email-outbox-publisher")
$logOutput = Invoke-Compose (@("logs", "--since=$($Minutes)m", "--no-color") + $services)
$matchingLogs = @($logOutput | Select-String -SimpleMatch $CorrelationId)
$matchingText = ($matchingLogs | Out-String)
$matchingLogs | Out-Host
Capture "`n--- Matching logs for Correlation ID ---`n$matchingText"
Write-Result "Correlation ID appears in recent logs" ($matchingLogs.Count -gt 0) "Matching log lines: $($matchingLogs.Count)"
Write-Result "Worker started email processing" (@($matchingLogs | Select-String "email.processing_started").Count -gt 0)
Write-Result "Worker sent email successfully" (@($matchingLogs | Select-String "email.sent_successfully").Count -gt 0)
Write-Result "Correlation ID appears in Inventory logs" (@($matchingLogs | Select-String "inventory-service").Count -gt 0)

Write-Section "7. Final interpretation"
$workerSuccess = @($matchingLogs | Select-String "email.sent_successfully").Count -gt 0
$queueZero = [bool]($queueOutput | Select-String "order_emails_queue\s+\S+\s+0\s+0")
if ($workerSuccess) {
    Write-Host "The Order reached the Worker and email.sent_successfully was recorded." -ForegroundColor Green
}
if ($queueZero) {
    Write-Host "The queue appears empty after processing; this is expected after a successful Worker run." -ForegroundColor Green
} else {
    Write-Host "The queue is not confirmed empty by the simple check; inspect the queue table above." -ForegroundColor Yellow
}
Write-Host "For the presentation, show Network headers, this report, Grafana, and Prometheus Targets." -ForegroundColor Cyan

$reportPath = Join-Path (Get-Location) $OutputFile
$report | Set-Content -Path $reportPath -Encoding UTF8
Write-Host ""
Write-Host "Report saved to: $reportPath" -ForegroundColor Green

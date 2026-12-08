<#
  Simulates requirement-2 failure case #3:
  "Reservation succeeded, then order save failed => reserved quantity is returned to warehouse."

  Realistic no-rebuild simulation on running Docker services:
  1) Read real stock from inventory service (gRPC) for a product.
  2) Reserve stock (real ReserveStockBatch call) -> quantity decreases in inventory.
  3) Simulate order-save failure (compensation path) by calling releaseReservation.
  4) Verify quantity returns to original value.

  This uses the same reserve/release primitives used by OrderService:
    reserve() before save, release() in catch when save fails.

  Usage:
    powershell -ExecutionPolicy Bypass -File .\scripts\verify-reservation-release.ps1
    powershell -ExecutionPolicy Bypass -File .\scripts\verify-reservation-release.ps1 -ProductId 1 -Quantity 1
#>
param(
    [int]$ProductId = 1,
    [int]$Quantity = 1
)

$ErrorActionPreference = 'Stop'

function Assert-LastExit {
    param([string]$Step)
    if ($LASTEXITCODE -ne 0) {
        throw "$Step failed (exit code $LASTEXITCODE)."
    }
}

Write-Host "== Requirement 2 / Failure case 3 =="
Write-Host "Simulating: reserve succeeded -> order save failed -> release reservation"
Write-Host "ProductId=$ProductId Quantity=$Quantity"
Write-Host ""

# Ensure backend container is running
$backend = docker compose ps -q backend 2>$null
if ([string]::IsNullOrWhiteSpace($backend)) {
    throw "backend container is not running. Start the stack first (docker compose up -d)."
}

$php = @"
`$g = app(\App\Contracts\Inventory\InventoryGateway::class);
`$pid = $ProductId;
`$qty = $Quantity;
`$before = `$g->getAvailableQuantity(`$pid);
`$rid = (string) \Illuminate\Support\Str::uuid();

// Step 1: real reservation (same gateway call used by GrpcStockManager/OrderService)
`$reserve = `$g->reserveProducts(`$rid, [["product_id" => `$pid, "quantity" => `$qty]]);
`$afterReserve = `$g->getAvailableQuantity(`$pid);

// Step 2: simulate order-save failure after reserve -> compensation release
`$release = `$g->releaseReservation(`$rid);
`$afterRelease = `$g->getAvailableQuantity(`$pid);

echo json_encode([
    'product_id' => `$pid,
    'quantity' => `$qty,
    'before' => `$before,
    'after_reserve' => `$afterReserve,
    'after_release' => `$afterRelease,
    'reservation_id' => `$rid,
    'reserve' => `$reserve,
    'release' => `$release,
], JSON_UNESCAPED_UNICODE);
"@

Write-Host "[1/3] Running real reserve + simulated save-failure + release inside backend container..."
$raw = $php | docker compose exec -T backend php artisan tinker 2>&1
Assert-LastExit "docker compose exec backend php artisan tinker"

# Extract JSON line from tinker output (tinker may prefix lines with "> ")
$lines = $raw | ForEach-Object { $_.ToString() }
$jsonLine = $null
foreach ($line in $lines) {
    if ($line -match '\{.*"product_id".*\}') {
        $start = $line.IndexOf('{')
        $end = $line.LastIndexOf('}')
        if ($start -ge 0 -and $end -gt $start) {
            $jsonLine = $line.Substring($start, $end - $start + 1)
        }
    }
}
if ([string]::IsNullOrWhiteSpace($jsonLine)) {
    Write-Host "Raw output:"
    $lines | ForEach-Object { Write-Host $_ }
    throw "Could not find JSON output from tinker."
}

$result = $jsonLine | ConvertFrom-Json

Write-Host ""
Write-Host "[2/3] Observed result"
Write-Host "  product_id      : $($result.product_id)"
Write-Host "  reservation_id  : $($result.reservation_id)"
Write-Host "  stock before    : $($result.before)"
Write-Host "  stock reserved  : $($result.after_reserve)   (expected: $($result.before - $Quantity))"
Write-Host "  stock released  : $($result.after_release)   (expected: $($result.before))"
Write-Host "  reserve success : $($result.reserve.success) / $($result.reserve.message)"
Write-Host "  release success : $($result.release.success) / $($result.release.message)"
Write-Host ""

$expectedAfterReserve = [int]$result.before - [int]$Quantity
$okReserve = ($result.reserve.success -eq $true)
$okRelease = ($result.release.success -eq $true)
$okDecrement = ([int]$result.after_reserve -eq $expectedAfterReserve)
$okRestored = ([int]$result.after_release -eq [int]$result.before)

Write-Host "[3/3] Verdict"
if ($okReserve -and $okRelease -and $okDecrement -and $okRestored) {
    Write-Host "PASS: reservation reduced stock, then compensation release restored it."
    Write-Host "This matches OrderService catch path: reserve -> save fails -> release(reservationId)."
    exit 0
}

Write-Host "FAIL:"
if (-not $okReserve) { Write-Host "  - reserve did not succeed" }
if (-not $okDecrement) { Write-Host "  - stock did not decrease by quantity after reserve" }
if (-not $okRelease) { Write-Host "  - release did not succeed" }
if (-not $okRestored) { Write-Host "  - stock was not restored after release" }
Write-Host ""
Write-Host "Raw output:"
$raw | ForEach-Object { Write-Host $_ }
exit 1

<#
  Real race-condition proof for Requirement 2:
  "Send multiple requests at the same moment for the last piece; only one should succeed."

  Flow (as requested):
  1) Admin logs in.
  2) Admin creates a product with stock=1 (real API, real image upload).
  3) Race users sign up/login.
  4) Race users send concurrent POST /api/v1/orders requests for that product.
  5) Script prints results and checks inventory stock (no oversell).

  Usage:
    powershell -ExecutionPolicy Bypass -File .\scripts\verify-race-condition.ps1
    powershell -ExecutionPolicy Bypass -File .\scripts\verify-race-condition.ps1 -BaseUrl http://localhost:8080 -Users 2 -Quantity 1

  Notes:
  - Runs against the Docker stack (backend + inventory-service). No rebuild required.
  - Creates temporary data (product + users). It does not delete them.
#>
param(
    [string]$BaseUrl = 'http://localhost:8080',
    [string]$AdminEmail = 'admin@example.test',
    [string]$AdminPassword = 'password',
    [int]$Users = 2,
    [int]$Quantity = 1
)

$ErrorActionPreference = 'Stop'

if ($Users -lt 2) { throw "-Users must be >= 2" }
if ($Quantity -lt 1) { throw "-Quantity must be >= 1" }

$script:CreatedProductId = $null
$script:CreatedUserEmails = @()
$script:CreatedOrderIds = @()
$script:exitCode = 1

function Invoke-RaceCleanup {
    Write-Host ""
    Write-Host "[cleanup] Removing test data created by this run..."
    $oldEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'

    try {
        $productIdSql = if ($script:CreatedProductId) { [string][int]$script:CreatedProductId } else { 'NULL' }
        $orderIdsSql = if ($script:CreatedOrderIds.Count -gt 0) { ($script:CreatedOrderIds | ForEach-Object { [string][int]$_ }) -join ',' } else { '' }
        $emailsSql = if ($script:CreatedUserEmails.Count -gt 0) {
            ($script:CreatedUserEmails | ForEach-Object { "'" + (($_ -replace "'", "''")) + "'" }) -join ','
        } else { '' }

        $sql = "SET FOREIGN_KEY_CHECKS=0;`n"
        if ($orderIdsSql -ne '') {
            $sql += "DELETE FROM order_items WHERE order_id IN ($orderIdsSql);`n"
            $sql += "DELETE FROM orders WHERE id IN ($orderIdsSql);`n"
        }
        if ($emailsSql -ne '') {
            $sql += "DELETE oi FROM order_items oi JOIN orders o ON o.id=oi.order_id WHERE o.user_id IN (SELECT id FROM (SELECT id FROM users WHERE email IN ($emailsSql)) t);`n"
            $sql += "DELETE FROM orders WHERE user_id IN (SELECT id FROM (SELECT id FROM users WHERE email IN ($emailsSql)) t);`n"
            $sql += "DELETE ci FROM cart_items ci JOIN carts c ON c.id=ci.cart_id WHERE c.user_id IN (SELECT id FROM (SELECT id FROM users WHERE email IN ($emailsSql)) t);`n"
            $sql += "DELETE FROM carts WHERE user_id IN (SELECT id FROM (SELECT id FROM users WHERE email IN ($emailsSql)) t);`n"
            $sql += "DELETE FROM personal_access_tokens WHERE tokenable_type='Modules\\\\User\\\\Models\\\\User' AND tokenable_id IN (SELECT id FROM (SELECT id FROM users WHERE email IN ($emailsSql)) t);`n"
            $sql += "DELETE FROM model_has_roles WHERE model_type='Modules\\\\User\\\\Models\\\\User' AND model_id IN (SELECT id FROM (SELECT id FROM users WHERE email IN ($emailsSql)) t);`n"
            $sql += "DELETE FROM users WHERE email IN ($emailsSql);`n"
        }
        if ($script:CreatedProductId) {
            $productIdToClean = [int]$script:CreatedProductId
            $sql += "DELETE FROM order_items WHERE product_id = $productIdToClean;`n"
            $sql += "DELETE FROM cart_items WHERE product_id = $productIdToClean;`n"
            $sql += "DELETE FROM products WHERE id = $productIdToClean;`n"
        }
        $sql += "SET FOREIGN_KEY_CHECKS=1;`n"

        # Delete product image file (best effort)
        if ($script:CreatedProductId) {
            $productIdToClean = [int]$script:CreatedProductId
            $imgSql = "SELECT photo FROM products WHERE id=$productIdToClean LIMIT 1;"
            # (product may already be gone; ignore)
            $imgRaw = $imgSql | docker compose exec -T mysql-primary mysql -N -uroot -plocal_root_password "Internet-app" 2>&1
            $imgPath = (($imgRaw | ForEach-Object { $_.ToString() }) | Where-Object { $_ -and $_ -notmatch 'Warning' -and $_ -notmatch '^ERROR' } | Select-Object -First 1)
            if ($imgPath) {
                $imgPath = $imgPath.Trim()
                if ($imgPath -match '^products/') {
                    $null = docker compose exec -T backend sh -lc "rm -f 'storage/app/public/$imgPath'" 2>&1
                    Write-Host "  removed image: $imgPath"
                }
            }
        }

        $null = $sql | docker compose exec -T mysql-primary mysql -uroot -plocal_root_password "Internet-app" 2>&1
        Write-Host "  main DB cleanup done"

        if ($script:CreatedProductId) {
            $productIdToClean = [int]$script:CreatedProductId
            $invSql = "DELETE FROM reservation_items WHERE product_id=$productIdToClean; DELETE FROM inventory_items WHERE product_id=$productIdToClean;"
            $null = $invSql | docker compose exec -T inventory-db mysql -uinventory -pinventory_dev_password inventory_db 2>&1
            Write-Host "  inventory DB cleanup done (product_id=$productIdToClean)"
        }
    } catch {
        Write-Host "  cleanup warning: $($_.Exception.Message)"
    } finally {
        $ErrorActionPreference = $oldEAP
    }
}

function Read-JsonFromMixedOutput([object[]]$Lines, [string]$RequiredField) {
    $textLines = $Lines | ForEach-Object { $_.ToString() }
    # Prefer a pure JSON line
    foreach ($line in ($textLines | Where-Object { $_ -match '^\s*\{.*\}\s*$' })) {
        $trim = $line.Trim()
        if ($trim -match [regex]::Escape('"' + $RequiredField + '"')) {
            try { return ($trim | ConvertFrom-Json) } catch {}
        }
    }
    # Fallback: extract JSON object containing the field
    foreach ($line in $textLines) {
        if ($line -match [regex]::Escape('"' + $RequiredField + '"') -and $line.Contains('{') -and $line.Contains('}')) {
            $start = $line.IndexOf('{')
            $end = $line.LastIndexOf('}')
            if ($start -ge 0 -and $end -gt $start) {
                $candidate = $line.Substring($start, $end - $start + 1)
                try { return ($candidate | ConvertFrom-Json) } catch {}
            }
        }
    }
    return $null
}

function Invoke-JsonApi {
    param(
        [string]$Method,
        [string]$Url,
        [hashtable]$Body = $null,
        [string]$Token = $null
    )
    $headers = @{ Accept = 'application/json' }
    if ($Token) { $headers['Authorization'] = "Bearer $Token" }
    $json = $null
    if ($Body -ne $null) { $json = ($Body | ConvertTo-Json -Depth 10 -Compress) }

    try {
        if ($null -ne $json) {
            $resp = Invoke-WebRequest -Uri $Url -Method $Method -ContentType 'application/json' -Body $json -Headers $headers -UseBasicParsing -TimeoutSec 30
        } else {
            $resp = Invoke-WebRequest -Uri $Url -Method $Method -Headers $headers -UseBasicParsing -TimeoutSec 30
        }
        $content = $null
        try { $content = $resp.Content | ConvertFrom-Json } catch { $content = $resp.Content }
        return [pscustomobject]@{ Status = [int]$resp.StatusCode; Body = $content; Raw = $resp.Content }
    } catch {
        $resp = $_.Exception.Response
        if ($null -eq $resp) { throw }
        $status = [int]$resp.StatusCode
        $raw = ''
        try {
            $reader = New-Object System.IO.StreamReader($resp.GetResponseStream())
            $raw = $reader.ReadToEnd()
            $reader.Close()
        } catch {}
        $content = $null
        try { $content = $raw | ConvertFrom-Json } catch { $content = $raw }
        return [pscustomobject]@{ Status = $status; Body = $content; Raw = $raw }
    }
}

function Get-InventoryStock([int]$ProductIdToCheck) {
    # Use single-quoted PHP template and replace placeholder to avoid PowerShell interpolation bugs ($productIdToClean, $p, etc.)
    $php = @'
$g = app(\App\Contracts\Inventory\InventoryGateway::class);
$productIdToClean = __PID__;
echo json_encode(['product_id' => $productIdToClean, 'stock' => $g->getAvailableQuantity($productIdToClean)], JSON_UNESCAPED_UNICODE);
'@
    $php = $php.Replace('__PID__', [string]$ProductIdToCheck)

    $oldEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $raw = $php | docker compose exec -T backend php artisan tinker 2>&1
    $exit = $LASTEXITCODE
    $ErrorActionPreference = $oldEAP

    $lines = @($raw | ForEach-Object { $_.ToString() })
    $json = Read-JsonFromMixedOutput -Lines $lines -RequiredField 'stock'
    if ($null -ne $json) { return $json }

    $rawText = ($lines -join "`n")
    throw "Could not read stock from inventory (exit=$exit). Raw output:`n$rawText"
}

function New-TestImageFile([string]$Path) {
    # Create a tiny valid PNG (Windows PowerShell 5.1 has System.Drawing)
    Add-Type -AssemblyName System.Drawing
    $bmp = New-Object System.Drawing.Bitmap 1, 1
    try {
        $bmp.SetPixel(0, 0, [System.Drawing.Color]::FromArgb(255, 220, 40, 40))
        $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $bmp.Dispose()
    }
}

function Get-FirstCategoryId([string]$BaseUrl, [string]$AdminToken) {
    $resp = Invoke-JsonApi -Method GET -Url "$BaseUrl/api/v1/products/categories?per_page=50" -Token $AdminToken
    if ($resp.Status -lt 200 -or $resp.Status -ge 300) {
        throw "Failed to list categories (status $($resp.Status)): $($resp.Raw)"
    }

    # Try common shapes: data.data[0].id (paginator) or data[0].id
    try {
        $items = $resp.Body.data.data
        if ($items -and $items.Count -gt 0 -and $items[0].id) { return [int]$items[0].id }
    } catch {}
    try {
        $items = $resp.Body.data
        if ($items -and $items.Count -gt 0 -and $items[0].id) { return [int]$items[0].id }
    } catch {}

    # Fallback: create a category via admin API
    $name = "race-proof-cat-" + [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $create = Invoke-JsonApi -Method POST -Url "$BaseUrl/api/v1/products/categories" -Token $AdminToken -Body @{ name = $name }
    if ($create.Status -ge 200 -and $create.Status -lt 300) {
        try { if ($create.Body.data.id) { return [int]$create.Body.data.id } } catch {}
        try { if ($create.Body.id) { return [int]$create.Body.id } } catch {}
    }
    throw "No category found and could not create one. Categories response: $($resp.Raw) ; Create response: $($create.Raw)"
}

function New-RaceProduct([string]$BaseUrl, [string]$AdminToken, [int]$Stock) {
    $categoryId = Get-FirstCategoryId -BaseUrl $BaseUrl -AdminToken $AdminToken
    $tmpImg = Join-Path ([System.IO.Path]::GetTempPath()) ("race-product-" + [Guid]::NewGuid().ToString('N') + ".png")
    New-TestImageFile -Path $tmpImg

    Add-Type -AssemblyName System.Net.Http
    $client = [System.Net.Http.HttpClient]::new()
    $client.Timeout = [TimeSpan]::FromSeconds(30)
    $fileStream = $null
    try {
        $form = [System.Net.Http.MultipartFormDataContent]::new()
        $name = 'Race Proof Product ' + [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        $desc = 'Temporary product for race condition proof (stock=1)'

        $form.Add([System.Net.Http.StringContent]::new($name, [System.Text.Encoding]::UTF8), 'name')
        $form.Add([System.Net.Http.StringContent]::new('9.99', [System.Text.Encoding]::UTF8), 'price')
        $form.Add([System.Net.Http.StringContent]::new($desc, [System.Text.Encoding]::UTF8), 'description')
        $form.Add([System.Net.Http.StringContent]::new([string]$Stock, [System.Text.Encoding]::UTF8), 'stock')
        $form.Add([System.Net.Http.StringContent]::new([string]$categoryId, [System.Text.Encoding]::UTF8), 'category_id')

        $fileStream = [System.IO.File]::OpenRead($tmpImg)
        $fileContent = [System.Net.Http.StreamContent]::new($fileStream)
        $fileContent.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse('image/png')
        $form.Add($fileContent, 'photo', [System.IO.Path]::GetFileName($tmpImg))

        $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, "$BaseUrl/api/v1/products")
        $req.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $AdminToken)
        $req.Headers.Accept.Add([System.Net.Http.Headers.MediaTypeWithQualityHeaderValue]::new('application/json'))
        $req.Content = $form

        $resp = $client.SendAsync($req).Result
        $raw = $resp.Content.ReadAsStringAsync().Result
        $body = $null
        try { $body = $raw | ConvertFrom-Json } catch { $body = $raw }

        if ([int]$resp.StatusCode -lt 200 -or [int]$resp.StatusCode -ge 300) {
            throw "Admin product creation failed (status $([int]$resp.StatusCode)): $raw"
        }

        $productId = $null
        try { $productId = [int]$body.data.id } catch {}
        if (-not $productId) {
            try { $productId = [int]$body.id } catch {}
        }
        if (-not $productId) { throw "Could not parse created product id. Raw: $raw" }

        return [pscustomobject]@{
            ProductId = $productId
            Name = $name
            CategoryId = $categoryId
            Raw = $raw
        }
    } finally {
        if ($fileStream) { $fileStream.Dispose() }
        $client.Dispose()
        Remove-Item -LiteralPath $tmpImg -ErrorAction SilentlyContinue
    }
}

Write-Host "== Requirement 2 / Real race-condition proof =="
Write-Host "BaseUrl=$BaseUrl AdminEmail=$AdminEmail ConcurrentUsers=$Users Quantity=$Quantity"
Write-Host ""

try {
# 0) Preflight
$oldEapPre = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$backend = docker compose ps -q backend 2>&1
$ErrorActionPreference = $oldEapPre
if ([string]::IsNullOrWhiteSpace(($backend | Out-String).Trim())) {
    throw "backend container is not running. Start the stack first (docker compose up -d)."
}

# 1) Admin login
Write-Host "[1/6] Logging in as admin..."
$adminLogin = Invoke-JsonApi -Method POST -Url "$BaseUrl/api/v1/users/sign-in" -Body @{ email = $AdminEmail; password = $AdminPassword }
if ($adminLogin.Status -ne 200 -and $adminLogin.Status -ne 201) {
    throw "Admin login failed (status $($adminLogin.Status)): $($adminLogin.Raw)"
}
$adminToken = $null
try { $adminToken = $adminLogin.Body.data.token } catch {}
if (-not $adminToken) { try { $adminToken = $adminLogin.Body.token } catch {} }
if (-not $adminToken) { try { $adminToken = $adminLogin.Body.access_token } catch {} }
if (-not $adminToken) { throw "Could not extract admin token. Raw: $($adminLogin.Raw)" }
Write-Host "  admin logged in: $AdminEmail"

# 2) Admin creates product with stock=1
Write-Host ""
Write-Host "[2/6] Admin creating product with stock=$Quantity..."
$product = New-RaceProduct -BaseUrl $BaseUrl -AdminToken $adminToken -Stock $Quantity
$productId = [int]$product.ProductId
$script:CreatedProductId = $productId
Write-Host "  product created: id=$productId name='$($product.Name)' category_id=$($product.CategoryId)"

# 3) Read real stock from inventory
Write-Host ""
Write-Host "[3/6] Checking real inventory stock for product $productId..."
$stockInfo = Get-InventoryStock -ProductIdToCheck $productId
$stockBefore = [int]$stockInfo.stock
Write-Host "  inventory stock before race: $stockBefore"
if ($stockBefore -ne $Quantity) {
    Write-Host "  WARNING: stock is $stockBefore (expected $Quantity)."
    if ($stockBefore -gt $Quantity) {
        $extra = $stockBefore - $Quantity
        Write-Host "  Normalizing: reserving extra $extra unit(s) so exactly $Quantity remains (real reserve call)..."
        $normalizePhp = @'
$g = app(\App\Contracts\Inventory\InventoryGateway::class);
$rid = (string) \Illuminate\Support\Str::uuid();
$res = $g->reserveProducts($rid, [['product_id' => __PID__, 'quantity' => __QTY__]]);
echo json_encode(['ok' => (bool)($res['success'] ?? false), 'reservation_id' => $rid, 'result' => $res], JSON_UNESCAPED_UNICODE);
'@
        $normalizePhp = $normalizePhp.Replace('__PID__', [string]$productId).Replace('__QTY__', [string]$extra)
        $oldEAP = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        $normRaw = $normalizePhp | docker compose exec -T backend php artisan tinker 2>&1
        $ErrorActionPreference = $oldEAP
        $normJson = Read-JsonFromMixedOutput -Lines @($normRaw | ForEach-Object { $_.ToString() }) -RequiredField 'ok'
        if ($null -eq $normJson -or -not $normJson.ok) {
            $normText = (($normRaw | ForEach-Object { $_.ToString() }) -join "`n")
            throw "Failed to normalize stock to $Quantity. Raw:`n$normText"
        }
        $stockInfo = Get-InventoryStock -ProductIdToCheck $productId
        $stockBefore = [int]$stockInfo.stock
        Write-Host "  stock after normalization: $stockBefore (target: $Quantity)"
    }
    if ($stockBefore -ne $Quantity) {
        throw "Product stock is $stockBefore but expected $Quantity for a strict last-piece race proof."
    }
}

# 4) Create/login race users
Write-Host ""
Write-Host "[4/6] Creating/signing in $Users race users..."
$tokens = @()
for ($i = 1; $i -le $Users; $i++) {
    $suffix = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    $email = "race+$suffix-$i@example.com"
    $password = 'RacePass123!'
    $signup = Invoke-JsonApi -Method POST -Url "$BaseUrl/api/v1/users/sign-up" -Body @{
        name = "Race User $i"
        email = $email
        password = $password
        password_confirmation = $password
    }
    if ($signup.Status -ne 201 -and $signup.Status -ne 200) {
        throw "Signup failed for $email (status $($signup.Status)): $($signup.Raw)"
    }
    $token = $null
    try { $token = $signup.Body.data.token } catch {}
    if (-not $token) { try { $token = $signup.Body.token } catch {} }
    if (-not $token) { try { $token = $signup.Body.access_token } catch {} }
    if (-not $token) { throw "Could not extract token for $email. Raw: $($signup.Raw)" }
    $tokens += [pscustomobject]@{ Email = $email; Token = $token }
    $script:CreatedUserEmails += $email
    Write-Host "  user $i ready: $email"
    Start-Sleep -Milliseconds 20
}

# 5) Fire concurrent orders
Write-Host ""
Write-Host "[5/6] Sending $Users concurrent POST /api/v1/orders requests for the same last piece..."
Add-Type -AssemblyName System.Net.Http
$client = [System.Net.Http.HttpClient]::new()
$client.Timeout = [TimeSpan]::FromSeconds(30)

$tasks = @()
for ($i = 0; $i -lt $Users; $i++) {
    $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, "$BaseUrl/api/v1/orders")
    $req.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $tokens[$i].Token)
    $req.Headers.Accept.Add([System.Net.Http.Headers.MediaTypeWithQualityHeaderValue]::new('application/json'))
    $req.Headers.Add('X-Correlation-ID', "race-proof-$productId-$([Guid]::NewGuid().ToString('N'))-$i")
    $payload = @{ items = @(@{ product_id = $productId; quantity = $Quantity }) } | ConvertTo-Json -Depth 10 -Compress
    $req.Content = [System.Net.Http.StringContent]::new($payload, [System.Text.Encoding]::UTF8, 'application/json')
    $tasks += $client.SendAsync($req)
}

$sw = [System.Diagnostics.Stopwatch]::StartNew()
[System.Threading.Tasks.Task]::WaitAll($tasks)
$sw.Stop()

Write-Host "  elapsed wait: $($sw.ElapsedMilliseconds) ms"
$results = @()
for ($i = 0; $i -lt $tasks.Count; $i++) {
    $resp = $tasks[$i].Result
    $bodyRaw = $resp.Content.ReadAsStringAsync().Result
    $body = $null
    try { $body = $bodyRaw | ConvertFrom-Json } catch { $body = $bodyRaw }
    $msg = $null; try { $msg = $body.message } catch {}
    $orderId = $null; try { $orderId = $body.data.id } catch {}
    if ($orderId) { $script:CreatedOrderIds += [int]$orderId }
    $results += [pscustomobject]@{
        User = $tokens[$i].Email
        Status = [int]$resp.StatusCode
        OrderId = $orderId
        Message = $msg
        Raw = $bodyRaw
    }
    Write-Host "  user$($i+1): status=$([int]$resp.StatusCode) orderId=$orderId message=$msg"
}

# 6) Check stock after
Write-Host ""
Write-Host "[6/6] Checking inventory stock after race..."
$stockAfterInfo = Get-InventoryStock -ProductIdToCheck $productId
$stockAfter = [int]$stockAfterInfo.stock
Write-Host "  inventory stock after race: $stockAfter"

$successCount = @($results | Where-Object { $_.Status -eq 201 -or $_.Status -eq 200 }).Count
$rejectCount = @($results | Where-Object { $_.Status -eq 409 -or $_.Status -eq 400 -or $_.Status -eq 422 }).Count
$otherCount = $results.Count - $successCount - $rejectCount

$maxPossibleSuccess = [Math]::Floor($stockBefore / $Quantity)
if ($maxPossibleSuccess -lt 0) { $maxPossibleSuccess = 0 }
$expectedAfter = $stockBefore - ($successCount * $Quantity)

Write-Host ""
Write-Host "Summary:"
Write-Host "  product_id        : $productId"
Write-Host "  success responses : $successCount"
Write-Host "  rejected responses: $rejectCount"
Write-Host "  other responses   : $otherCount"
Write-Host "  stock before      : $stockBefore"
Write-Host "  stock after       : $stockAfter"
Write-Host "  expected after    : $expectedAfter (before - success*quantity)"

$pass = ($successCount -eq 1) -and ($rejectCount -eq ($Users - 1)) -and ($otherCount -eq 0) -and ($stockAfter -eq $expectedAfter) -and ($stockAfter -ge 0)

if ($pass) {
    Write-Host ""
    Write-Host "PASS: real race condition proven. Only 1 order succeeded on the last piece; others were rejected; stock has no oversell."
    $script:exitCode = 0
} else {
    Write-Host ""
    Write-Host "FAIL or inconclusive."
    Write-Host "Raw responses:"
    $results | ForEach-Object { Write-Host "----"; Write-Host $_.Raw }
    $script:exitCode = 1
}
} catch {
    Write-Host ""
    Write-Host "ERROR: $($_.Exception.Message)"
    $script:exitCode = 1
} finally {
    Invoke-RaceCleanup
}

exit $script:exitCode


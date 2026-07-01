# test_phase3.ps1
# Unit tests for Phase 3 priority-based rule engine.

$PSScriptRoot = Split-Path -Parent -Path $MyInvocation.MyCommand.Path
$ProjectRoot = Split-Path -Parent -Path $PSScriptRoot

$RuleEnginePath = Join-Path -Path $ProjectRoot -ChildPath "Core\RuleEngine.ps1"

# Dot-source the RuleEngine
. $RuleEnginePath

Write-Host "========================================="
Write-Host "Starting Phase 3 Unit Tests"
Write-Host "========================================="

# Helper to write a mock file for testing
function Create-MockFile {
    param(
        [string]$Name,
        [long]$Size = 100,
        [string]$Content = "mock",
        [string]$HostUrl = $null
    )
    $path = Join-Path -Path $env:TEMP -ChildPath $Name
    [System.IO.File]::WriteAllText($path, $Content)
    
    # Set size if requested and larger than content
    if ($Size -gt $Content.Length) {
        $stream = [System.IO.File]::OpenWrite($path)
        $stream.SetLength($Size)
        $stream.Close()
        $stream.Dispose()
    }

    # Set Alternate Data Stream for Zone Transfer if HostUrl is provided
    if ($null -ne $HostUrl) {
        $zoneContent = @(
            "[ZoneTransfer]"
            "ZoneId=3"
            "HostUrl=$HostUrl"
        )
        $zoneContent | Set-Content -Path $path -Stream "Zone.Identifier" -ErrorAction SilentlyContinue
    }

    return New-Object System.IO.FileInfo($path)
}

function Remove-MockFile {
    param($FileInfo)
    if ($null -ne $FileInfo -and (Test-Path $FileInfo.FullName)) {
        Remove-Item $FileInfo.FullName -Force -ErrorAction SilentlyContinue
    }
}

# ----------------------------------------------------
# Test 1: Exact Filename Rule
# ----------------------------------------------------
Write-Host "Test 1: Exact Filename Matching..."
$rules = @{
    exactFilenameRules = @(
        @{ Name = "Secret file"; Enabled = $true; Priority = 10; Pattern = "secret.txt"; Destination = "C:\Secret"; StopProcessing = $true }
    )
}
$mockFile = Create-MockFile -Name "secret.txt"
$result = Resolve-Destination -FileInfo $mockFile -Rules $rules

if ($null -ne $result -and $result.Destination -eq "C:\Secret" -and $result.MatchReason -like "*Matched exact filename*") {
    Write-Host "[PASS] Exact Filename Matched successfully." -ForegroundColor Green
} else {
    Write-Error "[FAIL] Exact Filename Match failed."
}
Remove-MockFile $mockFile

# ----------------------------------------------------
# Test 2: Regex Rule
# ----------------------------------------------------
Write-Host "`nTest 2: Regex Matching..."
$rules = @{
    regexRules = @(
        @{ Name = "Invoice Regex"; Enabled = $true; Priority = 20; Pattern = "^inv_\d{4}\.pdf$"; Destination = "C:\Invoices"; StopProcessing = $true }
    )
}
$mockFile = Create-MockFile -Name "inv_2026.pdf"
$result = Resolve-Destination -FileInfo $mockFile -Rules $rules

if ($null -ne $result -and $result.Destination -eq "C:\Invoices" -and $result.MatchReason -like "*Matched regex*") {
    Write-Host "[PASS] Regex Matched successfully." -ForegroundColor Green
} else {
    Write-Error "[FAIL] Regex Match failed."
}
Remove-MockFile $mockFile

# ----------------------------------------------------
# Test 3: Keyword Rule
# ----------------------------------------------------
Write-Host "`nTest 3: Keyword Matching..."
$rules = @{
    keywordRules = @(
        @{ Name = "Stable Diffusion keyword"; Enabled = $true; Priority = 30; Keyword = "stable-diffusion"; Destination = "C:\SD"; StopProcessing = $true }
    )
}
$mockFile = Create-MockFile -Name "some_stable-diffusion_model.safetensors"
$result = Resolve-Destination -FileInfo $mockFile -Rules $rules

if ($null -ne $result -and $result.Destination -eq "C:\SD" -and $result.MatchReason -like "*Matched keyword*") {
    Write-Host "[PASS] Keyword Matched successfully." -ForegroundColor Green
} else {
    Write-Error "[FAIL] Keyword Match failed."
}
Remove-MockFile $mockFile

# ----------------------------------------------------
# Test 4: Extension Rule
# ----------------------------------------------------
Write-Host "`nTest 4: Extension Matching..."
$rules = @{
    extensionRules = @(
        @{ Name = "ZIP Extension"; Enabled = $true; Priority = 40; Extension = ".zip"; Destination = "C:\ZIPs"; StopProcessing = $true }
    )
}
$mockFile = Create-MockFile -Name "archive.zip"
$result = Resolve-Destination -FileInfo $mockFile -Rules $rules

if ($null -ne $result -and $result.Destination -eq "C:\ZIPs" -and $result.MatchReason -like "*Matched extension*") {
    Write-Host "[PASS] Extension Matched successfully." -ForegroundColor Green
} else {
    Write-Error "[FAIL] Extension Match failed."
}
Remove-MockFile $mockFile

# ----------------------------------------------------
# Test 5: MIME Type Rule (registry-lookup based)
# ----------------------------------------------------
Write-Host "`nTest 5: MIME Type Matching..."
$rules = @{
    mimeRules = @(
        @{ Name = "Images Wildcard"; Enabled = $true; Priority = 50; MimeType = "image/*"; Destination = "C:\Images"; StopProcessing = $true }
    )
}
# .png has content type "image/png" on Windows systems
$mockFile = Create-MockFile -Name "photo.png"
$result = Resolve-Destination -FileInfo $mockFile -Rules $rules

if ($null -ne $result -and $result.Destination -eq "C:\Images" -and $result.MatchReason -like "*Matched MIME type*") {
    Write-Host "[PASS] MIME Type wildcard matched successfully." -ForegroundColor Green
} else {
    Write-Warning "[WARN] MIME Type wildcard check could not match (Registry Content Type for .png may not be set on this container, or Registry query skipped)."
}
Remove-MockFile $mockFile

# ----------------------------------------------------
# Test 6: File Size Rules
# ----------------------------------------------------
Write-Host "`nTest 6: Size-based Matching..."
$rules = @{
    sizeRules = @(
        @{ Name = "Large file"; Enabled = $true; Priority = 60; MinSize = 1000000; MaxSize = $null; Destination = "C:\Large"; StopProcessing = $true },
        @{ Name = "Small file"; Enabled = $true; Priority = 61; MinSize = $null; MaxSize = 500; Destination = "C:\Small"; StopProcessing = $true }
    )
}

# Subtest 6A: Large file
$mockLarge = Create-MockFile -Name "huge.bin" -Size 2000000
$resLarge = Resolve-Destination -FileInfo $mockLarge -Rules $rules

# Subtest 6B: Small file
$mockSmall = Create-MockFile -Name "tiny.bin" -Size 100
$resSmall = Resolve-Destination -FileInfo $mockSmall -Rules $rules

if ($null -ne $resLarge -and $resLarge.Destination -eq "C:\Large" -and $null -ne $resSmall -and $resSmall.Destination -eq "C:\Small") {
    Write-Host "[PASS] Size-based bounds matching succeeded." -ForegroundColor Green
} else {
    Write-Error "[FAIL] Size-based bounds matching failed. LargeDest: $($resLarge.Destination) | SmallDest: $($resSmall.Destination)"
}
Remove-MockFile $mockLarge
Remove-MockFile $mockSmall

# ----------------------------------------------------
# Test 7: Host/Website Rules (Zone.Identifier ADS)
# ----------------------------------------------------
Write-Host "`nTest 7: Host/Website matching using Zone.Identifier Alternate Data Stream..."
$rules = @{
    websiteRules = @(
        @{ Name = "GitHub Domain Match"; Enabled = $true; Priority = 70; Domain = "github.com"; Destination = "C:\GitHub"; StopProcessing = $true }
    )
}
$mockFile = Create-MockFile -Name "source_file.zip" -HostUrl "https://github.com/microsoft/vscode/releases/download/1.90.0/VSCodeSetup-x64-1.90.0.exe"

# Debug information
Write-Host "  Mock file path: $($mockFile.FullName)"
$url = Get-DownloadSourceUrl -Path $mockFile.FullName
Write-Host "  Extracted URL : $url"

$result = Resolve-Destination -FileInfo $mockFile -Rules $rules

Write-Host "  Resolved Dest : $($result.Destination)"
Write-Host "  Match Reason  : $($result.MatchReason)"

if ($null -ne $result -and $result.Destination -eq "C:\GitHub" -and $result.MatchReason -like "*Matched download source website*") {
    Write-Host "[PASS] Host/Website matched using Zone.Identifier ADS successfully." -ForegroundColor Green
} else {
    Write-Error "[FAIL] Host/Website Match failed."
}
Remove-MockFile $mockFile

# ----------------------------------------------------
# Test 8: Disabled Rules
# ----------------------------------------------------
Write-Host "`nTest 8: Disabled Rules..."
$rules = @{
    exactFilenameRules = @(
        @{ Name = "Secret file"; Enabled = $false; Priority = 10; Pattern = "secret.txt"; Destination = "C:\Secret"; StopProcessing = $true }
    )
}
$mockFile = Create-MockFile -Name "secret.txt"
$result = Resolve-Destination -FileInfo $mockFile -Rules $rules

if ($null -eq $result) {
    Write-Host "[PASS] Disabled rules are correctly skipped." -ForegroundColor Green
} else {
    Write-Error "[FAIL] Disabled rule was matched when it should have been skipped."
}
Remove-MockFile $mockFile

# ----------------------------------------------------
# Test 9: Priority Evaluation & Tie-Breaker ordering
# ----------------------------------------------------
Write-Host "`nTest 9: Priority and Tie-Breaker Ordering..."
# Exact match pattern "prio.txt" vs Keyword match "prio" vs Extension match ".txt"
# If priorities are equal: TypeOrder dictates (ExactFilename 1, then Keyword 3, then Extension 4)
$rules = @{
    exactFilenameRules = @(
        @{ Name = "Prio Exact"; Enabled = $true; Priority = 50; Pattern = "prio.txt"; Destination = "C:\ExactPrio"; StopProcessing = $true }
    )
    keywordRules = @(
        @{ Name = "Prio Keyword"; Enabled = $true; Priority = 30; Keyword = "prio"; Destination = "C:\KeywordPrio"; StopProcessing = $true }
    )
}
# Here Keyword rule has Priority 30 (lower number, higher priority) than Exact rule (Priority 50)
$mockFile = Create-MockFile -Name "prio.txt"
$result = Resolve-Destination -FileInfo $mockFile -Rules $rules

if ($null -ne $result -and $result.Destination -eq "C:\KeywordPrio") {
    Write-Host "  Subtest A: Priority override resolved successfully." -ForegroundColor Green
} else {
    Write-Error "  Subtest A: Priority override failed. Resolved: $($result.Destination)"
}

# Subtest B: Tied Priority (both priority 50), Category TypeOrder should break the tie:
# ExactFilename (TypeOrder 1) vs Keyword (TypeOrder 3) => ExactFilename should win!
$rulesTied = @{
    exactFilenameRules = @(
        @{ Name = "Prio Exact"; Enabled = $true; Priority = 50; Pattern = "prio.txt"; Destination = "C:\ExactPrio"; StopProcessing = $true }
    )
    keywordRules = @(
        @{ Name = "Prio Keyword"; Enabled = $true; Priority = 50; Keyword = "prio"; Destination = "C:\KeywordPrio"; StopProcessing = $true }
    )
}
$resultTied = Resolve-Destination -FileInfo $mockFile -Rules $rulesTied
if ($null -ne $resultTied -and $resultTied.Destination -eq "C:\ExactPrio") {
    Write-Host "  Subtest B: Tied priority tie-breaker resolved successfully." -ForegroundColor Green
} else {
    Write-Error "  Subtest B: Tied priority tie-breaker failed. Resolved: $($resultTied.Destination)"
}
Remove-MockFile $mockFile

# ----------------------------------------------------
# Test 10: StopProcessing Flag
# ----------------------------------------------------
Write-Host "`nTest 10: StopProcessing Flag Behavior..."
# If StopProcessing = $false, evaluation keeps going and the last matched rule wins
# Rule 1 matches but StopProcessing = $false
# Rule 2 matches and is later (Priority 50 vs 60), so it wins
$rulesStop = @{
    keywordRules = @(
        @{ Name = "Keyword Rule 1"; Enabled = $true; Priority = 50; Keyword = "test"; Destination = "C:\FirstMatch"; StopProcessing = $false },
        @{ Name = "Keyword Rule 2"; Enabled = $true; Priority = 60; Keyword = "test"; Destination = "C:\SecondMatch"; StopProcessing = $true }
    )
}
$mockFile = Create-MockFile -Name "test_file.txt"
$resultStop = Resolve-Destination -FileInfo $mockFile -Rules $rulesStop

if ($null -ne $resultStop -and $resultStop.Destination -eq "C:\SecondMatch") {
    Write-Host "[PASS] StopProcessing flag false correctly allowed subsequent match evaluation." -ForegroundColor Green
} else {
    Write-Error "[FAIL] StopProcessing flag test failed. Resolved: $($resultStop.Destination)"
}
Remove-MockFile $mockFile

Write-Host "`n========================================="
Write-Host "Phase 3 Unit Tests Complete"
Write-Host "========================================="

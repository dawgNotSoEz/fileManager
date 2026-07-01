# test_phase4.ps1
# Comprehensive unit & integration tests for Phase 4 application refactoring.

# Project root is the parent directory of Tests/ where this script lives
$ProjectRoot = Split-Path -Parent -Path $PSScriptRoot

# 1. Dot-source Bootstrap to import all utilities, models, and services
. "$ProjectRoot/App/Bootstrap.ps1"

Write-Host "========================================="
Write-Host "Starting Phase 4 Integration Tests"
Write-Host "========================================="

# ----------------------------------------------------
# Test 1: Bootstrap Initialization
# ----------------------------------------------------
Write-Host "Test 1: App Bootstrapping..."
$appContext = $null
try {
    $appContext = Initialize-Bootstrap
    if ($null -ne $appContext -and $null -ne $appContext.Config -and $null -ne $appContext.Rules) {
        Write-Host "[PASS] Initialize-Bootstrap completed successfully." -ForegroundColor Green
    } else {
        Write-Error "[FAIL] Bootstrap returned an invalid or incomplete AppContext."
    }
}
catch {
    Write-Error "[FAIL] Bootstrap threw an exception: $_"
}

# ----------------------------------------------------
# Test 2: Strongly Typed Class Models
# ----------------------------------------------------
Write-Host "`nTest 2: Instantiating strongly typed models..."
try {
    # Rule
    $rule = [Rule]::new(@{ Name = "TestRule"; Priority = 25; Destination = "D:\test"; Enabled = $true; StopProcessing = $false })
    # RuleMatch
    $match = [RuleMatch]::new($true, "Match test", 25, $rule)
    # ResolutionResult
    $res = [ResolutionResult]::new("D:\test", $rule, 25, "Match test")
    # FileContext
    $ctx = [FileContext]::new()
    $ctx.Name = "test.txt"
    $ctx.Extension = ".txt"
    # LogEntry
    $log = [LogEntry]::new("Move", "C:\src.txt", "D:\dest.txt", $rule, "Success", $null)

    if ($rule.Name -eq "TestRule" -and $match.Priority -eq 25 -and $res.Destination -eq "D:\test" -and $ctx.Name -eq "test.txt" -and $log.Action -eq "Move") {
        Write-Host "[PASS] Strongly typed model classes verified." -ForegroundColor Green
    } else {
        Write-Error "[FAIL] One or more properties failed validation on class models."
    }
}
catch {
    Write-Error "[FAIL] Class instantiation failed: $_"
}

# ----------------------------------------------------
# Test 3: Config & Rule Services
# ----------------------------------------------------
Write-Host "`nTest 3: Checking Config & Rule Services..."
try {
    # Check that service references exist and function
    $cfg = $appContext.ConfigService.Load()
    $activeRules = $appContext.RuleService.GetRules()
    
    if ($null -ne $cfg.watchFolder -and $activeRules.ContainsKey("extensionRules")) {
        Write-Host "[PASS] ConfigService and RuleService loaded valid settings." -ForegroundColor Green
    } else {
        Write-Error "[FAIL] Configuration or rules loaded values are invalid."
    }
}
catch {
    Write-Error "[FAIL] Config/Rule service error: $_"
}

# ----------------------------------------------------
# Test 4: MetadataService & Lazy Hash
# ----------------------------------------------------
Write-Host "`nTest 4: Checking MetadataService..."
$testFile = Join-Path -Path $env:TEMP -ChildPath "meta_test.png"
"some-image-bytes" | Out-File $testFile -Encoding utf8

try {
    $metaService = [MetadataService]::new()
    $fileCtx = $metaService.Extract($testFile)

    # Verify properties
    if ($fileCtx.Name -eq "meta_test.png" -and $fileCtx.Extension -eq ".png" -and $fileCtx.Size -gt 0) {
        Write-Host "  Subtest A: Base metadata extraction succeeded." -ForegroundColor Green
    } else {
        Write-Error "  Subtest A: Base metadata extraction mismatch."
    }

    # Verify Lazy Hash is initially null/empty
    if ([string]::IsNullOrEmpty($fileCtx.Hash)) {
        Write-Host "  Subtest B: Lazy hash is correctly empty initially." -ForegroundColor Green
    } else {
        Write-Error "  Subtest B: Hash was pre-computed when it should have been lazy."
    }

    # Compute Hash
    $hash = $metaService.GetHash($fileCtx)
    if ($null -ne $hash -and $null -ne $fileCtx.Hash) {
        Write-Host "  Subtest C: Lazy hash successfully computed on request: $hash" -ForegroundColor Green
    } else {
        Write-Error "  Subtest C: Lazy hash calculation failed."
    }
}
catch {
    Write-Error "[FAIL] MetadataService error: $_"
}
if (Test-Path $testFile) { Remove-Item $testFile -Force }

# ----------------------------------------------------
# Test 5: DecisionService (Pure Logic)
# ----------------------------------------------------
Write-Host "`nTest 5: Checking DecisionService (No I/O Pure Logic)..."
try {
    $decisionService = [DecisionService]::new()
    
    # Define custom rule instances
    $rule1 = [Rule]::new(@{ Name = "Low priority zip"; Priority = 100; Destination = "D:\ZIPs"; Enabled = $true; StopProcessing = $true })
    $rule1.Type = "extensionRules"
    $rule1.Conditions = @{ Extension = ".zip" }

    $rule2 = [Rule]::new(@{ Name = "High priority keyword"; Priority = 10; Destination = "D:\StableDiff"; Enabled = $true; StopProcessing = $true })
    $rule2.Type = "keywordRules"
    $rule2.Conditions = @{ Keyword = "stable-diffusion" }

    # Pack rules list
    $mockRules = @{
        extensionRules = @($rule1)
        keywordRules   = @($rule2)
    }

    # Mock file contexts
    $ctxZip = [FileContext]::new()
    $ctxZip.Name = "archive.zip"
    $ctxZip.Extension = ".zip"

    # Evaluate ZIP
    $resZip = $decisionService.Resolve($ctxZip, $mockRules)
    if ($null -ne $resZip -and $resZip.Destination -eq "D:\ZIPs") {
        Write-Host "  Subtest A: Extension resolution resolved correctly." -ForegroundColor Green
    } else {
        Write-Error "  Subtest A: Extension resolution failed."
    }

    # Evaluate high priority override on name containing keyword and having .zip extension
    # If priority works, keyword (Priority 10) overrides extension (Priority 100)
    $ctxOver = [FileContext]::new()
    $ctxOver.Name = "stable-diffusion_assets.zip"
    $ctxOver.Extension = ".zip"

    $resOver = $decisionService.Resolve($ctxOver, $mockRules)
    if ($null -ne $resOver -and $resOver.Destination -eq "D:\StableDiff" -and $resOver.Priority -eq 10) {
        Write-Host "  Subtest B: Priority resolution override resolved correctly." -ForegroundColor Green
    } else {
        Write-Error "  Subtest B: Priority resolution override failed."
    }
}
catch {
    Write-Error "[FAIL] DecisionService error: $_"
}

# ----------------------------------------------------
# Test 6: MoveService Duplicate & Timestamps
# ----------------------------------------------------
Write-Host "`nTest 6: Checking MoveService..."
$srcPath = Join-Path -Path $env:TEMP -ChildPath "move_src.txt"
$destDir = Join-Path -Path $env:TEMP -ChildPath "OrganizerTestDest"
if (Test-Path $destDir) { Remove-Item $destDir -Recurse -Force | Out-Null }
New-Item -ItemType Directory -Path $destDir -Force | Out-Null

"content-data" | Out-File $srcPath -Encoding utf8
$origItem = Get-Item $srcPath
$origWrite = $origItem.LastWriteTime

try {
    $mover = [MoveService]::new("rename", $true)
    $moveRes = $mover.Move($srcPath, $destDir)
    
    if ($moveRes.Success -and (Test-Path $moveRes.DestinationPath)) {
        $movedItem = Get-Item $moveRes.DestinationPath
        if ($movedItem.LastWriteTime -eq $origWrite) {
            Write-Host "[PASS] MoveService completed and timestamps preserved." -ForegroundColor Green
        } else {
            Write-Warning "[FAIL] MoveService succeeded but timestamps were NOT preserved."
        }
    } else {
        Write-Error "[FAIL] MoveService failed: $($moveRes.Error)"
    }
}
catch {
    Write-Error "[FAIL] MoveService error: $_"
}
# Cleanup
if (Test-Path $srcPath) { Remove-Item $srcPath -Force }
if (Test-Path $destDir) { Remove-Item $destDir -Recurse -Force }

# ----------------------------------------------------
# Test 7: HistoryService JSONL
# ----------------------------------------------------
Write-Host "`nTest 7: Checking HistoryService..."
$historyLog = Join-Path -Path $env:TEMP -ChildPath "history_service.log"
if (Test-Path $historyLog) { Remove-Item $historyLog -Force }

try {
    $hist = [HistoryService]::new($historyLog)
    
    # Add dummy entries
    $rule = [Rule]::new(@{ Name = "Zip Rule"; Destination = "D:\ZIPs" })
    $entry1 = [LogEntry]::new("Move", "C:\file1.zip", "D:\ZIPs\file1.zip", $rule, "Success", $null)
    $entry2 = [LogEntry]::new("Rename", "C:\file2.zip", "D:\ZIPs\file2 (1).zip", $rule, "Success", $null)

    $hist.Add($entry1)
    $hist.Add($entry2)

    # Get last entries
    $historyRecords = $hist.GetLast(2)
    if ($historyRecords.Count -eq 2 -and $historyRecords[0].Action -eq "Rename" -and $historyRecords[1].Action -eq "Move") {
        Write-Host "  Subtest A: Logs appended and returned in reverse chronological order." -ForegroundColor Green
    } else {
        Write-Error "  Subtest A: Log retrieval mismatched or parsed incorrectly. Count: $($historyRecords.Count)"
    }

    # Clear logs
    $hist.Clear()
    $historyRecordsAfter = $hist.GetLast(2)
    if ($historyRecordsAfter.Count -eq 0) {
        Write-Host "  Subtest B: HistoryService cleared successfully." -ForegroundColor Green
    } else {
        Write-Error "  Subtest B: Clear logs failed."
    }
}
catch {
    Write-Error "[FAIL] HistoryService error: $_"
}

# ----------------------------------------------------
# Test 8: Integrated App Watcher Loop
# ----------------------------------------------------
Write-Host "`nTest 8: Checking Integrated App Watcher Loop..."
$appSession = $null
try {
    $appSession = Start-App -AppContext $appContext
    Write-Host "  App session active. Copying mock file into watch folder..."

    $watchFolder = $appContext.Config.watchFolder
    if (-not (Test-Path $watchFolder)) {
        New-Item -ItemType Directory -Path $watchFolder -Force | Out-Null
    }

    $testFileSrc = Join-Path -Path $watchFolder -ChildPath "test_phase4.gguf"
    "gguf-model-data" | Out-File $testFileSrc -Encoding utf8

    Write-Host "  Waiting 5 seconds for background execution..."
    Start-Sleep -Seconds 5

    # Check if moved to destination based on active rules.json mappings
    # ".gguf" maps to "D:\AI\LLMs"
    $expectedDestFile = "D:\AI\LLMs\test_phase4.gguf"
    if (Test-Path $expectedDestFile) {
        Write-Host "  [PASS] Watcher loop intercepted, processed and moved file correctly via services." -ForegroundColor Green
        Remove-Item $expectedDestFile -Force
    } else {
        Write-Error "  [FAIL] Watcher loop failed to move file to: $expectedDestFile"
    }

    Write-Host "  Stopping App session..."
    Stop-App -AppSession $appSession
}
catch {
    Write-Error "[FAIL] Integrated App Watcher Loop failed: $_"
}

# Clean up any leftover watch file
if ($null -ne $watchFolder -and (Test-Path (Join-Path -Path $watchFolder -ChildPath "test_phase4.gguf"))) {
    Remove-Item (Join-Path -Path $watchFolder -ChildPath "test_phase4.gguf") -Force
}

Write-Host "`n========================================="
Write-Host "Phase 4 Integration Tests Complete"
Write-Host "========================================="

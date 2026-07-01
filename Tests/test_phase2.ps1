# test_phase2.ps1
# Comprehensive unit & integration tests for Phase 2 backend.

$PSScriptRoot = Split-Path -Parent -Path $MyInvocation.MyCommand.Path
$ProjectRoot = Split-Path -Parent -Path $PSScriptRoot

$CorePaths = @{
    Config     = Join-Path -Path $ProjectRoot -ChildPath "Core\Config.ps1"
    RuleEngine = Join-Path -Path $ProjectRoot -ChildPath "Core\RuleEngine.ps1"
    FileReady  = Join-Path -Path $ProjectRoot -ChildPath "Core\FileReady.ps1"
    Mover      = Join-Path -Path $ProjectRoot -ChildPath "Core\Mover.ps1"
    Logger     = Join-Path -Path $ProjectRoot -ChildPath "Core\Logger.ps1"
    Watcher    = Join-Path -Path $ProjectRoot -ChildPath "Core\Watcher.ps1"
}

# Dot-source all core modules
. $CorePaths.Config
. $CorePaths.RuleEngine
. $CorePaths.FileReady
. $CorePaths.Mover
. $CorePaths.Logger
. $CorePaths.Watcher

Write-Host "========================================="
Write-Host "Starting Phase 2 Integration Tests"
Write-Host "========================================="

$config = Get-AppConfig -Path (Join-Path -Path $ProjectRoot -ChildPath "Config\config.json")
$rules = Get-Content -Path (Join-Path -Path $ProjectRoot -ChildPath "Rules\rules.json") -Raw | ConvertFrom-Json

# Helper to recursively convert PSCustomObject to hashtable for PS 5.1 fallback compatibility
function ConvertTo-Hashtable {
    param($InputObject)
    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Collections.IDictionary]) { return $InputObject }
    if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
        $hash = @{}
        foreach ($property in $InputObject.psobject.Properties) {
            $hash[$property.Name] = ConvertTo-Hashtable $property.Value
        }
        return $hash
    }
    return $InputObject
}
$rulesHash = ConvertTo-Hashtable $rules

# Ensure directories exist
$watchFolder = $config.watchFolder
if (-not (Test-Path $watchFolder)) {
    New-Item -ItemType Directory -Path $watchFolder -Force | Out-Null
}

$testSrcFile = Join-Path -Path $watchFolder -ChildPath "test_image.png"
$testDestDir = "D:\Media\Images"

# Ensure cleanup of any previous test artifacts
if (Test-Path $testSrcFile) { Remove-Item $testSrcFile -Force }
if (Test-Path (Join-Path -Path $testDestDir -ChildPath "test_image.png")) { Remove-Item (Join-Path -Path $testDestDir -ChildPath "test_image.png") -Force }
if (Test-Path (Join-Path -Path $testDestDir -ChildPath "test_image (1).png")) { Remove-Item (Join-Path -Path $testDestDir -ChildPath "test_image (1).png") -Force }

# ----------------------------------------------------
# Test 1: Wait-FileReady (File locking check)
# ----------------------------------------------------
Write-Host "Test 1: Testing Wait-FileReady..."
"test-content" | Out-File -FilePath $testSrcFile -Encoding utf8
$ready = Wait-FileReady -Path $testSrcFile -TimeoutSeconds 5
if ($ready) {
    Write-Host "[PASS] Wait-FileReady returned true on normal file." -ForegroundColor Green
} else {
    Write-Error "[FAIL] Wait-FileReady returned false on normal file."
}

# ----------------------------------------------------
# Test 2: Move-Download (Normal Move & Timestamps)
# ----------------------------------------------------
Write-Host "`nTest 2: Testing Move-Download & Timestamps..."
$origItem = Get-Item $testSrcFile
$origCreation = $origItem.CreationTime
$origWrite = $origItem.LastWriteTime

$moveResult = Move-Download -SourcePath $testSrcFile -DestinationFolder $testDestDir -DuplicateMode "rename"
if ($moveResult.Success -and $moveResult.Result -eq "Success" -and (Test-Path $moveResult.DestinationPath)) {
    $destItem = Get-Item $moveResult.DestinationPath
    if ($destItem.CreationTime -eq $origCreation -and $destItem.LastWriteTime -eq $origWrite) {
        Write-Host "[PASS] Move-Download succeeded and timestamps were preserved." -ForegroundColor Green
    } else {
        Write-Warning "[FAIL] Move-Download succeeded but timestamps were NOT preserved."
        Write-Host "Orig: $origCreation | New: $($destItem.CreationTime)"
    }
} else {
    Write-Error "[FAIL] Move-Download failed: $($moveResult.Error)"
}

# ----------------------------------------------------
# Test 3: Move-Download DuplicateModes (skip, overwrite, rename)
# ----------------------------------------------------
Write-Host "`nTest 3: Testing Move-Download Duplicate Modes..."

# Re-create source file
"source-new-content" | Out-File -FilePath $testSrcFile -Encoding utf8

# A: Test duplicateMode 'skip'
Write-Host "  Subtest A: DuplicateMode = skip"
$skipResult = Move-Download -SourcePath $testSrcFile -DestinationFolder $testDestDir -DuplicateMode "skip"
if ($skipResult.Result -eq "Skipped" -and (Test-Path $testSrcFile)) {
    Write-Host "  [PASS] Duplicate skipped, source kept." -ForegroundColor Green
} else {
    Write-Error "  [FAIL] Duplicate skip failed."
}

# B: Test duplicateMode 'rename'
Write-Host "  Subtest B: DuplicateMode = rename"
$renameResult = Move-Download -SourcePath $testSrcFile -DestinationFolder $testDestDir -DuplicateMode "rename"
$expectedRenamePath = Join-Path -Path $testDestDir -ChildPath "test_image (1).png"
if ($renameResult.Result -eq "Success" -and $renameResult.Action -eq "Rename" -and (Test-Path $expectedRenamePath)) {
    Write-Host "  [PASS] Duplicate renamed to: $expectedRenamePath" -ForegroundColor Green
} else {
    Write-Error "  [FAIL] Duplicate rename failed. Path: $($renameResult.DestinationPath)"
}

# C: Test duplicateMode 'overwrite'
Write-Host "  Subtest C: DuplicateMode = overwrite"
"source-overwrite-content" | Out-File -FilePath $testSrcFile -Encoding utf8
$overwriteResult = Move-Download -SourcePath $testSrcFile -DestinationFolder $testDestDir -DuplicateMode "overwrite"
if ($overwriteResult.Result -eq "Success" -and $overwriteResult.Action -eq "Overwrite") {
    $content = Get-Content $overwriteResult.DestinationPath
    if ($content -eq "source-overwrite-content") {
        Write-Host "  [PASS] Duplicate overwritten successfully." -ForegroundColor Green
    } else {
        Write-Error "  [FAIL] Duplicate overwritten but content mismatch."
    }
} else {
    Write-Error "  [FAIL] Duplicate overwrite failed."
}

# ----------------------------------------------------
# Test 4: Write-Log (Daily Rotation & Format)
# ----------------------------------------------------
Write-Host "`nTest 4: Testing Write-Log..."
$logObj = Write-Log -BaseLogPath $config.logFile -FileName "test_image.png" -Source $testSrcFile -Destination $testDestDir -Action "Move" -Result "Success"
$dateStr = Get-Date -Format "yyyy-MM-dd"
$logDir = [System.IO.Path]::GetDirectoryName($config.logFile)
$logFileName = "$([System.IO.Path]::GetFileNameWithoutExtension($config.logFile))_$dateStr$([System.IO.Path]::GetExtension($config.logFile))"
$expectedLogPath = Join-Path -Path $logDir -ChildPath $logFileName

if (Test-Path $expectedLogPath) {
    # Check if last line contains our JSON
    $lastLine = Get-Content -Path $expectedLogPath -Tail 1
    $parsedLog = $lastLine | ConvertFrom-Json
    if ($parsedLog.FileName -eq "test_image.png" -and $parsedLog.Result -eq "Success") {
        Write-Host "[PASS] Logger wrote rotating daily log in JSON format successfully." -ForegroundColor Green
    } else {
        Write-Error "[FAIL] Logger output format or content mismatch."
    }
} else {
    Write-Error "[FAIL] Log file not found at expected path: $expectedLogPath"
}

# ----------------------------------------------------
# Test 5: Watcher Integration
# ----------------------------------------------------
Write-Host "`nTest 5: Testing Watcher Integration..."
$watcherSession = Start-DownloadWatcher -Config $config -Rules $rulesHash -CorePaths $CorePaths
Write-Host "  Watcher started. Copying file 'test_file.gguf' into watch folder..."

# Create target file
$testGgufSrc = Join-Path -Path $watchFolder -ChildPath "test_file.gguf"
"gguf-data" | Out-File -FilePath $testGgufSrc -Encoding utf8

Write-Host "  Waiting 5 seconds for FileSystemWatcher to detect and move..."
Start-Sleep -Seconds 5

$expectedGgufDest = "D:\AI\LLMs\test_file.gguf"
if (Test-Path $expectedGgufDest) {
    Write-Host "  [PASS] FileSystemWatcher successfully detected and moved test_file.gguf to $expectedGgufDest" -ForegroundColor Green
} else {
    Write-Error "  [FAIL] FileSystemWatcher did not move test_file.gguf to $expectedGgufDest"
}

Write-Host "  Stopping watcher..."
Stop-DownloadWatcher -WatcherSession $watcherSession

# ----------------------------------------------------
# Clean Up
# ----------------------------------------------------
Write-Host "`nCleaning up test files..."
if (Test-Path $testSrcFile) { Remove-Item $testSrcFile -Force }
if (Test-Path (Join-Path -Path $testDestDir -ChildPath "test_image.png")) { Remove-Item (Join-Path -Path $testDestDir -ChildPath "test_image.png") -Force }
if (Test-Path (Join-Path -Path $testDestDir -ChildPath "test_image (1).png")) { Remove-Item (Join-Path -Path $testDestDir -ChildPath "test_image (1).png") -Force }
if (Test-Path $testGgufSrc) { Remove-Item $testGgufSrc -Force }
if (Test-Path $expectedGgufDest) { Remove-Item $expectedGgufDest -Force }

Write-Host "========================================="
Write-Host "Phase 2 Integration Tests Complete"
Write-Host "========================================="

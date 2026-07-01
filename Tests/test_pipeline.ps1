# test_pipeline.ps1
# Load and integration tests for the Phase 5 multithreaded processing pipeline.

# $PSScriptRoot is automatic and points to Tests/
$ProjectRoot = Split-Path -Parent -Path $PSScriptRoot

# 1. Bootstrap the project to import all classes and modules
. "$ProjectRoot/App/Bootstrap.ps1"
$appContext = Initialize-Bootstrap

# Setup temporary test directories in the TEMP folder
$tempWatchDir = Join-Path -Path $env:TEMP -ChildPath "PipelineTestWatch"
$tempDestDir = Join-Path -Path $env:TEMP -ChildPath "PipelineTestDest"

if (Test-Path $tempWatchDir) { Remove-Item $tempWatchDir -Recurse -Force | Out-Null }
if (Test-Path $tempDestDir) { Remove-Item $tempDestDir -Recurse -Force | Out-Null }
New-Item -ItemType Directory -Path $tempWatchDir -Force | Out-Null
New-Item -ItemType Directory -Path $tempDestDir -Force | Out-Null

# Configuration object tailored for tests
$testConfig = [PSCustomObject]@{
    watchFolder   = $tempWatchDir
    logFile       = Join-Path -Path $tempDestDir -ChildPath "test_pipeline.log"
    duplicateMode = "overwrite"
    createFolders = $true
    moveDelay     = 0
    verbose       = $false
    WorkerCount   = 4
    RetryAttempts = 3
    RetryDelay    = 1
    QueueLimit    = 5000
}

# Add sorting rule for tests (.txt files go to $tempDestDir)
$rule = [Rule]::new(@{ Name = "Text Rule"; Destination = $tempDestDir; Enabled = $true })
$rule.Type = "extensionRules"
$rule.Conditions = @{ Extension = ".txt" }
$testRules = @{
    extensionRules = @($rule)
}

$metadataService = [MetadataService]::new()
$decisionService = [DecisionService]::new()
$moveService     = [MoveService]::new($testConfig.duplicateMode, $testConfig.createFolders)
$historyService  = [HistoryService]::new($testConfig.logFile)

$services = [PSCustomObject]@{
    Config   = $appContext.ConfigService
    Rule     = $appContext.RuleService
    Metadata = $metadataService
    Decision = $decisionService
    Mover    = $moveService
    History  = $historyService
}

Write-Host "========================================="
Write-Host "Starting Phase 5 Pipeline Tests"
Write-Host "========================================="

function Run-Simulation {
    param(
        [Parameter(Mandatory = $true)]
        [int]$FileCount,

        [Parameter(Mandatory = $true)]
        [int]$WorkerCount,

        [bool]$AssertOrdering = $false
    )

    Write-Host "`nSimulating $FileCount file(s) with $WorkerCount worker(s)..."

    $testConfig.WorkerCount = $WorkerCount
    
    $queue = [JobQueue]::new()
    $bootstrapPath = Join-Path -Path $ProjectRoot -ChildPath "App/Bootstrap.ps1"
    $pipeline = [Pipeline]::new($queue, $services, $testConfig, $bootstrapPath, $appContext.ConfigPath, $appContext.RulesPath)
    
    # 1. Create mock files using high performance .NET File write
    $jobList = [System.Collections.Generic.List[object]]::new()
    for ($i = 1; $i -le $FileCount; $i++) {
        $fileName = "file_$i.txt"
        $filePath = Join-Path -Path $tempWatchDir -ChildPath $fileName
        [System.IO.File]::WriteAllText($filePath, "test data")
        
        $job = [Job]::new($filePath)
        $job.QueueTime = Get-Date
        $jobList.Add($job)
    }

    # 2. Start Pipeline
    $pipeline.Start()

    # 3. Enqueue all jobs
    $enqueueStart = [System.Diagnostics.Stopwatch]::StartNew()
    foreach ($job in $jobList) {
        $queue.Enqueue($job)
    }
    $enqueueStart.Stop()
    Write-Host "  Enqueued $FileCount jobs in $($enqueueStart.ElapsedMilliseconds)ms."

    # 4. Wait for worker processing to finish
    $waitStart = [System.Diagnostics.Stopwatch]::StartNew()
    $timeoutMs = 90000 # 90s max timeout
    
    $printedErrors = @{}
    $printedTrace = @{}
    while ($waitStart.ElapsedMilliseconds -lt $timeoutMs) {
        $status = $pipeline.Status()
        
        if ($null -ne $status.WorkerErrors -and $status.WorkerErrors.Count -gt 0) {
            foreach ($err in $status.WorkerErrors) {
                if (-not $printedErrors.ContainsKey($err)) {
                    Write-Host "  [WORKER ERROR] $err" -ForegroundColor Red
                    $printedErrors[$err] = $true
                }
            }
        }

        if ($null -ne $status.DebugTrace -and $status.DebugTrace.Count -gt 0) {
            foreach ($trace in $status.DebugTrace.ToArray()) {
                if (-not $printedTrace.ContainsKey($trace)) {
                    Write-Host "    [TRACE] $trace" -ForegroundColor Cyan
                    $printedTrace[$trace] = $true
                }
            }
        }

        # Print current metrics for diagnostic tracing
        Write-Host "  DEBUG Status: QueueLength=$($status.QueueLength) | Processed=$($status.JobsProcessed) | Failed=$($status.JobsFailed)"

        $completed = $status.JobsProcessed + $status.JobsFailed
        if ($completed -ge $FileCount) {
            break
        }
        Start-Sleep -Seconds 1
    }
    $waitStart.Stop()

    $status = $pipeline.Status()
    $pipeline.Stop()

    Write-Host "  Finished: $($status.JobsProcessed) Processed | $($status.JobsFailed) Failed | Avg Process Time: $($status.AverageProcessingTime)ms | Time: $($waitStart.ElapsedMilliseconds)ms"

    # Verification assertions
    $noLostJobs = ($status.JobsProcessed -eq $FileCount)
    if ($noLostJobs) {
        Write-Host "  [PASS] No lost jobs verified." -ForegroundColor Green
    } else {
        Write-Error "  [FAIL] Job count mismatch! Expected $FileCount, Processed: $($status.JobsProcessed)"
    }

    if ($AssertOrdering -and $FileCount -gt 1) {
        # Check order of processed files using history logs
        $historyLogs = $services.History.GetLast($FileCount)
        [array]::Reverse($historyLogs)
        
        $ordered = $true
        for ($i = 0; $i -lt $historyLogs.Count; $i++) {
            $expectedName = "file_$($i+1).txt"
            $actualName = $historyLogs[$i].FileName
            if ($actualName -ne $expectedName) {
                $ordered = $false
                break
            }
        }

        if ($ordered) {
            Write-Host "  [PASS] Correct FIFO processing order verified." -ForegroundColor Green
        } else {
            Write-Error "  [FAIL] Correct processing order check failed."
            Write-Host "  Expected: file_1.txt, file_2.txt..."
            Write-Host "  Actual sequence:"
            $historyLogs | ForEach-Object { Write-Host "    $($_.FileName)" }
        }
    }

    # Clean up directories
    if (Test-Path $tempWatchDir) { Get-ChildItem -Path $tempWatchDir -Force | Remove-Item -Force }
    if (Test-Path $tempDestDir) { Get-ChildItem -Path $tempDestDir -Force | Remove-Item -Force }
    $services.History.Clear()

    return $noLostJobs
}

# ----------------------------------------------------
# Test 1: 1 File
# ----------------------------------------------------
Write-Host "`nTest 1: Single file simulation..."
$t1 = Run-Simulation -FileCount 1 -WorkerCount 1

# ----------------------------------------------------
# Test 2: 10 Files (Assert strict FIFO ordering with 1 worker)
# ----------------------------------------------------
Write-Host "`nTest 2: 10 files simulation (Assert FIFO)..."
$t2 = Run-Simulation -FileCount 10 -WorkerCount 1 -AssertOrdering $true

# ----------------------------------------------------
# Test 3: 100 Files (Concurrency with 4 workers)
# ----------------------------------------------------
Write-Host "`nTest 3: 100 files concurrency simulation..."
$t3 = Run-Simulation -FileCount 100 -WorkerCount 4

# ----------------------------------------------------
# Test 4: 1000 Files Load Test (Concurrency with 8 workers)
# ----------------------------------------------------
Write-Host "`nTest 4: 1000 files high-load concurrency simulation..."
$t4 = Run-Simulation -FileCount 1000 -WorkerCount 8

# ----------------------------------------------------
# Test 5: Pipeline Retries & Failures
# ----------------------------------------------------
Write-Host "`nTest 5: Testing Pipeline Retries & Failures..."

$queue = [JobQueue]::new()
$bootstrapPath = Join-Path -Path $ProjectRoot -ChildPath "App/Bootstrap.ps1"
$testConfig.RetryAttempts = 2
$testConfig.RetryDelay = 1
$testConfigJson = ConvertTo-AppJson -InputObject $testConfig -Compress
$testConfigJson | Out-File -FilePath $appContext.ConfigPath -Force -Encoding utf8

$pipeline = [Pipeline]::new($queue, $services, $testConfig, $bootstrapPath, $appContext.ConfigPath, $appContext.RulesPath)
$pipeline.Start()

# Enqueue a job pointing to a non-existent file to force processing failure
$nonExistentPath = Join-Path -Path $tempWatchDir -ChildPath "does_not_exist.txt"
$failJob = [Job]::new($nonExistentPath)
$failJob.QueueTime = Get-Date

$queue.Enqueue($failJob)

# Wait for it to fail after retry delay
$waitStart = [System.Diagnostics.Stopwatch]::StartNew()
while ($waitStart.ElapsedMilliseconds -lt 15000) {
    $status = $pipeline.Status()
    if ($status.JobsFailed -eq 1) {
        break
    }
    Start-Sleep -Milliseconds 100
}
$waitStart.Stop()

$status = $pipeline.Status()
$pipeline.Stop()

if ($status.JobsFailed -eq 1 -and $status.JobsRetried -eq 1) {
    Write-Host "[PASS] Pipeline retried failed job once (Attempts: 2) and logged failure successfully." -ForegroundColor Green
} else {
    Write-Error "[FAIL] Pipeline Retries & Failures test failed. Failed: $($status.JobsFailed) | Retried: $($status.JobsRetried)"
}

# Final Clean up
if (Test-Path $tempWatchDir) { Remove-Item $tempWatchDir -Recurse -Force | Out-Null }
if (Test-Path $tempDestDir) { Remove-Item $tempDestDir -Recurse -Force | Out-Null }

Write-Host "`n========================================="
Write-Host "Phase 5 Pipeline Tests Complete"
Write-Host "========================================="

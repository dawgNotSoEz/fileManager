# test_observability.ps1
# Enterprise stress, chaos, recovery, and unit testing harness for Phase 6.

$ProjectRoot = Split-Path -Parent -Path $PSScriptRoot

# 1. Bootstrap the project to import all classes and modules
. "$ProjectRoot/App/Bootstrap.ps1"
$appContext = Initialize-Bootstrap

# Setup temporary test database in the TEMP folder
$tempDbDir = Join-Path -Path $env:TEMP -ChildPath "ObservabilityTests"
if (Test-Path $tempDbDir) { Remove-Item $tempDbDir -Recurse -Force | Out-Null }
New-Item -ItemType Directory -Path $tempDbDir -Force | Out-Null

$testDbPath = Join-Path -Path $tempDbDir -ChildPath "test_observability.db"

Write-Host "========================================="
Write-Host "Starting Phase 6 Observability & DB Tests"
Write-Host "========================================="

# ----------------------------------------------------
# Test 1: Database Migration & Schema Validation
# ----------------------------------------------------
Write-Host "`nTest 1: Verifying DB migrations and schemas..."
$dbService = [DatabaseService]::new($testDbPath)

# Verify tables exist
$historyCount = $dbService.ExecuteQuery("SELECT count(*) as count FROM sqlite_master WHERE type='table' AND name='History';", $null)
$errorsCount = $dbService.ExecuteQuery("SELECT count(*) as count FROM sqlite_master WHERE type='table' AND name='Errors';", $null)
$rulesCount = $dbService.ExecuteQuery("SELECT count(*) as count FROM sqlite_master WHERE type='table' AND name='Rules';", $null)
$settingsCount = $dbService.ExecuteQuery("SELECT count(*) as count FROM sqlite_master WHERE type='table' AND name='Settings';", $null)
$versionCount = $dbService.ExecuteQuery("SELECT count(*) as count FROM sqlite_master WHERE type='table' AND name='SchemaVersion';", $null)

# Verify indexes exist
$indexCount = $dbService.ExecuteQuery("SELECT count(*) as count FROM sqlite_master WHERE type='index' AND tbl_name='History';", $null)

if ($historyCount[0].count -eq 1 -and $errorsCount[0].count -eq 1 -and $rulesCount[0].count -eq 1 -and $settingsCount[0].count -eq 1 -and $versionCount[0].count -eq 1) {
    Write-Host "[PASS] All 5 base tables created successfully." -ForegroundColor Green
} else {
    Write-Error "[FAIL] Tables missing. Hist: $($historyCount[0].count), Err: $($errorsCount[0].count), Rules: $($rulesCount[0].count), Settings: $($settingsCount[0].count)"
}

if ($indexCount[0].count -ge 2) {
    Write-Host "[PASS] Database indexes registered successfully (Count: $($indexCount[0].count))." -ForegroundColor Green
} else {
    Write-Error "[FAIL] History indexes missing. Count: $($indexCount[0].count)"
}

# ----------------------------------------------------
# Test 2: Event Bus Pub/Sub Execution
# ----------------------------------------------------
Write-Host "`nTest 2: Verifying Event Bus publishing and subscribing..."
$eventBus = [EventBus]::new()
$eventFired = $false
$eventPayload = $null

$eventBus.Subscribe("JobCompleted", {
    param($evt)
    $script:eventFired = $true
    $script:eventPayload = $evt.Data
})

$testJob = [PSCustomObject]@{ Id = [Guid]::NewGuid(); Name = "event_test.txt" }
$eventBus.Publish("JobCompleted", $testJob)

# Event should not be processed yet (queued asynchronously)
if ($eventFired) {
    Write-Error "[FAIL] Event fired before ProcessEvents was invoked."
} else {
    Write-Host "[PASS] Event enqueued in memory queue." -ForegroundColor Green
}

# Process the event
$eventBus.ProcessEvents()

if ($eventFired -and $null -ne $eventPayload -and $eventPayload.Name -eq "event_test.txt") {
    Write-Host "[PASS] Event Bus triggered subscriber with correct payload." -ForegroundColor Green
} else {
    Write-Error "[FAIL] Event did not fire or payload was invalid."
}

# ----------------------------------------------------
# Test 3: MetricsService and HealthService Validation
# ----------------------------------------------------
Write-Host "`nTest 3: Verifying MetricsService & HealthService execution..."
$metricsState = [hashtable]::Synchronized(@{
    Processed          = 10L
    Failed             = 2L
    Retried            = 4L
    TotalProcessTimeMs = 500.0
    TotalQueueTimeMs   = 1000.0
    PeakQueueLength    = 15
    MinFileSize        = 100L
    MaxFileSize        = 10000L
    TotalFileSize      = 25000L
})
$mockQueue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
$mockQueue.Enqueue("job1")
$mockQueue.Enqueue("job2")

$metricsService = [MetricsService]::new($metricsState, $mockQueue)
$metrics = $metricsService.GetMetrics()

if ($metrics.FilesProcessed -eq 10 -and $metrics.AverageProcessingTime -eq 50.0 -and $metrics.AverageQueueTime -eq 100.0 -and $metrics.CurrentQueue -eq 2 -and $metrics.PeakQueue -eq 15 -and $metrics.LargestFile -eq 10000 -and $metrics.SmallestFile -eq 100) {
    Write-Host "[PASS] Metrics calculations match expected totals." -ForegroundColor Green
} else {
    Write-Error "[FAIL] Metrics mismatch: $(ConvertTo-Json $metrics)"
}

# HealthService verification
$tempConfig = [PSCustomObject]@{
    logFile = Join-Path -Path $tempDbDir -ChildPath "sorter.log"
    watchFolder = $tempDbDir
}
$mockConfigService = New-Object PSObject
$mockConfigService | Add-Member -MemberType ScriptMethod -Name "GetConfig" -Value { return $tempConfig }

$mockRuleService = New-Object PSObject
$mockRuleService | Add-Member -MemberType ScriptMethod -Name "GetRules" -Value { return @{ "Rules" = @(1, 2) } }

$mockQueue = New-Object PSObject
$mockQueue | Add-Member -MemberType ScriptMethod -Name "Count" -Value { return 0 }

$mockPipeline = New-Object PSObject
$mockPipeline | Add-Member -MemberType NoteProperty -Name "Queue" -Value $mockQueue
$mockPipeline | Add-Member -MemberType ScriptMethod -Name "Status" -Value { return @{ ActiveWorkers = 1 } }
$mockPipeline | Add-Member -MemberType NoteProperty -Name "State" -Value @{ Running = $true }

$healthService = [HealthService]::new($mockPipeline, $dbService, $mockConfigService, $mockRuleService)
$healthReport = $healthService.RunChecks()

if ($healthReport.Healthy -eq $true) {
    Write-Host "[PASS] HealthService reports system as fully Healthy." -ForegroundColor Green
} else {
    Write-Error "[FAIL] HealthService reports Unhealthy. Details: $(ConvertTo-Json $healthReport)"
}

# ----------------------------------------------------
# Test 4: Database Vacuum & Online Backup
# ----------------------------------------------------
Write-Host "`nTest 4: Testing DB Vacuum and Native Online Backup..."
$dbService.WriteHistory([Guid]::NewGuid().ToString(), "2026-07-01 12:00:00", "src.zip", "dest/src.zip", "Zip Rule", 45.5, "Moved", 0, "hash123", 5000L)

$dbService.Vacuum()
Write-Host "[PASS] Database Vacuum completed successfully." -ForegroundColor Green

$backupPath = Join-Path -Path $tempDbDir -ChildPath "test_backup.db"
$dbService.Backup($backupPath)

if (Test-Path $backupPath) {
    # Verify backup database is readable
    $backupDb = [DatabaseService]::new($backupPath)
    $rows = $backupDb.ExecuteQuery("SELECT count(*) as count FROM History;", $null)
    if ($rows[0].count -eq 1) {
        Write-Host "[PASS] Native Online Backup generated readable clone." -ForegroundColor Green
    } else {
        Write-Error "[FAIL] Backup file row count mismatch: $($rows[0].count)"
    }
} else {
    Write-Error "[FAIL] Backup database file not created."
}

# ----------------------------------------------------
# Test 5: Concurrency & Stress Writing Simulation
# ----------------------------------------------------
Write-Host "`nTest 5: Running multi-threaded stress and concurrency test (1000 database writes)..."
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

$threads = 4
$writesPerThread = 250
$runspaces = [System.Collections.Generic.List[object]]::new()

for ($i = 0; $i -lt $threads; $i++) {
    $rs = [runspacefactory]::CreateRunspace()
    $rs.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    
    $scriptBlock = {
        param($dbPath, $count, $threadId)
        # Load SQLite Assembly in runspace
        $ProjectRoot = 'C:\Dev\Active\Automation\Smart-Download-Organizer'
        $binDir = Join-Path -Path $ProjectRoot -ChildPath "Database/Bin"
        $subDir = if ($null -ne $PSVersionTable.PSEdition -and $PSVersionTable.PSEdition -eq "Core") { "netstandard2.0" } else { "net46" }
        $targetDir = Join-Path -Path $binDir -ChildPath $subDir
        $assemblyPath = Join-Path -Path $targetDir -ChildPath "System.Data.SQLite.dll"
        [System.Reflection.Assembly]::LoadFrom($assemblyPath) | Out-Null
        
        . "$ProjectRoot/Database/DatabaseService.ps1"
        $localDb = [DatabaseService]::new($dbPath)
        
        for ($j = 0; $j -lt $count; $j++) {
            $id = [Guid]::NewGuid().ToString()
            $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss.fff"
            $localDb.WriteHistory($id, $timestamp, "thread_${threadId}_file_${j}.txt", "dest/file.txt", "Rule", 10.0, "Success", 0, "", 100L)
        }
    }
    
    $ps.AddScript($scriptBlock).AddArgument($testDbPath).AddArgument($writesPerThread).AddArgument($i) | Out-Null
    $async = $ps.BeginInvoke()
    
    $runspaces.Add([PSCustomObject]@{
        PowerShell  = $ps
        Runspace    = $rs
        AsyncResult = $async
    })
}

# Wait for all writes to finish
foreach ($item in $runspaces) {
    $item.PowerShell.EndInvoke($item.AsyncResult) | Out-Null
    $item.PowerShell.Dispose()
    $item.Runspace.Close()
    $item.Runspace.Dispose()
}

$stopwatch.Stop()
$totalRows = $dbService.ExecuteQuery("SELECT count(*) as count FROM History;", $null)
$expectedRows = ($threads * $writesPerThread) + 1 # Include Test 4 row

if ($totalRows[0].count -eq $expectedRows) {
    Write-Host "[PASS] Multi-threaded concurrent write stress passed (Time: $($stopwatch.ElapsedMilliseconds)ms, Rows: $($totalRows[0].count))." -ForegroundColor Green
} else {
    Write-Error "[FAIL] Concurrency Row count mismatch. Expected: $expectedRows, Got: $($totalRows[0].count)"
}

# ----------------------------------------------------
# Test 6: Fault Injection - Database Lock and Retry Check
# ----------------------------------------------------
Write-Host "`nTest 6: Executing fault injection - Database locking retry check..."
$conn = [System.Data.SQLite.SQLiteConnection]::new($dbService.ConnectionString)
$conn.Open()
$transaction = $conn.BeginTransaction()

# Lock the History table by executing a pending update inside the transaction
$cmd = $conn.CreateCommand()
$cmd.Transaction = $transaction
$cmd.CommandText = "UPDATE History SET Status = 'Locked' WHERE Rule = 'Zip Rule';"
$cmd.ExecuteNonQuery() | Out-Null

# Run write operation in background while database transaction is held open
$writeRs = [runspacefactory]::CreateRunspace()
$writeRs.Open()
$writePs = [powershell]::Create()
$writePs.Runspace = $writeRs

$backgroundScript = {
    param($dbPath)
    try {
        $ProjectRoot = 'C:\Dev\Active\Automation\Smart-Download-Organizer'
        $binDir = Join-Path -Path $ProjectRoot -ChildPath "Database/Bin"
        $subDir = if ($null -ne $PSVersionTable.PSEdition -and $PSVersionTable.PSEdition -eq "Core") { "netstandard2.0" } else { "net46" }
        [System.Reflection.Assembly]::LoadFrom((Join-Path -Path $binDir -ChildPath "$subDir/System.Data.SQLite.dll")) | Out-Null
        . "$ProjectRoot/Database/DatabaseService.ps1"
        $db = [DatabaseService]::new($dbPath)
        $db.WriteHistory("lock_test_id", "2026-07-01 15:00:00", "lock.txt", "dest/lock.txt", "Rule", 5.0, "Success", 0, "", 10L)
        return $true
    }
    catch {
        return $_.Exception
    }
}

$writePs.AddScript($backgroundScript).AddArgument($testDbPath) | Out-Null
$asyncResult = $writePs.BeginInvoke()

# Let background job attempt write and block on retry timeout
Start-Sleep -Seconds 2

# Release lock (rollback transaction)
$transaction.Rollback()
$conn.Close()
$conn.Dispose()

# Wait for background job to finish and return value
$writeResult = $writePs.EndInvoke($asyncResult)[0]
$writePs.Dispose()
$writeRs.Close()
$writeRs.Dispose()

if ($writeResult -eq $true) {
    Write-Host "[PASS] Background thread successfully completed write once lock was released (Automatic Lock Retry)." -ForegroundColor Green
} else {
    Write-Error "[FAIL] Background write failed during lock: $($writeResult)"
}

# ----------------------------------------------------
# Test 7: Schema Disruption & Re-initialization Recovery
# ----------------------------------------------------
Write-Host "`nTest 7: Executing database recovery from schema corruption..."
$dbService.ExecuteNonQuery("DROP TABLE History;", $null)

# Verify table is gone
$checkTable = $dbService.ExecuteQuery("SELECT count(*) as count FROM sqlite_master WHERE type='table' AND name='History';", $null)
if ($checkTable[0].count -eq 0) {
    Write-Host "  Fitted Fault: History table dropped successfully."
}

# Trigger recovery re-initialization
$dbService.InitializeDatabase()

# Check table is restored
$checkRestore = $dbService.ExecuteQuery("SELECT count(*) as count FROM sqlite_master WHERE type='table' AND name='History';", $null)

if ($checkRestore[0].count -eq 1) {
    Write-Host "[PASS] Database self-healed and recovered missing History schema successfully." -ForegroundColor Green
} else {
    Write-Error "[FAIL] Database recovery failed to restore missing schema."
}

# Clean up
[System.Data.SQLite.SQLiteConnection]::ClearAllPools()
Start-Sleep -Seconds 1
if (Test-Path $tempDbDir) { Remove-Item $tempDbDir -Recurse -Force -ErrorAction SilentlyContinue | Out-Null }

Write-Host "`n========================================="
Write-Host "Observability & Database Tests Complete"
Write-Host "========================================="

# HealthService.ps1
# Service responsible for executing active health checks on the application core services.

class HealthService {
    [object]$PipelineRef
    [object]$DatabaseRef
    [object]$ConfigServiceRef
    [object]$RuleServiceRef

    HealthService([object]$pipelineRef, [object]$databaseRef, [object]$configServiceRef, [object]$ruleServiceRef) {
        $this.PipelineRef = $pipelineRef
        $this.DatabaseRef = $databaseRef
        $this.ConfigServiceRef = $configServiceRef
        $this.RuleServiceRef = $ruleServiceRef
    }

    <#
        Runs all active health checks and returns a detailed status hashtable.
    #>
    [hashtable] RunChecks() {
        $results = @{
            "Timestamp" = Get-Date -Format "yyyy-MM-dd HH:mm:ss.fff"
            "Healthy"   = $true
            "Checks"    = @{}
        }

        # 1. Queue healthy check
        $queueHealthy = $true
        $queueLength = 0
        $queueError = ""
        try {
            if ($null -ne $this.PipelineRef -and $null -ne $this.PipelineRef.Queue) {
                $queueLength = $this.PipelineRef.Queue.Count()
                if ($queueLength -gt 5000) {
                    $queueHealthy = $false
                    $queueError = "Queue length is too high ($queueLength)"
                }
            } else {
                $queueHealthy = $false
                $queueError = "Queue is not initialized"
            }
        }
        catch {
            $queueHealthy = $false
            $queueError = $_.Exception.Message
        }
        $results.Checks["QueueHealthy"] = @{ "Status" = if ($queueHealthy) { "Healthy" } else { "Unhealthy" }; "QueueLength" = $queueLength; "Error" = $queueError }
        if (-not $queueHealthy) { $results.Healthy = $false }

        # 2. Workers alive check
        $workersHealthy = $true
        $activeWorkersCount = 0
        $workersError = ""
        try {
            if ($null -ne $this.PipelineRef) {
                $status = $this.PipelineRef.Status()
                $activeWorkersCount = $status.ActiveWorkers
                if ($activeWorkersCount -le 0 -and $this.PipelineRef.State.Running) {
                    $workersHealthy = $false
                    $workersError = "No active workers running"
                }
            } else {
                $workersHealthy = $false
                $workersError = "Pipeline is not initialized"
            }
        }
        catch {
            $workersHealthy = $false
            $workersError = $_.Exception.Message
        }
        $results.Checks["WorkersAlive"] = @{ "Status" = if ($workersHealthy) { "Healthy" } else { "Unhealthy" }; "ActiveWorkers" = $activeWorkersCount; "Error" = $workersError }
        if (-not $workersHealthy) { $results.Healthy = $false }

        # 3. Database connected check
        $dbHealthy = $true
        $dbError = ""
        try {
            if ($null -ne $this.DatabaseRef) {
                $rows = $this.DatabaseRef.ExecuteQuery("SELECT 1;", $null)
                if ($rows.Count -ne 1) {
                    $dbHealthy = $false
                    $dbError = "Unexpected query result"
                }
            } else {
                $dbHealthy = $false
                $dbError = "Database service not initialized"
            }
        }
        catch {
            $dbHealthy = $false
            $dbError = $_.Exception.Message
        }
        $results.Checks["DatabaseConnected"] = @{ "Status" = if ($dbHealthy) { "Healthy" } else { "Unhealthy" }; "Error" = $dbError }
        if (-not $dbHealthy) { $results.Healthy = $false }

        # 4. Log writable check
        $logHealthy = $true
        $logError = ""
        try {
            if ($null -ne $this.ConfigServiceRef) {
                $config = $this.ConfigServiceRef.GetConfig()
                $logFile = $config.logFile
                $logDir = [System.IO.Path]::GetDirectoryName($logFile)
                if (-not (Test-Path -Path $logDir)) {
                    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
                }
                $tempLogFile = Join-Path -Path $logDir -ChildPath "health_check_write_test.tmp"
                [System.IO.File]::WriteAllText($tempLogFile, "health check")
                if (Test-Path -Path $tempLogFile) {
                    Remove-Item -Path $tempLogFile -Force | Out-Null
                } else {
                    $logHealthy = $false
                    $logError = "Log test file was not created"
                }
            } else {
                $logHealthy = $false
                $logError = "Config service not initialized"
            }
        }
        catch {
            $logHealthy = $false
            $logError = $_.Exception.Message
        }
        $results.Checks["LogWritable"] = @{ "Status" = if ($logHealthy) { "Healthy" } else { "Unhealthy" }; "Error" = $logError }
        if (-not $logHealthy) { $results.Healthy = $false }

        # 5. Watch folder exists check
        $watchFolderHealthy = $true
        $watchFolderError = ""
        try {
            if ($null -ne $this.ConfigServiceRef) {
                $config = $this.ConfigServiceRef.GetConfig()
                $watchFolder = $config.watchFolder
                if (-not (Test-Path -Path $watchFolder)) {
                    $watchFolderHealthy = $false
                    $watchFolderError = "Watch folder does not exist at path: $watchFolder"
                }
            } else {
                $watchFolderHealthy = $false
                $watchFolderError = "Config service not initialized"
            }
        }
        catch {
            $watchFolderHealthy = $false
            $watchFolderError = $_.Exception.Message
        }
        $results.Checks["WatchFolderExists"] = @{ "Status" = if ($watchFolderHealthy) { "Healthy" } else { "Unhealthy" }; "Error" = $watchFolderError }
        if (-not $watchFolderHealthy) { $results.Healthy = $false }

        # 6. Disk free space check
        $diskHealthy = $true
        $diskError = ""
        $freeSpaceBytes = 0L
        try {
            if ($null -ne $this.ConfigServiceRef) {
                $config = $this.ConfigServiceRef.GetConfig()
                $watchFolder = $config.watchFolder
                if (Test-Path -Path $watchFolder) {
                    $root = [System.IO.Path]::GetPathRoot($watchFolder)
                    $drive = New-Object System.IO.DriveInfo($root)
                    $freeSpaceBytes = $drive.AvailableFreeSpace
                    if ($freeSpaceBytes -lt 100MB) {
                        $diskHealthy = $false
                        $diskError = "Low disk space on volume $($root). Free: $([math]::Round($freeSpaceBytes / 1MB, 2)) MB"
                    }
                } else {
                    $diskHealthy = $false
                    $diskError = "Watch folder volume cannot be verified because folder does not exist"
                }
            } else {
                $diskHealthy = $false
                $diskError = "Config service not initialized"
            }
        }
        catch {
            $diskHealthy = $false
            $diskError = $_.Exception.Message
        }
        $results.Checks["DiskFreeSpace"] = @{ "Status" = if ($diskHealthy) { "Healthy" } else { "Unhealthy" }; "AvailableFreeSpaceMB" = [math]::Round($freeSpaceBytes / 1MB, 2); "Error" = $diskError }
        if (-not $diskHealthy) { $results.Healthy = $false }

        # 7. Rule integrity check
        $ruleIntegrityHealthy = $true
        $ruleIntegrityError = ""
        try {
            if ($null -ne $this.RuleServiceRef) {
                $rules = $this.RuleServiceRef.GetRules()
                if ($rules.Count -eq 0) {
                    $ruleIntegrityHealthy = $false
                    $ruleIntegrityError = "No rules are loaded"
                }
            } else {
                $ruleIntegrityHealthy = $false
                $ruleIntegrityError = "Rule service not initialized"
            }
        }
        catch {
            $ruleIntegrityHealthy = $false
            $ruleIntegrityError = $_.Exception.Message
        }
        $results.Checks["RuleIntegrity"] = @{ "Status" = if ($ruleIntegrityHealthy) { "Healthy" } else { "Unhealthy" }; "Error" = $ruleIntegrityError }
        if (-not $ruleIntegrityHealthy) { $results.Healthy = $false }

        return $results
    }
}

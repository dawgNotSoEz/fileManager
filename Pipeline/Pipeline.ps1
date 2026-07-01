# Pipeline.ps1
# Class orchestrating queue ingestion, background runspaces, and lifecycle.

class Pipeline {
    [JobQueue]$Queue
    [object]$Services
    [object]$Config
    [hashtable]$SharedState
    [System.Collections.Generic.List[object]]$Runspaces
    [EventBus]$EventBus
    [DatabaseService]$Database
    [datetime]$LastBackupTime
    [string]$ProjectRoot

    Pipeline([JobQueue]$queue, $services, $config, [string]$bootstrapPath, [string]$configPath, [string]$rulesPath) {
        $this.Queue = $queue
        $this.Services = $services
        $this.Config = $config
        $this.Runspaces = [System.Collections.Generic.List[object]]::new()
        $this.EventBus = [EventBus]::new()
        $this.LastBackupTime = Get-Date

        # Resolve ProjectRoot
        $pRoot = Split-Path -Parent -Path $bootstrapPath
        $this.ProjectRoot = Split-Path -Parent -Path $pRoot

        $resolvedWorkerCount = 1
        if ($null -ne $config -and $null -ne $config.WorkerCount) {
            $resolvedWorkerCount = [int]$config.WorkerCount
        }

        # Initialize SQLite DatabaseService if config has databasePath
        $dbPath = ""
        if ($null -ne $config -and $null -ne $config.databasePath) {
            $dbPath = $config.databasePath
        }

        $this.Database = $null
        if ($dbPath -ne "") {
            $this.Database = [DatabaseService]::new($dbPath)
            
            # Save configuration and rules snapshots on startup
            try {
                $configJson = ConvertTo-AppJson -InputObject $config -Compress
                $this.Database.SaveConfigSnapshot($configJson)

                if (Test-Path -Path $rulesPath) {
                    $rulesJson = Get-Content -Path $rulesPath -Raw -ErrorAction Stop
                    $this.Database.SaveRulesSnapshot($rulesJson)
                }
            }
            catch {
                Write-Error "Failed to save startup database snapshots: $_"
            }
        }

        # Synchronized hashtable for safe multi-threaded memory access
        $this.SharedState = [hashtable]::Synchronized(@{
            Running       = $false
            Paused        = $false
            Queue         = $queue
            BootstrapPath = $bootstrapPath
            ConfigPath    = $configPath
            RulesPath     = $rulesPath
            WorkerCount   = $resolvedWorkerCount
            CompileLock   = New-Object System.Object
            DebugTrace    = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))
            DbPath        = $dbPath
            EventBus      = $this.EventBus
            Metrics       = [hashtable]::Synchronized(@{
                Processed          = 0L
                Failed             = 0L
                Retried            = 0L
                TotalProcessTimeMs = 0.0
                TotalQueueTimeMs   = 0.0
                PeakQueueLength    = 0
                MinFileSize        = -1L
                MaxFileSize        = 0L
                TotalFileSize      = 0L
                InitializedCount   = 0
                ActiveWorkers      = 0
            })
        })
    }

    <#
        Starts the pipeline background workers.
        Spawns worker threads inside dedicated PowerShell Runspaces.
    #>
    [void] Start() {
        if ($this.SharedState.Running) { return }

        $this.SharedState.Running = $true
        $this.SharedState.Paused = $false
        $this.SharedState.Metrics.Processed = 0L
        $this.SharedState.Metrics.Failed = 0L
        $this.SharedState.Metrics.Retried = 0L
        $this.SharedState.Metrics.TotalProcessTimeMs = 0.0
        $this.SharedState.Metrics.TotalQueueTimeMs = 0.0
        $this.SharedState.Metrics.PeakQueueLength = 0
        $this.SharedState.Metrics.MinFileSize = -1L
        $this.SharedState.Metrics.MaxFileSize = 0L
        $this.SharedState.Metrics.TotalFileSize = 0L
        $this.SharedState.Metrics.InitializedCount = 0
        $this.SharedState.Metrics.ActiveWorkers = 0
        $this.SharedState.DebugTrace.Clear()

        # Update worker count on start
        $workerCount = 1
        if ($null -ne $this.Config.WorkerCount) {
            $workerCount = [int]$this.Config.WorkerCount
        }
        $this.SharedState.WorkerCount = $workerCount

        $this.Runspaces.Clear()

        # Compile and initialize workers sequentially to prevent concurrent type compilation conflicts
        for ($i = 0; $i -lt $workerCount; $i++) {
            $runspace = [runspacefactory]::CreateRunspace()
            $runspace.Open()

            $ps = [powershell]::Create()
            $ps.Runspace = $runspace

            # Execute compilation and initialization synchronously
            $initScript = @'
            param($state)
            $ProjectRoot = Split-Path -Parent -Path (Split-Path -Parent -Path $state.BootstrapPath)
            . $state.BootstrapPath
            $worker = [Worker]::new($state)
            $worker.Initialize()
            return $worker
'@
            $ps.AddScript($initScript).AddArgument($this.SharedState) | Out-Null
            $results = $ps.Invoke()
            $workerInstance = $results[0]
            $ps.Commands.Clear()

            $ps.AddScript({
                param($w)
                try {
                    $w.Run()
                }
                catch {
                    $stack = if ($null -ne $_.ScriptStackTrace) { $_.ScriptStackTrace } else { $_.Exception.StackTrace }
                    Write-Error "Worker execution failed: $_`nStack: $stack"
                }
            }).AddArgument($workerInstance) | Out-Null

            $workerHandle = [PSCustomObject]@{
                PowerShell  = $ps
                Runspace    = $runspace
                AsyncResult = $null
            }
            $this.Runspaces.Add($workerHandle)
        }

        # Start job processing loops concurrently
        foreach ($worker in $this.Runspaces) {
            $worker.AsyncResult = $worker.PowerShell.BeginInvoke()
        }
    }

    <#
        Stops all background pipeline workers gracefully, closing and disposing the Runspaces.
    #>
    [void] Stop() {
        if (-not $this.SharedState.Running) { return }

        $this.SharedState.Running = $false

        # Await worker termination
        foreach ($worker in $this.Runspaces) {
            try {
                $worker.PowerShell.EndInvoke($worker.AsyncResult) | Out-Null
                $worker.PowerShell.Dispose()
                $worker.Runspace.Close()
                $worker.Runspace.Dispose()
            } catch {}
        }
        $this.Runspaces.Clear()
    }

    <#
        Pauses processing of new jobs without terminating workers.
    #>
    [void] Pause() {
        $this.SharedState.Paused = $true
    }

    <#
        Resumes processing of jobs.
    #>
    [void] Resume() {
        $this.SharedState.Paused = $false
    }

    <#
        Enqueues a new Job into the Pipeline queue.
        Also runs periodic database backup checks.
    #>
    [void] Enqueue([Job]$job) {
        $this.Queue.Enqueue($job)
        if ($null -ne $this.EventBus) {
            $this.EventBus.Publish('JobQueued', $job)
        }

        # Run periodic database backup check
        $now = Get-Date
        $backupInterval = 60
        if ($null -ne $this.Config.backupIntervalMinutes) {
            $backupInterval = [int]$this.Config.backupIntervalMinutes
        }
        if (($now - $this.LastBackupTime).TotalMinutes -ge $backupInterval) {
            $this.PerformBackup()
        }
    }

    <#
        Triggers an online database backup file generation.
    #>
    [void] PerformBackup() {
        if ($null -ne $this.Database) {
            try {
                $dateStr = Get-Date -Format "yyyyMMdd_HHmmss"
                $backupDir = Join-Path -Path $this.ProjectRoot -ChildPath "Database/Backup"
                $backupPath = Join-Path -Path $backupDir -ChildPath "history_backup_$dateStr.db"
                $this.Database.Backup($backupPath)
                $this.LastBackupTime = Get-Date
            }
            catch {
                Write-Error "Pipeline periodic database backup failed: $_"
            }
        }
    }

    <#
        Compiles and returns current pipeline state and metrics.
        Exposes backwards compatible keys as well as active telemetry.
    #>
    [hashtable] Status() {
        $statusStr = 'Stopped'
        if ($this.SharedState.Running) {
            $statusStr = if ($this.SharedState.Paused) { 'Paused' } else { 'Running' }
        }

        $processed = $this.SharedState.Metrics.Processed
        $totalTime = $this.SharedState.Metrics.TotalProcessTimeMs
        $avgTime = 0.0
        if ($processed -gt 0) {
            $avgTime = [math]::Round(($totalTime / $processed), 2)
        }

        # Retrieve background thread errors
        $errors = @()
        foreach ($worker in $this.Runspaces) {
            if ($null -ne $worker.PowerShell -and $worker.PowerShell.Streams.Error.Count -gt 0) {
                foreach ($err in $worker.PowerShell.Streams.Error) {
                    $errors += $err.ToString()
                }
            }
        }

        # Fire event-bus events queued during processing
        if ($null -ne $this.EventBus) {
            $this.EventBus.ProcessEvents()
        }

        return @{
            Status                = $statusStr
            QueueLength           = $this.Queue.Count()
            JobsProcessed         = $processed
            JobsFailed            = $this.SharedState.Metrics.Failed
            JobsRetried           = $this.SharedState.Metrics.Retried
            AverageProcessingTime = $avgTime
            WorkerErrors          = $errors
            DebugTrace            = $this.SharedState.DebugTrace
            ActiveWorkers         = $this.SharedState.Metrics.ActiveWorkers
        }
    }
}

# Worker.ps1
# Class representing a background pipeline processing worker.

class Worker {
    [hashtable]$State
    [object]$Config
    [hashtable]$Services
    [hashtable]$Metrics

    Worker([hashtable]$state) {
        $this.State = $state
        $this.Metrics = $state.Metrics
    }

    <#
        Initializes services and configurations locally within the runspace.
    #>
    [void] Initialize() {
        # Load local configuration from disk
        $configService = [ConfigService]::new($this.State.ConfigPath)
        $this.Config = $configService.Load()

        $dbService = $null
        if ($null -ne $this.State.DbPath -and $this.State.DbPath -ne "") {
            $dbService = [DatabaseService]::new($this.State.DbPath)
        }

        # Warm up rules cache sequentially
        $rulesService = [RuleService]::new($this.State.RulesPath)
        $rulesService.Load() | Out-Null

        $this.Services = [hashtable]::Synchronized(@{
            Metadata = [MetadataService]::new()
            Rule     = $rulesService
            Decision = [DecisionService]::new()
            Mover    = [MoveService]::new($this.Config.duplicateMode, $this.Config.createFolders)
            History  = [HistoryService]::new($this.Config.logFile, $dbService)
        })

        [System.Threading.Monitor]::Enter($this.Metrics)
        try {
            $this.Metrics.InitializedCount++
        }
        finally {
            [System.Threading.Monitor]::Exit($this.Metrics)
        }
    }

    <#
        Main processing loop executed in the background thread.
    #>
    [void] Run() {
        $localQueue = $this.State.Queue
        $localServices = $this.Services
        $localConfig = $this.Config
        $localMetrics = $this.Metrics
        $eventBus = $this.State.EventBus

        # Increment active workers count safely
        [System.Threading.Monitor]::Enter($localMetrics)
        try {
            if ($null -eq $localMetrics.ActiveWorkers) { $localMetrics.ActiveWorkers = 0 }
            $localMetrics.ActiveWorkers++
        }
        finally {
            [System.Threading.Monitor]::Exit($localMetrics)
        }

        try {
            while ($this.State.Running) {
                if ($this.State.Paused) {
                    Start-Sleep -Milliseconds 200
                    continue
                }

                # Try to dequeue
                $job = $localQueue.Dequeue()
                if ($null -eq $job) {
                    Start-Sleep -Milliseconds 100
                    continue
                }

                # Peak Queue calculation
                $qCount = $localQueue.Count()
                if ($qCount -gt $localMetrics.PeakQueueLength) {
                    $localMetrics.PeakQueueLength = $qCount
                }

                # Start job processing
                $job.StartTime = Get-Date
                $job.Status = 'Processing'
                $job.Attempts++

                # Event: JobStarted
                if ($null -ne $eventBus) { $eventBus.Publish('JobStarted', $job) }

                $fullPath = $job.SourcePath

                try {
                    $this.State.DebugTrace.Add("1. Checking lock for $fullPath") | Out-Null
                    # 1. Check lock
                    $isReady = Wait-FileReady -Path $fullPath -TimeoutSeconds 60
                    if (-not $isReady) {
                        throw "Timeout waiting for file lock release."
                    }

                    $this.State.DebugTrace.Add("2. Extracting metadata for $fullPath") | Out-Null
                    # 2. Extract metadata
                    $fileContext = $localServices.Metadata.Extract($fullPath)
                    $job.Metadata = $fileContext

                    $this.State.DebugTrace.Add("3. Resolving destination for $fullPath") | Out-Null
                    # 3. Resolve destination
                    $activeRules = $localServices.Rule.GetRules()
                    $resolution = $localServices.Decision.Resolve($fileContext, $activeRules)
                    $job.Resolution = $resolution

                    $fileSize = if ($null -ne $fileContext) { [long]$fileContext.Size } else { 0L }

                    # If skipped (no rule matched)
                    if ($null -eq $resolution -or [string]::IsNullOrEmpty($resolution.Destination)) {
                        $this.State.DebugTrace.Add("3b. Skipped $fullPath (No rule matched)") | Out-Null
                        $job.Status = 'Completed'
                        $job.EndTime = Get-Date
                        $job.Duration = ($job.EndTime - $job.StartTime).TotalMilliseconds
                        $queueTimeMs = ($job.StartTime - $job.QueueTime).TotalMilliseconds

                        # Log skip event
                        $logEntry = [LogEntry]::new('Match', $fullPath, '', $null, 'Skipped', 'No rule matched for this file.')
                        $localServices.History.AddHistory('Match', $fullPath, '', $null, $job.Duration, 'Skipped', $job.RetryCount, "", $fileSize)

                        # Update metrics
                        [System.Threading.Monitor]::Enter($localMetrics)
                        try {
                            $localMetrics.Processed++
                            $localMetrics.TotalProcessTimeMs += $job.Duration
                            $localMetrics.TotalQueueTimeMs += $queueTimeMs
                            if ($fileSize -gt 0) {
                                $localMetrics.TotalFileSize += $fileSize
                                if ($localMetrics.MinFileSize -eq -1 -or $fileSize -lt $localMetrics.MinFileSize) {
                                    $localMetrics.MinFileSize = $fileSize
                                }
                                if ($fileSize -gt $localMetrics.MaxFileSize) {
                                    $localMetrics.MaxFileSize = $fileSize
                                }
                            }
                        }
                        finally {
                            [System.Threading.Monitor]::Exit($localMetrics)
                        }

                        # Events
                        if ($null -ne $eventBus) {
                            $eventBus.Publish('JobCompleted', $job)
                            $eventBus.Publish('HistoryWritten', $logEntry)
                            $eventBus.Publish('MetricsUpdated', $localMetrics)
                        }
                        continue
                    }

                    $this.State.DebugTrace.Add("4. Moving $fullPath to $($resolution.Destination)") | Out-Null
                    # 4. Move file
                    $moveResult = $localServices.Mover.Move($fullPath, $resolution.Destination)
                    $job.Destination = $moveResult.DestinationPath

                    if (-not $moveResult.Success) {
                        throw $moveResult.Error
                    }

                    $this.State.DebugTrace.Add("5. Finished processing $fullPath successfully") | Out-Null

                    # Successfully completed job metrics and logging
                    $job.Status = 'Completed'
                    $job.EndTime = Get-Date
                    $job.Duration = ($job.EndTime - $job.StartTime).TotalMilliseconds
                    $queueTimeMs = ($job.StartTime - $job.QueueTime).TotalMilliseconds
                    $resultStr = "Success | QueueTime: $($queueTimeMs)ms | ProcessingTime: $($job.Duration)ms | Retries: $($job.RetryCount)"

                    # Write history
                    $localServices.History.AddHistory($moveResult.Action, $moveResult.SourcePath, $moveResult.DestinationPath, $resolution.MatchedRule, $job.Duration, $resultStr, $job.RetryCount, "", $fileSize)

                    # Update metrics
                    [System.Threading.Monitor]::Enter($localMetrics)
                    try {
                        $localMetrics.Processed++
                        $localMetrics.TotalProcessTimeMs += $job.Duration
                        $localMetrics.TotalQueueTimeMs += $queueTimeMs
                        if ($fileSize -gt 0) {
                            $localMetrics.TotalFileSize += $fileSize
                            if ($localMetrics.MinFileSize -eq -1 -or $fileSize -lt $localMetrics.MinFileSize) {
                                $localMetrics.MinFileSize = $fileSize
                            }
                            if ($fileSize -gt $localMetrics.MaxFileSize) {
                                $localMetrics.MaxFileSize = $fileSize
                            }
                        }
                    }
                    finally {
                        [System.Threading.Monitor]::Exit($localMetrics)
                    }

                    # Events
                    if ($null -ne $eventBus) {
                        $eventBus.Publish('RuleMatched', $resolution)
                        $eventBus.Publish('FileMoved', $job)
                        $eventBus.Publish('JobCompleted', $job)
                        $eventBus.Publish('HistoryWritten', $job)
                        $eventBus.Publish('MetricsUpdated', $localMetrics)
                    }
                }
                catch {
                    $job.Error = $_.Exception.Message
                    $this.State.DebugTrace.Add("Error caught: $($job.Error)") | Out-Null

                    # Log dynamic exception to database
                    $stack = if ($null -ne $_.ScriptStackTrace) { $_.ScriptStackTrace } else { $_.Exception.StackTrace }
                    $localServices.History.AddError($job.Id.ToString(), $_.Exception.Message, $stack)

                    # Fetch retry policies
                    $maxAttempts = 3
                    if ($null -ne $localConfig.RetryAttempts) { $maxAttempts = [int]$localConfig.RetryAttempts }

                    if ($job.Attempts -lt $maxAttempts) {
                        $job.Status = 'Retrying'
                        $job.RetryCount++
                        
                        [System.Threading.Monitor]::Enter($localMetrics)
                        try {
                            $localMetrics.Retried++
                        }
                        finally {
                            [System.Threading.Monitor]::Exit($localMetrics)
                        }

                        # Dynamic exponential backoff delay based on attempts count
                        $delay = 1
                        if ($null -ne $localConfig.RetryDelay) { $delay = [int]$localConfig.RetryDelay }
                        $backoff = $delay * [math]::Pow(2, $job.Attempts - 1)

                        $logEntry = [LogEntry]::new('Retry', $fullPath, '', $null, "Retrying ($($job.Attempts)/$maxAttempts) in $($backoff)s", $job.Error)
                        $localServices.History.Add($logEntry)

                        if ($null -ne $eventBus) {
                            $eventBus.Publish('HistoryWritten', $logEntry)
                            $eventBus.Publish('MetricsUpdated', $localMetrics)
                        }

                        Start-Sleep -Seconds $backoff
                        $localQueue.Enqueue($job)
                    }
                    else {
                        # Retry threshold exceeded - mark job as Failed
                        $job.Status = 'Failed'
                        $job.EndTime = Get-Date
                        $job.Duration = ($job.EndTime - $job.StartTime).TotalMilliseconds
                        $queueTimeMs = ($job.StartTime - $job.QueueTime).TotalMilliseconds
                        $errorMsg = "Max retries exceeded. Error: $($job.Error) | QueueTime: $($queueTimeMs)ms | ProcessingTime: $($job.Duration)ms"

                        # Log fail event
                        $logEntry = [LogEntry]::new('Process', $fullPath, '', $null, 'Failed', $errorMsg)
                        $localServices.History.Add($logEntry)

                        [System.Threading.Monitor]::Enter($localMetrics)
                        try {
                            $localMetrics.Failed++
                            $localMetrics.TotalProcessTimeMs += $job.Duration
                            $localMetrics.TotalQueueTimeMs += $queueTimeMs
                        }
                        finally {
                            [System.Threading.Monitor]::Exit($localMetrics)
                        }

                        # Events
                        if ($null -ne $eventBus) {
                            $eventBus.Publish('JobFailed', $job)
                            $eventBus.Publish('HistoryWritten', $logEntry)
                            $eventBus.Publish('MetricsUpdated', $localMetrics)
                        }
                    }
                }
            }
        }
        finally {
            # Decrement active workers count safely on exit
            [System.Threading.Monitor]::Enter($localMetrics)
            try {
                $localMetrics.ActiveWorkers--
            }
            finally {
                [System.Threading.Monitor]::Exit($localMetrics)
            }
        }
    }
}

# App.ps1
# Application orchestrator managing service initialization, pipeline startup, and watcher enqueuer.

function Start-App {
    <#
    .SYNOPSIS
        Starts the Smart Download Organizer core, starts the pipeline workers, and registers the watcher.
    .DESCRIPTION
        Initializes MetadataService, DecisionService, MoveService, and HistoryService.
        Instantiates a thread-safe JobQueue and Pipeline worker pool, starting worker threads.
        Registers FileSystemWatcher to intercept file creations/renames and enqueue jobs immediately.
    .PARAMETER AppContext
        The validated context returned by Initialize-Bootstrap.
    .OUTPUTS
        [PSCustomObject] An AppSession containing handles to the watcher and the active pipeline.
    .EXAMPLE
        $session = Start-App -AppContext $appContext
    #>
    param(
        [Parameter(Mandatory = $true)]
        [PSCustomObject]$AppContext
    )

    try {
        $config = $AppContext.Config

        # Initialize core application services
        $metadataService = [MetadataService]::new()
        $decisionService = [DecisionService]::new()
        $moveService     = [MoveService]::new($config.duplicateMode, $config.createFolders)
        $historyService  = [HistoryService]::new($config.logFile)

        # Package services
        $services = [PSCustomObject]@{
            Config   = $AppContext.ConfigService
            Rule     = $AppContext.RuleService
            Metadata = $metadataService
            Decision = $decisionService
            Mover    = $moveService
            History  = $historyService
        }

        # Initialize JobQueue and Pipeline
        $queue = [JobQueue]::new()
        $bootstrapPath = Join-Path -Path $AppContext.ProjectRoot -ChildPath "App/Bootstrap.ps1"
        $pipeline = [Pipeline]::new($queue, $services, $config, $bootstrapPath, $AppContext.ConfigPath, $AppContext.RulesPath)

        # Start background Pipeline workers
        $pipeline.Start()

        # Check watch path
        $watchPath = $config.watchFolder
        if (-not (Test-Path -Path $watchPath -PathType Container)) {
            $pipeline.Stop()
            throw "Watch folder target does not exist: $watchPath"
        }

        # Configure FileSystemWatcher
        $watcher = New-Object System.IO.FileSystemWatcher
        $watcher.Path = $watchPath
        $watcher.Filter = "*.*"
        $watcher.IncludeSubdirectories = $false
        $watcher.EnableRaisingEvents = $true

        # Watcher Action block: ONLY creates and enqueues Job, returning immediately
        $actionBlock = {
            $fullPath = $Event.SourceEventArgs.FullPath
            $fileName = $Event.SourceEventArgs.Name
            
            $data = $Event.MessageData
            
            # Load models and utilities into background watcher event scope
            . $data.BootstrapPath
            
            $queue = $data.Queue
            $config = $data.Config
            
            try {
                # Ignore directories
                if (Test-Path -Path $fullPath -PathType Container) { return }

                # Filter out temporary download extensions
                $ext = [System.IO.Path]::GetExtension($fullPath).ToLower()
                $ignored = @('.crdownload', '.part', '.tmp', '.download')
                if ($ignored -contains $ext) { return }

                # Enforce QueueLimit constraint
                $queueLimit = 1000
                if ($null -ne $config.QueueLimit) { $queueLimit = [int]$config.QueueLimit }
                
                if ($queue.Count() -ge $queueLimit) {
                    Write-Error "Queue limit reached ($queueLimit). Dropping file event: $fullPath"
                    return
                }

                # Construct Job and enqueue immediately
                $job = [Job]::new($fullPath)
                $job.QueueTime = Get-Date
                
                $queue.Enqueue($job)
            }
            catch {
                Write-Error "Error in FileSystemWatcher enqueuer: $_"
            }
        }

        # Package event listener parameters
        $eventData = @{
            Queue         = $queue
            Config        = $config
            BootstrapPath = $bootstrapPath
        }

        $guid = [Guid]::NewGuid().ToString("N")
        $createdId = "AppCreated_$guid"
        $renamedId = "AppRenamed_$guid"

        $createdSub = Register-ObjectEvent -InputObject $watcher -EventName "Created" -SourceIdentifier $createdId -Action $actionBlock -MessageData $eventData
        $renamedSub = Register-ObjectEvent -InputObject $watcher -EventName "Renamed" -SourceIdentifier $renamedId -Action $actionBlock -MessageData $eventData

        $appSession = [PSCustomObject]@{
            Watcher           = $watcher
            CreatedIdentifier = $createdId
            RenamedIdentifier = $renamedId
            Services          = $services
            Config            = $config
            Queue             = $queue
            Pipeline          = $pipeline
        }

        # Log system startup event
        $startupLog = [LogEntry]::new('SystemStartup', 'N/A', 'N/A', $null, 'Success', $null)
        $services.History.Add($startupLog)

        return $appSession
    }
    catch {
        throw "Failed to start application session. Error: $_"
    }
}

function Stop-App {
    <#
    .SYNOPSIS
        Stops the running application session, stopping pipeline workers and freeing resources.
    .PARAMETER AppSession
        The session handle returned by Start-App.
    .EXAMPLE
        Stop-App -AppSession $session
    #>
    param(
        [Parameter(Mandatory = $true)]
        [PSCustomObject]$AppSession
    )

    try {
        if ($null -ne $AppSession) {
            # Stop background pipeline workers
            if ($null -ne $AppSession.Pipeline) {
                $AppSession.Pipeline.Stop()
            }

            # Unsubscribe event listeners
            if ($null -ne $AppSession.CreatedIdentifier) {
                Unregister-Event -SourceIdentifier $AppSession.CreatedIdentifier -ErrorAction SilentlyContinue
            }
            if ($null -ne $AppSession.RenamedIdentifier) {
                Unregister-Event -SourceIdentifier $AppSession.RenamedIdentifier -ErrorAction SilentlyContinue
            }
            
            # Close FileSystemWatcher
            if ($null -ne $AppSession.Watcher) {
                $AppSession.Watcher.EnableRaisingEvents = $false
                $AppSession.Watcher.Dispose()
            }

            # Log system shutdown event
            if ($null -ne $AppSession.Services -and $null -ne $AppSession.Services.History) {
                $shutdownLog = [LogEntry]::new('SystemShutdown', 'N/A', 'N/A', $null, 'Success', $null)
                $AppSession.Services.History.Add($shutdownLog)
            }
        }
    }
    catch {
        Write-Error "Failed to cleanly stop application. Error: $_"
    }
}

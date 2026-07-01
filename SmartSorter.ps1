# SmartSorter.ps1
# Production-grade backend organizer service launcher.
# Handles application launch orchestration and clean shutdown hooks.

# Execute in an isolated local scope block to prevent global variable leakage
& {
    $PSScriptRoot = Split-Path -Parent -Path $MyInvocation.MyCommand.Path

    # 1. Bootstrap the application dependencies, paths, and configurations
    . "$PSScriptRoot/App/Bootstrap.ps1"
    
    $appContext = $null
    try {
        $appContext = Initialize-Bootstrap
    }
    catch {
        Write-Error "Bootstrapping failed. Application startup aborted."
        return
    }

    # 2. Start the application services and directory watcher
    $appSession = $null
    try {
        $appSession = Start-App -AppContext $appContext
        
        $config = $appContext.Config
        Write-Host "--------------------------------------------------------"
        Write-Host "Smart Download Organizer (Service Active)"
        Write-Host "--------------------------------------------------------"
        Write-Host "Watching Folder : $($config.watchFolder)"
        Write-Host "Log Path        : $($config.logFile)"
        Write-Host "Duplicate Mode  : $($config.duplicateMode)"
        Write-Host "Active Rules    : $($appContext.RulesPath)"
        Write-Host "--------------------------------------------------------"
        Write-Host "Press [Ctrl+C] to stop the organizer..."
        Write-Host "--------------------------------------------------------"
    }
    catch {
        Write-Error "Failed to start the application core. Error: $_"
        return
    }

    # Keep execution alive in the foreground to capture directory change events
    try {
        while ($true) {
            Start-Sleep -Seconds 1
        }
    }
    finally {
        # 3. Graceful Shutdown on Ctrl+C or termination hook
        if ($null -ne $appSession) {
            Write-Host "Initiating application shutdown..."
            . "$PSScriptRoot/App/Shutdown.ps1" -AppSession $appSession
        }
        Write-Host "Engine stopped."
    }
}

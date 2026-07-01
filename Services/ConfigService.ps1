# ConfigService.ps1
# Service responsible for loading and validating config.json.

class ConfigService {
    [string]$ConfigPath

    ConfigService([string]$configPath) {
        $this.ConfigPath = $configPath
    }

    <#
        Loads and validates the application configuration.
        Returns a PSCustomObject containing the parsed settings.
    #>
    [PSCustomObject] Load() {
        if (-not (Test-Path -Path $this.ConfigPath)) {
            throw "Configuration file not found at path: $($this.ConfigPath)"
        }

        try {
            $json = Get-Content -Path $this.ConfigPath -Raw -ErrorAction Stop
            # ConvertFrom-AppJson is loaded from JsonUtilities.ps1
            $config = ConvertFrom-AppJson -JsonText $json
            
            # Validation assertions
            $required = @('watchFolder', 'logFile', 'duplicateMode', 'createFolders', 'moveDelay', 'verbose', 'WorkerCount', 'RetryAttempts', 'RetryDelay', 'QueueLimit')
            foreach ($prop in $required) {
                if ($null -eq $config.psobject.Properties[$prop]) {
                    throw "Configuration schema error: missing property '$prop'"
                }
            }

            # Check duplicateMode validity
            $dupMode = $config.duplicateMode
            if ($dupMode -notin @('rename', 'overwrite', 'skip')) {
                throw "Configuration error: invalid duplicateMode '$dupMode'. Must be 'rename', 'overwrite', or 'skip'."
            }

            return $config
        }
        catch {
            throw "Failed to load/validate configuration: $_"
        }
    }
}

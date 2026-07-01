# Bootstrap.ps1
# Bootstraps the application by loading dependencies, verifying integrity, and building AppContext.

# Project root is the parent directory of App/ where this script lives
if ($null -eq $ProjectRoot -or $ProjectRoot -eq "") {
    $ProjectRoot = Split-Path -Parent -Path $PSScriptRoot
}

# 0. Load SQLite Assemblies for DatabaseService (handles multi-architecture x86/x64 and PS 5.1/7+ environments)
$sqliteBinDir = Join-Path -Path $ProjectRoot -ChildPath "Database/Bin"
$sqliteSubDir = if ($null -ne $PSVersionTable.PSEdition -and $PSVersionTable.PSEdition -eq "Core") { "netstandard2.0" } else { "net46" }
$sqliteTargetDir = Join-Path -Path $sqliteBinDir -ChildPath $sqliteSubDir

$interopName = if ([System.Environment]::Is64BitProcess) { "x64/SQLite.Interop.dll" } else { "x86/SQLite.Interop.dll" }
$sqliteInteropSource = Join-Path -Path $sqliteTargetDir -ChildPath $interopName
$sqliteInteropDest = Join-Path -Path $sqliteTargetDir -ChildPath "SQLite.Interop.dll"

if (-not (Test-Path -Path $sqliteInteropDest)) {
    if (Test-Path -Path $sqliteInteropSource) {
        Copy-Item -Path $sqliteInteropSource -Destination $sqliteInteropDest -Force | Out-Null
    }
}
$sqliteAssemblyPath = Join-Path -Path $sqliteTargetDir -ChildPath "System.Data.SQLite.dll"
if (Test-Path -Path $sqliteAssemblyPath) {
    [System.Reflection.Assembly]::LoadFrom($sqliteAssemblyPath) | Out-Null
}

# 1. Import every module (Utilities, Models, Services) in strict dependency order
. "$ProjectRoot/Utilities/JsonUtilities.ps1"
. "$ProjectRoot/Utilities/FileUtilities.ps1"
. "$ProjectRoot/Utilities/ValidationUtilities.ps1"

. "$ProjectRoot/Models/Rule.ps1"
. "$ProjectRoot/Models/RuleMatch.ps1"
. "$ProjectRoot/Models/ResolutionResult.ps1"
. "$ProjectRoot/Models/FileContext.ps1"
. "$ProjectRoot/Models/LogEntry.ps1"

. "$ProjectRoot/Database/DatabaseService.ps1"
. "$ProjectRoot/Services/ConfigService.ps1"
. "$ProjectRoot/Services/RuleService.ps1"
. "$ProjectRoot/Services/MetadataService.ps1"
. "$ProjectRoot/Services/DecisionService.ps1"
. "$ProjectRoot/Services/MoveService.ps1"
. "$ProjectRoot/Services/HistoryService.ps1"
. "$ProjectRoot/Metrics/MetricsService.ps1"
. "$ProjectRoot/Monitoring/HealthService.ps1"

. "$ProjectRoot/Pipeline/Job.ps1"
. "$ProjectRoot/Pipeline/Queue.ps1"
. "$ProjectRoot/Pipeline/Worker.ps1"
. "$ProjectRoot/Pipeline/EventBus.ps1"
. "$ProjectRoot/Pipeline/Pipeline.ps1"

. "$ProjectRoot/App/App.ps1"

function Initialize-Bootstrap {
    <#
    .SYNOPSIS
        Validates structural folders, asserts configurations, and initializes AppContext.
    .DESCRIPTION
        Saves path mappings, validates structure, loads configuration and rule services,
        and returns an AppContext object used to boot the application. Fails fast on errors.
    .OUTPUTS
        [PSCustomObject] The initialized AppContext.
    .EXAMPLE
        $appContext = Initialize-Bootstrap
    #>
    param()

    try {
        $configPath = Join-Path -Path $ProjectRoot -ChildPath "Config/config.json"
        $rulesPath = Join-Path -Path $ProjectRoot -ChildPath "Rules/rules.json"
        if (-not (Test-Path $rulesPath)) {
            $rulesPath = Join-Path -Path $ProjectRoot -ChildPath "Rules/extensions.json"
        }

        # Assert configuration and rules exist
        Assert-PathExists -Path $configPath -ErrorMessage "Configuration file missing at: $configPath"
        Assert-PathExists -Path $rulesPath -ErrorMessage "Rules database file missing at: $rulesPath"

        # Verify folder structure
        $requiredFolders = @(
            (Join-Path -Path $ProjectRoot -ChildPath "App")
            (Join-Path -Path $ProjectRoot -ChildPath "Models")
            (Join-Path -Path $ProjectRoot -ChildPath "Services")
            (Join-Path -Path $ProjectRoot -ChildPath "Utilities")
        )
        Assert-FolderStructure -Folders $requiredFolders

        # Initialize config and rule services
        $configService = [ConfigService]::new($configPath)
        $ruleService = [RuleService]::new($rulesPath)

        # Load configurations and rules (fails fast if schema validation fails)
        $config = $configService.Load()
        $rules = $ruleService.Load()

        # Verify log folder exists
        $logDir = [System.IO.Path]::GetDirectoryName($config.logFile)
        if (-not (Test-Path -Path $logDir)) {
            New-Item -ItemType Directory -Path $logDir -Force | Out-Null
        }

        # Build AppContext object
        $appContext = [PSCustomObject]@{
            Config        = $config
            Rules         = $rules
            ConfigPath    = $configPath
            RulesPath     = $rulesPath
            ProjectRoot   = $ProjectRoot
            ConfigService = $configService
            RuleService   = $ruleService
        }

        return $appContext
    }
    catch {
        Write-Error "Bootstrap initialization failed: $_"
        throw $_
    }
}

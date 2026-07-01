# ValidationUtilities.ps1
# Helpers for fail-fast parameter and structure assertions.

function Assert-PathExists {
    <#
    .SYNOPSIS
        Asserts that a path exists on disk, throwing a clean exception if not.
    .PARAMETER Path
        The file or directory path.
    .PARAMETER ErrorMessage
        Custom error message if assertion fails.
    #>
    param (
        [string]$Path,
        [string]$ErrorMessage = "Required path not found: $Path"
    )
    if (-not (Test-Path -Path $Path)) {
        throw $ErrorMessage
    }
}

function Assert-FolderStructure {
    <#
    .SYNOPSIS
        Asserts that all directories in an array exist.
    .PARAMETER Folders
        The array of folder paths to check.
    #>
    param (
        [string[]]$Folders
    )
    foreach ($folder in $Folders) {
        if (-not (Test-Path -Path $folder -PathType Container)) {
            throw "Required directory structure missing at: $folder"
        }
    }
}

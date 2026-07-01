# MoveService.ps1
# Service responsible for executing file moves and enforcing duplicate resolution policies.

class MoveService {
    [string]$DuplicateMode
    [bool]$CreateFolders

    MoveService([string]$duplicateMode, [bool]$createFolders) {
        $this.DuplicateMode = $duplicateMode
        $this.CreateFolders = $createFolders
    }

    <#
        Moves a file to a destination directory, creating it if needed,
        resolving duplicates, and preserving file timestamps.
        Returns a PSCustomObject outlining success, target path, action, and any error message.
    #>
    [PSCustomObject] Move([string]$sourcePath, [string]$destinationFolder) {
        try {
            if (-not (Test-Path -Path $sourcePath -PathType Leaf)) {
                return [PSCustomObject]@{
                    Success         = $false
                    SourcePath      = $sourcePath
                    DestinationPath = $null
                    Action          = 'None'
                    Result          = 'Failure'
                    Error           = "Source file does not exist: $sourcePath"
                }
            }

            if ($this.CreateFolders -and -not (Test-Path -Path $destinationFolder)) {
                New-Item -ItemType Directory -Path $destinationFolder -Force | Out-Null
            }

            $fileName = [System.IO.Path]::GetFileName($sourcePath)
            $destPath = Join-Path -Path $destinationFolder -ChildPath $fileName
            $actionTaken = 'Move'

            $sourceItem = Get-Item -LiteralPath $sourcePath
            $creationTime = $sourceItem.CreationTime
            $lastWriteTime = $sourceItem.LastWriteTime
            $lastAccessTime = $sourceItem.LastAccessTime

            if (Test-Path -Path $destPath) {
                switch ($this.DuplicateMode) {
                    'skip' {
                        return [PSCustomObject]@{
                            Success         = $true
                            SourcePath      = $sourcePath
                            DestinationPath = $destPath
                            Action          = 'Skip'
                            Result          = 'Skipped'
                            Error           = $null
                        }
                    }
                    'overwrite' {
                        Remove-Item -LiteralPath $destPath -Force -ErrorAction Stop
                        $actionTaken = 'Overwrite'
                    }
                    'rename' {
                        $baseName = [System.IO.Path]::GetFileNameWithoutExtension($sourcePath)
                        $extension = [System.IO.Path]::GetExtension($sourcePath)
                        $counter = 1
                        do {
                            $newFileName = "$baseName ($counter)$extension"
                            $destPath = Join-Path -Path $destinationFolder -ChildPath $newFileName
                            $counter++
                        } while (Test-Path -Path $destPath)
                        $actionTaken = 'Rename'
                    }
                }
            }

            Move-Item -LiteralPath $sourcePath -Destination $destPath -Force -ErrorAction Stop

            # Preserve timestamps on the moved file
            $destItem = Get-Item -LiteralPath $destPath
            $destItem.CreationTime = $creationTime
            $destItem.LastWriteTime = $lastWriteTime
            $destItem.LastAccessTime = $lastAccessTime

            return [PSCustomObject]@{
                Success         = $true
                SourcePath      = $sourcePath
                DestinationPath = $destPath
                Action          = $actionTaken
                Result          = 'Success'
                Error           = $null
            }
        }
        catch {
            return [PSCustomObject]@{
                Success         = $false
                SourcePath      = $sourcePath
                DestinationPath = $null
                Action          = 'None'
                Result          = 'Failure'
                Error           = $_.Exception.Message
            }
        }
    }
}

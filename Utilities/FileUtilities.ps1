# FileUtilities.ps1
# Helper functions for checking locks, registry mime-types, ADS source urls, and file hashing.

function Wait-FileReady {
    <#
    .SYNOPSIS
        Waits for a file to be released by other processes before performing operations.
    .PARAMETER Path
        The absolute path to the file to check.
    .PARAMETER TimeoutSeconds
        The timeout duration in seconds. Defaults to 60.
    .PARAMETER RetryIntervalMs
        The interval between retries in milliseconds. Defaults to 500.
    .OUTPUTS
        [bool] True if the file was successfully released/opened; False if it timed out.
    #>
    param (
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [int]$TimeoutSeconds = 60,

        [int]$RetryIntervalMs = 500
    )

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $timeoutMs = $TimeoutSeconds * 1000

    while ($stopwatch.ElapsedMilliseconds -lt $timeoutMs) {
        if (-not (Test-Path -Path $Path -PathType Leaf)) {
            return $false
        }

        $stream = $null
        try {
            $fileInfo = New-Object System.IO.FileInfo($Path)
            
            if ($fileInfo.IsReadOnly) {
                $stream = $fileInfo.Open([System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
            } else {
                $stream = $fileInfo.Open([System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            }
            
            if ($null -ne $stream) {
                $stream.Close()
                $stream.Dispose()
                return $true
            }
        }
        catch [System.UnauthorizedAccessException] {
            try {
                $fileInfo = New-Object System.IO.FileInfo($Path)
                $stream = $fileInfo.Open([System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
                if ($null -ne $stream) {
                    $stream.Close()
                    $stream.Dispose()
                    return $true
                }
            } catch {}
        }
        catch {}
        finally {
            if ($null -ne $stream) {
                $stream.Close()
                $stream.Dispose()
            }
        }

        Start-Sleep -Milliseconds $RetryIntervalMs
    }

    return $false
}

function Get-MimeType {
    <#
    .SYNOPSIS
        Resolves the MIME type of a file extension from the Windows registry.
    .PARAMETER Extension
        The file extension to query (e.g. '.png').
    .OUTPUTS
        [string] The content MIME type string, or $null if not resolved.
    #>
    param (
        [string]$Extension
    )
    if ([string]::IsNullOrEmpty($Extension)) { return $null }

    $extLower = $Extension.ToLower()
    $fastPath = @{
        '.txt'  = 'text/plain'
        '.zip'  = 'application/zip'
        '.rar'  = 'application/vnd.rar'
        '.7z'   = 'application/x-7z-compressed'
        '.tar'  = 'application/x-tar'
        '.gz'   = 'application/gzip'
        '.exe'  = 'application/x-msdownload'
        '.msi'  = 'application/x-msi'
        '.msix' = 'application/msix'
        '.iso'  = 'application/x-iso9660-image'
        '.img'  = 'application/octet-stream'
        '.pdf'  = 'application/pdf'
        '.docx' = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
        '.xlsx' = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
        '.pptx' = 'application/vnd.openxmlformats-officedocument.presentationml.presentation'
        '.jpeg' = 'image/jpeg'
        '.jpg'  = 'image/jpeg'
        '.png'  = 'image/png'
        '.gif'  = 'image/gif'
        '.webp' = 'image/webp'
        '.svg'  = 'image/svg+xml'
        '.mp4'  = 'video/mp4'
        '.mkv'  = 'video/x-matroska'
        '.mov'  = 'video/quicktime'
        '.mp3'  = 'audio/mpeg'
        '.wav'  = 'audio/wav'
        '.flac' = 'audio/flac'
        '.csv'  = 'text/csv'
        '.json' = 'application/json'
    }

    if ($fastPath.ContainsKey($extLower)) {
        return $fastPath[$extLower]
    }

    try {
        $regKey = [Microsoft.Win32.Registry]::ClassesRoot.OpenSubKey($Extension)
        if ($null -ne $regKey) {
            $contentType = $regKey.GetValue("Content Type")
            if ($null -ne $contentType) {
                return $contentType.ToString()
            }
        }
    }
    catch {}
    return $null
}

function Get-DownloadSourceUrl {
    <#
    .SYNOPSIS
        Extracts the source HostUrl or ReferrerUrl from a file's Zone.Identifier NTFS stream.
    .PARAMETER Path
        The absolute path to the file.
    .OUTPUTS
        [string] The source URL, or $null if not found/available.
    #>
    param (
        [string]$Path
    )
    if (-not (Test-Path -Path $Path)) { return $null }
    try {
        if (Get-Item -Path $Path -Stream Zone.Identifier -ErrorAction SilentlyContinue) {
            $content = Get-Content -Path $Path -Stream Zone.Identifier -ErrorAction SilentlyContinue
            $hostLine = $content | Where-Object { $_ -like "HostUrl=*" }
            if ($hostLine) {
                return $hostLine -replace "^HostUrl=", ""
            }
            $refLine = $content | Where-Object { $_ -like "ReferrerUrl=*" }
            if ($refLine) {
                return $refLine -replace "^ReferrerUrl=", ""
            }
        }
    }
    catch {}
    return $null
}

function Get-FileHashString {
    <#
    .SYNOPSIS
        Computes the SHA-256 hash string for a file (lazy evaluated).
    .PARAMETER Path
        The absolute path to the file.
    .OUTPUTS
        [string] The hash string, or $null if calculation failed.
    #>
    param (
        [string]$Path
    )
    if (-not (Test-Path -Path $Path -PathType Leaf)) { return $null }
    try {
        $hashObj = Get-FileHash -Path $Path -Algorithm SHA256 -ErrorAction Stop
        return $hashObj.Hash
    }
    catch {
        return $null
    }
}

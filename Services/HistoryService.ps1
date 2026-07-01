# HistoryService.ps1
# Service responsible for appending, retrieving, and clearing JSONL log histories and SQLite records.

class HistoryService {
    [string]$LogPath
    [DatabaseService]$Database

    HistoryService([string]$logPath) {
        $this.LogPath = $logPath
        $this.Database = $null
    }

    HistoryService([string]$logPath, [DatabaseService]$database) {
        $this.LogPath = $logPath
        $this.Database = $database
    }

    <#
        Retrieves the dynamic rotated log path based on the current date.
        Ensures the containing log directory exists.
    #>
    [string] GetDailyLogPath() {
        $dateStr = Get-Date -Format "yyyy-MM-dd"
        $directory = [System.IO.Path]::GetDirectoryName($this.LogPath)
        $fileName = [System.IO.Path]::GetFileNameWithoutExtension($this.LogPath)
        $ext = [System.IO.Path]::GetExtension($this.LogPath)
        
        if ([string]::IsNullOrEmpty($directory)) {
            $directory = "."
        }

        if (-not (Test-Path -Path $directory)) {
            New-Item -ItemType Directory -Path $directory -Force | Out-Null
        }

        return Join-Path -Path $directory -ChildPath "$($fileName)_$dateStr$ext"
    }

    <#
        Appends a strongly typed LogEntry to the current daily log file in JSON Lines format.
        Also inserts into SQLite history database if available.
    #>
    [void] Add([LogEntry]$entry) {
        if ($null -eq $entry) { return }

        # 1. Write to JSONL log as backup/backward compatibility
        [System.Threading.Monitor]::Enter([HistoryService])
        try {
            $destPath = $this.GetDailyLogPath()
            # ConvertTo-AppJson is loaded from JsonUtilities.ps1
            $jsonLine = ConvertTo-AppJson -InputObject $entry -Compress
            [System.IO.File]::AppendAllText($destPath, $jsonLine + [System.Environment]::NewLine)
        }
        catch {
            Write-Error "HistoryService failed to write log: $_"
        }
        finally {
            [System.Threading.Monitor]::Exit([HistoryService])
        }

        # 2. Write to SQLite database
        if ($null -ne $this.Database) {
            try {
                $id = [Guid]::NewGuid().ToString()
                $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss.fff"
                
                $ruleName = ""
                if ($null -ne $entry.Rule) {
                    if ($entry.Rule -is [Rule]) {
                        $ruleName = $entry.Rule.Name
                    } else {
                        $ruleName = $entry.Rule.ToString()
                    }
                }
                
                $this.Database.WriteHistory(
                    $id,
                    $timestamp,
                    $entry.Source,
                    $entry.Destination,
                    $ruleName,
                    0.0,
                    $entry.Result,
                    0,
                    "",
                    0L
                )
            }
            catch {
                Write-Error "HistoryService failed to write to database: $_"
            }
        }
    }

    <#
        Detailed write to database and JSONL backup.
    #>
    [void] AddHistory(
        [string]$action,
        [string]$source,
        [string]$destination,
        [object]$rule,
        [double]$duration,
        [string]$result,
        [int]$retries,
        [string]$hash,
        [long]$fileSize
    ) {
        # 1. Log to JSONL file
        $logEntry = [LogEntry]::new($action, $source, $destination, $rule, $result, $null)
        $this.Add($logEntry)

        # 2. Detailed write to SQLite database
        if ($null -ne $this.Database) {
            try {
                $id = [Guid]::NewGuid().ToString()
                $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss.fff"
                
                $ruleName = ""
                if ($null -ne $rule) {
                    if ($rule -is [Rule]) {
                        $ruleName = $rule.Name
                    } else {
                        $ruleName = $rule.ToString()
                    }
                }

                $this.Database.WriteHistory(
                    $id,
                    $timestamp,
                    $source,
                    $destination,
                    $ruleName,
                    $duration,
                    $result,
                    $retries,
                    $hash,
                    $fileSize
                )
            }
            catch {
                Write-Error "HistoryService failed to write detailed history to database: $_"
            }
        }
    }

    <#
        Writes an error entry to the SQLite database.
    #>
    [void] AddError([string]$jobId, [string]$exception, [string]$stackTrace) {
        if ($null -ne $this.Database) {
            try {
                $id = [Guid]::NewGuid().ToString()
                $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss.fff"
                $this.Database.WriteError($id, $timestamp, $jobId, $exception, $stackTrace)
            }
            catch {
                Write-Error "HistoryService failed to write error to database: $_"
            }
        }
    }

    <#
        Retrieves the last $count LogEntry objects, scanning SQLite database or falling back to daily rotated files.
    #>
    [object[]] GetLast([int]$count) {
        if ($count -le 0) { return @() }

        # Try retrieving from SQLite
        if ($null -ne $this.Database) {
            try {
                $sql = "SELECT * FROM History ORDER BY Timestamp DESC LIMIT @Limit;"
                $rows = $this.Database.ExecuteQuery($sql, @{ "Limit" = $count })
                $results = @()
                foreach ($row in $rows) {
                    $entry = [LogEntry]::new()
                    $entry.Timestamp   = $row['Timestamp']
                    $entry.Action      = "Match"
                    $entry.Source      = $row['Source']
                    $entry.Destination = $row['Destination']
                    $entry.Rule        = $row['Rule']
                    $entry.Result      = $row['Status']
                    $entry.Error       = ""
                    $results += $entry
                }
                return $results
            }
            catch {
                # Fallback to JSONL file on failure
            }
        }

        # Fallback implementation scanning files
        $results = @()
        $directory = [System.IO.Path]::GetDirectoryName($this.LogPath)
        if (-not (Test-Path -Path $directory)) { return $results }

        $fileName = [System.IO.Path]::GetFileNameWithoutExtension($this.LogPath)
        $files = Get-ChildItem -Path $directory -Filter "$fileName`_*.*" | Sort-Object LastWriteTime -Descending

        foreach ($file in $files) {
            if ($results.Count -ge $count) { break }

            $lines = Get-Content -LiteralPath $file.FullName -ErrorAction SilentlyContinue
            if ($null -ne $lines) {
                $linesArray = @($lines)
                [array]::Reverse($linesArray)

                foreach ($line in $linesArray) {
                    if ($results.Count -ge $count) { break }
                    if (-not [string]::IsNullOrWhiteSpace($line)) {
                        try {
                            $raw = ConvertFrom-AppJson -JsonText $line -AsHashtable
                            $entry = [LogEntry]::new()
                            $entry.Timestamp   = $raw['Timestamp']
                            $entry.Action      = $raw['Action']
                            $entry.Source      = $raw['Source']
                            $entry.Destination = $raw['Destination']
                            $entry.Rule        = $raw['Rule']
                            $entry.Result      = $raw['Result']
                            $entry.Error       = $raw['Error']
                            $results += $entry
                        }
                        catch {}
                    }
                }
            }
        }
        return $results
    }

    <#
        Clears all daily rotated log files and clears History table in database.
    #>
    [void] Clear() {
        $directory = [System.IO.Path]::GetDirectoryName($this.LogPath)
        if (Test-Path -Path $directory) {
            $fileName = [System.IO.Path]::GetFileNameWithoutExtension($this.LogPath)
            Get-ChildItem -Path $directory -Filter "$fileName`_*.*" | Remove-Item -Force -ErrorAction SilentlyContinue
        }

        if ($null -ne $this.Database) {
            try {
                $this.Database.ExecuteNonQuery("DELETE FROM History; DELETE FROM Errors;", $null)
            }
            catch {
                Write-Error "HistoryService failed to clear database tables: $_"
            }
        }
    }
}

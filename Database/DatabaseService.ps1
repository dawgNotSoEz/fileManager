# DatabaseService.ps1
# Service responsible for SQLite operations, migrations, backups, and transaction handling.

class DatabaseService {
    [string]$DbPath
    [string]$ConnectionString

    DatabaseService([string]$dbPath) {
        $this.DbPath = $dbPath
        $this.ConnectionString = "Data Source=$dbPath;Version=3;Pooling=True;Max Pool Size=100;Journal Mode=WAL;"
        $this.InitializeDatabase()
    }

    <#
        Initializes the database directory, opens the connection to set WAL mode, 
        and runs schema migrations sequentially.
    #>
    [void] InitializeDatabase() {
        [System.Threading.Monitor]::Enter([DatabaseService])
        try {
            $dir = [System.IO.Path]::GetDirectoryName($this.DbPath)
            if (-not [string]::IsNullOrEmpty($dir) -and -not (Test-Path -Path $dir)) {
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
            }

            $conn = [System.Data.SQLite.SQLiteConnection]::new($this.ConnectionString)
            try {
                $conn.Open()

                # 1. Set WAL (Write-Ahead Logging) and busy timeout (5000ms retry)
                $cmd = $conn.CreateCommand()
                $cmd.CommandText = "PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000;"
                $cmd.ExecuteNonQuery() | Out-Null

                # 2. Schema versioning
                $cmd.CommandText = "CREATE TABLE IF NOT EXISTS SchemaVersion (Version INTEGER PRIMARY KEY, AppliedAt TEXT NOT NULL);"
                $cmd.ExecuteNonQuery() | Out-Null

                $cmd.CommandText = "SELECT MAX(Version) FROM SchemaVersion;"
                $val = $cmd.ExecuteScalar()
                $currentVersion = 0
                if ($null -ne $val -and $val -isnot [System.DBNull]) {
                    $currentVersion = [int]$val
                }

                # 3. Apply schema creation and verification (resiliency/self-healing)
                $transaction = $conn.BeginTransaction()
                try {
                    $mCmd = $conn.CreateCommand()
                    $mCmd.Transaction = $transaction

                    # History Table
                    $mCmd.CommandText = "CREATE TABLE IF NOT EXISTS History (
                        Id TEXT PRIMARY KEY,
                        Timestamp TEXT NOT NULL,
                        Source TEXT NOT NULL,
                        Destination TEXT NOT NULL,
                        Rule TEXT,
                        Duration REAL,
                        Status TEXT,
                        Retries INTEGER,
                        Hash TEXT,
                        FileSize INTEGER
                    );"
                    $mCmd.ExecuteNonQuery() | Out-Null

                    # Create Indexes
                    $mCmd.CommandText = "CREATE INDEX IF NOT EXISTS idx_history_timestamp ON History(Timestamp);"
                    $mCmd.ExecuteNonQuery() | Out-Null
                    $mCmd.CommandText = "CREATE INDEX IF NOT EXISTS idx_history_status ON History(Status);"
                    $mCmd.ExecuteNonQuery() | Out-Null

                    # Errors Table
                    $mCmd.CommandText = "CREATE TABLE IF NOT EXISTS Errors (
                        Id TEXT PRIMARY KEY,
                        Timestamp TEXT NOT NULL,
                        JobId TEXT,
                        Exception TEXT,
                        StackTrace TEXT
                    );"
                    $mCmd.ExecuteNonQuery() | Out-Null
                    $mCmd.CommandText = "CREATE INDEX IF NOT EXISTS idx_errors_jobid ON Errors(JobId);"
                    $mCmd.ExecuteNonQuery() | Out-Null

                    # Rules Snapshots
                    $mCmd.CommandText = "CREATE TABLE IF NOT EXISTS Rules (
                        Id INTEGER PRIMARY KEY AUTOINCREMENT,
                        Timestamp TEXT NOT NULL,
                        RulesJson TEXT NOT NULL
                    );"
                    $mCmd.ExecuteNonQuery() | Out-Null

                    # Settings Snapshots
                    $mCmd.CommandText = "CREATE TABLE IF NOT EXISTS Settings (
                        Id INTEGER PRIMARY KEY AUTOINCREMENT,
                        Timestamp TEXT NOT NULL,
                        ConfigJson TEXT NOT NULL
                    );"
                    $mCmd.ExecuteNonQuery() | Out-Null

                    # Update schema version record if version is 0
                    if ($currentVersion -lt 1) {
                        $mCmd.CommandText = "INSERT INTO SchemaVersion (Version, AppliedAt) VALUES (1, datetime('now'));"
                        $mCmd.ExecuteNonQuery() | Out-Null
                    }

                    $transaction.Commit()
                }
                catch {
                    $transaction.Rollback()
                    throw "Schema initialization failed: $_"
                }
            }
            finally {
                $conn.Close()
                $conn.Dispose()
            }
        }
        finally {
            [System.Threading.Monitor]::Exit([DatabaseService])
        }
    }

    <#
        Executes a non-query SQL command (INSERT, UPDATE, DELETE) inside a static monitor lock.
    #>
    [void] ExecuteNonQuery([string]$sql, [hashtable]$parameters) {
        [System.Threading.Monitor]::Enter([DatabaseService])
        try {
            $conn = [System.Data.SQLite.SQLiteConnection]::new($this.ConnectionString)
            try {
                $conn.Open()
                $cmd = $conn.CreateCommand()
                $cmd.CommandText = $sql
                if ($null -ne $parameters) {
                    foreach ($key in $parameters.Keys) {
                        $param = $cmd.CreateParameter()
                        $param.ParameterName = "@$key"
                        $param.Value = if ($null -eq $parameters[$key]) { [System.DBNull]::Value } else { $parameters[$key] }
                        $cmd.Parameters.Add($param) | Out-Null
                    }
                }
                $cmd.ExecuteNonQuery() | Out-Null
            }
            finally {
                $conn.Close()
                $conn.Dispose()
            }
        }
        finally {
            [System.Threading.Monitor]::Exit([DatabaseService])
        }
    }

    <#
        Executes a SELECT query and returns rows as an array of hashtables.
    #>
    [object[]] ExecuteQuery([string]$sql, [hashtable]$parameters) {
        $results = @()
        [System.Threading.Monitor]::Enter([DatabaseService])
        try {
            $conn = [System.Data.SQLite.SQLiteConnection]::new($this.ConnectionString)
            try {
                $conn.Open()
                $cmd = $conn.CreateCommand()
                $cmd.CommandText = $sql
                if ($null -ne $parameters) {
                    foreach ($key in $parameters.Keys) {
                        $param = $cmd.CreateParameter()
                        $param.ParameterName = "@$key"
                        $param.Value = if ($null -eq $parameters[$key]) { [System.DBNull]::Value } else { $parameters[$key] }
                        $cmd.Parameters.Add($param) | Out-Null
                    }
                }
                $reader = $cmd.ExecuteReader()
                try {
                    while ($reader.Read()) {
                        $row = @{}
                        for ($i = 0; $i -lt $reader.FieldCount; $i++) {
                            $name = $reader.GetName($i)
                            $val = $reader.GetValue($i)
                            $row[$name] = if ($val -is [System.DBNull]) { $null } else { $val }
                        }
                        $results += $row
                    }
                }
                finally {
                    $reader.Close()
                    $reader.Dispose()
                }
            }
            finally {
                $conn.Close()
                $conn.Dispose()
            }
        }
        finally {
            [System.Threading.Monitor]::Exit([DatabaseService])
        }
        return $results
    }

    <#
        Writes a history record to the database.
    #>
    [void] WriteHistory(
        [string]$id,
        [string]$timestamp,
        [string]$source,
        [string]$destination,
        [string]$rule,
        [double]$duration,
        [string]$status,
        [int]$retries,
        [string]$hash,
        [long]$fileSize
    ) {
        $sql = "INSERT INTO History (Id, Timestamp, Source, Destination, Rule, Duration, Status, Retries, Hash, FileSize)
                VALUES (@Id, @Timestamp, @Source, @Destination, @Rule, @Duration, @Status, @Retries, @Hash, @FileSize);"
        $params = @{
            "Id"          = $id
            "Timestamp"   = $timestamp
            "Source"      = $source
            "Destination" = $destination
            "Rule"        = $rule
            "Duration"    = $duration
            "Status"      = $status
            "Retries"     = $retries
            "Hash"        = $hash
            "FileSize"    = $fileSize
        }
        $this.ExecuteNonQuery($sql, $params)
    }

    <#
        Writes an error record to the database.
    #>
    [void] WriteError(
        [string]$id,
        [string]$timestamp,
        [string]$jobId,
        [string]$exception,
        [string]$stackTrace
    ) {
        $sql = "INSERT INTO Errors (Id, Timestamp, JobId, Exception, StackTrace)
                VALUES (@Id, @Timestamp, @JobId, @Exception, @StackTrace);"
        $params = @{
            "Id"         = $id
            "Timestamp"  = $timestamp
            "JobId"      = $jobId
            "Exception"  = $exception
            "StackTrace" = $stackTrace
        }
        $this.ExecuteNonQuery($sql, $params)
    }

    <#
        Saves a snapshot of active rules.
    #>
    [void] SaveRulesSnapshot([string]$rulesJson) {
        $sql = "INSERT INTO Rules (Timestamp, RulesJson) VALUES (datetime('now'), @RulesJson);"
        $this.ExecuteNonQuery($sql, @{ "RulesJson" = $rulesJson })
    }

    <#
        Saves a snapshot of the active configuration.
    #>
    [void] SaveConfigSnapshot([string]$configJson) {
        $sql = "INSERT INTO Settings (Timestamp, ConfigJson) VALUES (datetime('now'), @ConfigJson);"
        $this.ExecuteNonQuery($sql, @{ "ConfigJson" = $configJson })
    }

    <#
        Performs a database VACUUM operation to reclaim space.
    #>
    [void] Vacuum() {
        $this.ExecuteNonQuery("VACUUM;", $null)
    }

    <#
        Native, online backup of the database to the specified path.
    #>
    [void] Backup([string]$backupPath) {
        [System.Threading.Monitor]::Enter([DatabaseService])
        try {
            $dir = [System.IO.Path]::GetDirectoryName($backupPath)
            if (-not [string]::IsNullOrEmpty($dir) -and -not (Test-Path -Path $dir)) {
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
            }

            $srcConn = [System.Data.SQLite.SQLiteConnection]::new($this.ConnectionString)
            $destConn = [System.Data.SQLite.SQLiteConnection]::new("Data Source=$backupPath;Version=3;")
            try {
                $srcConn.Open()
                $destConn.Open()
                $srcConn.BackupDatabase($destConn, "main", "main", -1, $null, 0)
            }
            finally {
                $srcConn.Close()
                $srcConn.Dispose()
                $destConn.Close()
                $destConn.Dispose()
            }
        }
        finally {
            [System.Threading.Monitor]::Exit([DatabaseService])
        }
    }
}

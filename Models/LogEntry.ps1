# LogEntry.ps1
# Class model representing a history/log log entry.

class LogEntry {
    [string]$Timestamp
    [string]$Action
    [string]$Source
    [string]$Destination
    [object]$Rule
    [string]$Result
    [string]$Error

    LogEntry() {}

    LogEntry([string]$action, [string]$source, [string]$destination, [object]$rule, [string]$result, [string]$error) {
        $this.Timestamp = (Get-Date -Format "yyyy-MM-dd HH:mm:ss.fff")
        $this.Action = $action
        $this.Source = $source
        $this.Destination = $destination
        $this.Rule = $rule
        $this.Result = $result
        $this.Error = $error
    }
}

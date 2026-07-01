# Job.ps1
# Class model representing an organizer processing job.

class Job {
    [Guid]$Id
    [datetime]$CreatedAt
    [string]$Status
    [int]$Attempts
    [string]$SourcePath
    [string]$Destination
    [object]$Resolution       # Holds [ResolutionResult]
    [object]$Metadata         # Holds [FileContext]
    [string]$Error
    [double]$Duration         # Total duration in milliseconds
    [datetime]$QueueTime
    [datetime]$StartTime
    [datetime]$EndTime
    [int]$RetryCount

    Job() {
        $this.Id = [Guid]::NewGuid()
        $this.CreatedAt = Get-Date
        $this.Status = 'Pending'
        $this.Attempts = 0
        $this.RetryCount = 0
        $this.Duration = 0.0
    }

    Job([string]$sourcePath) {
        $this.Id = [Guid]::NewGuid()
        $this.CreatedAt = Get-Date
        $this.Status = 'Pending'
        $this.Attempts = 0
        $this.RetryCount = 0
        $this.SourcePath = $sourcePath
        $this.Duration = 0.0
    }
}

# MetricsService.ps1
# Service responsible for computing, retrieving, and serializing application metrics.

class MetricsService {
    [hashtable]$MetricsState
    [object]$QueueRef
    [datetime]$StartTime

    MetricsService([hashtable]$metricsState, [object]$queueRef) {
        $this.MetricsState = $metricsState
        $this.QueueRef = $queueRef
        $this.StartTime = Get-Date
    }

    <#
        Computes the complete, formatted set of system metrics.
        Returns a hashtable containing computed enterprise metrics.
    #>
    [hashtable] GetMetrics() {
        $processed = if ($this.MetricsState.ContainsKey('Processed')) { [long]$this.MetricsState['Processed'] } else { 0L }
        $failed = if ($this.MetricsState.ContainsKey('Failed')) { [long]$this.MetricsState['Failed'] } else { 0L }
        $retried = if ($this.MetricsState.ContainsKey('Retried')) { [long]$this.MetricsState['Retried'] } else { 0L }
        
        $totalProcessTime = if ($this.MetricsState.ContainsKey('TotalProcessTimeMs')) { [double]$this.MetricsState['TotalProcessTimeMs'] } else { 0.0 }
        $totalQueueTime = if ($this.MetricsState.ContainsKey('TotalQueueTimeMs')) { [double]$this.MetricsState['TotalQueueTimeMs'] } else { 0.0 }
        
        $avgProcessTime = if ($processed -gt 0) { $totalProcessTime / $processed } else { 0.0 }
        $avgQueueTime = if ($processed -gt 0) { $totalQueueTime / $processed } else { 0.0 }

        # Get queue length from native queue or queue helper
        $currentQueue = 0
        if ($null -ne $this.QueueRef) {
            if ($this.QueueRef -is [System.Collections.Concurrent.ConcurrentQueue[object]]) {
                $currentQueue = $this.QueueRef.Count
            } elseif ($this.QueueRef.GetType().GetMethod("Count")) {
                $currentQueue = $this.QueueRef.Count()
            }
        }
        
        $peakQueue = if ($this.MetricsState.ContainsKey('PeakQueueLength')) { [int]$this.MetricsState['PeakQueueLength'] } else { 0 }

        $largestFile = if ($this.MetricsState.ContainsKey('MaxFileSize')) { [long]$this.MetricsState['MaxFileSize'] } else { 0L }
        $smallestFile = if ($this.MetricsState.ContainsKey('MinFileSize')) { [long]$this.MetricsState['MinFileSize'] } else { 0L }
        if ($smallestFile -eq -1) { $smallestFile = 0L }

        $totalFileSize = if ($this.MetricsState.ContainsKey('TotalFileSize')) { [long]$this.MetricsState['TotalFileSize'] } else { 0L }
        $avgFileSize = if ($processed -gt 0) { $totalFileSize / $processed } else { 0.0 }

        $elapsed = (Get-Date) - $this.StartTime
        $seconds = $elapsed.TotalSeconds
        if ($seconds -lt 0.1) { $seconds = 0.1 }
        $throughput = $processed / $seconds

        return @{
            "FilesProcessed"         = $processed
            "AverageProcessingTime"  = $avgProcessTime
            "AverageQueueTime"       = $avgQueueTime
            "JobsFailed"             = $failed
            "JobsRetried"            = $retried
            "CurrentQueue"           = $currentQueue
            "PeakQueue"              = $peakQueue
            "LargestFile"            = $largestFile
            "SmallestFile"           = $smallestFile
            "AverageFileSize"        = $avgFileSize
            "Throughput"             = $throughput
        }
    }
}

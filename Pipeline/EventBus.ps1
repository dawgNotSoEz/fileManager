# EventBus.ps1
# Internal thread-safe event bus for publishing and subscribing to application events.

class EventBus {
    [System.Collections.Queue]$EventQueue
    [object]$_lock
    [hashtable]$Listeners

    EventBus() {
        $this.EventQueue = New-Object System.Collections.Queue
        $this._lock = New-Object System.Object
        $this.Listeners = [hashtable]::Synchronized(@{})
    }

    <#
        Subscribes a scriptblock handler to a specific event name.
    #>
    [void] Subscribe([string]$eventName, [scriptblock]$listener) {
        [System.Threading.Monitor]::Enter($this.Listeners)
        try {
            if (-not $this.Listeners.ContainsKey($eventName)) {
                $this.Listeners[$eventName] = @()
            }
            $this.Listeners[$eventName] += $listener
        }
        finally {
            [System.Threading.Monitor]::Exit($this.Listeners)
        }
    }

    <#
        Publishes an event with a name and payload data in a thread-safe manner.
    #>
    [void] Publish([string]$eventName, [object]$data) {
        $eventObj = [PSCustomObject]@{
            EventName = $eventName
            Data      = $data
            Timestamp = Get-Date
        }
        [System.Threading.Monitor]::Enter($this._lock)
        try {
            $this.EventQueue.Enqueue($eventObj)
        }
        finally {
            [System.Threading.Monitor]::Exit($this._lock)
        }
    }

    <#
        Processes all queued events sequentially on the caller's thread (e.g. main runspace).
    #>
    [void] ProcessEvents() {
        while ($true) {
            $eventObj = $null
            [System.Threading.Monitor]::Enter($this._lock)
            try {
                if ($this.EventQueue.Count -gt 0) {
                    $eventObj = $this.EventQueue.Dequeue()
                }
            }
            finally {
                [System.Threading.Monitor]::Exit($this._lock)
            }

            if ($null -eq $eventObj) {
                break
            }

            $name = $eventObj.EventName
            if ($this.Listeners.ContainsKey($name)) {
                $handlers = $this.Listeners[$name]
                foreach ($handler in $handlers) {
                    try {
                        $handler.Invoke($eventObj)
                    }
                    catch {
                        Write-Error "EventBus handler for event '$name' failed: $_"
                    }
                }
            }
        }
    }
}

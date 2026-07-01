# Queue.ps1
# Thread-safe queue wrapper for coordinating organizer jobs across workers.

class JobQueue {
    [System.Collections.Queue]$_queue
    [object]$_lock

    JobQueue() {
        $this._queue = New-Object System.Collections.Queue
        $this._lock = New-Object System.Object
    }

    <#
        Enqueues a job into the thread-safe queue.
    #>
    [void] Enqueue([object]$job) {
        if ($null -eq $job) { return }
        [System.Threading.Monitor]::Enter($this._lock)
        try {
            $this._queue.Enqueue($job)
        }
        finally {
            [System.Threading.Monitor]::Exit($this._lock)
        }
    }

    <#
        Dequeues a job from the queue. Returns $null if empty.
    #>
    [object] Dequeue() {
        [System.Threading.Monitor]::Enter($this._lock)
        try {
            if ($this._queue.Count -gt 0) {
                return $this._queue.Dequeue()
            }
        }
        finally {
            [System.Threading.Monitor]::Exit($this._lock)
        }
        return $null
    }

    <#
        Returns the number of items in the queue.
    #>
    [int] Count() {
        [System.Threading.Monitor]::Enter($this._lock)
        try {
            return $this._queue.Count
        }
        finally {
            [System.Threading.Monitor]::Exit($this._lock)
        }
    }

    <#
        Peeks at the top item of the queue without removing it.
    #>
    [object] Peek() {
        [System.Threading.Monitor]::Enter($this._lock)
        try {
            if ($this._queue.Count -gt 0) {
                return $this._queue.Peek()
            }
        }
        finally {
            [System.Threading.Monitor]::Exit($this._lock)
        }
        return $null
    }

    <#
        Clears all items in the queue.
    #>
    [void] Clear() {
        [System.Threading.Monitor]::Enter($this._lock)
        try {
            $this._queue.Clear()
        }
        finally {
            [System.Threading.Monitor]::Exit($this._lock)
        }
    }
}

# ResolutionResult.ps1
# Class model representing a matched destination resolution result.

class ResolutionResult {
    [string]$Destination
    [object]$MatchedRule      # Holds [Rule] - typed as [object] to prevent runspace compiler lockups
    [int]$Priority
    [string]$Reason

    ResolutionResult() {}

    ResolutionResult([string]$destination, [object]$matchedRule, [int]$priority, [string]$reason) {
        $this.Destination = $destination
        $this.MatchedRule = $matchedRule
        $this.Priority = $priority
        $this.Reason = $reason
    }
}

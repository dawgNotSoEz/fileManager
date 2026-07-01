# RuleMatch.ps1
# Class model representing a matched rule evaluation.

class RuleMatch {
    [bool]$Matched
    [string]$Reason
    [int]$Priority
    [Rule]$Rule

    RuleMatch() {}

    RuleMatch([bool]$matched, [string]$reason, [int]$priority, [Rule]$rule) {
        $this.Matched = $matched
        $this.Reason = $reason
        $this.Priority = $priority
        $this.Rule = $rule
    }
}

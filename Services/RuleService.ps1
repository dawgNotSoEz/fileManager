# RuleService.ps1
# Service responsible for loading, mapping, and caching rules.json.

class RuleService {
    [string]$RulesPath
    [hashtable]$CachedRules

    RuleService([string]$rulesPath) {
        $this.RulesPath = $rulesPath
        $this.CachedRules = @{}
    }

    <#
        Loads rules from disk, parses and maps them to strongly typed Rule instances, and caches them.
    #>
    [hashtable] Load() {
        if (-not (Test-Path -Path $this.RulesPath)) {
            throw "Rules database not found at path: $($this.RulesPath)"
        }

        try {
            $json = Get-Content -Path $this.RulesPath -Raw -ErrorAction Stop
            $rawRules = ConvertFrom-AppJson -JsonText $json -AsHashtable

            $sections = @('exactFilenameRules', 'regexRules', 'keywordRules', 'extensionRules', 'mimeRules', 'sizeRules', 'websiteRules')
            $typedRules = @{}

            foreach ($section in $sections) {
                $typedRules[$section] = @()
                if ($rawRules.ContainsKey($section) -and $null -ne $rawRules[$section]) {
                    foreach ($ruleData in $rawRules[$section]) {
                        # Map each raw rule into a strongly-typed [Rule] object
                        $ruleObj = [Rule]::new($ruleData)
                        $ruleObj.Type = $section
                        $typedRules[$section] += $ruleObj
                    }
                }
            }

            # 1. Collect and pre-sort all enabled rules sequentially during load time
            $allRules = @()
            $sectionsWithOrder = @(
                @{ Section = 'exactFilenameRules'; TypeOrder = 1 }
                @{ Section = 'regexRules'; TypeOrder = 2 }
                @{ Section = 'keywordRules'; TypeOrder = 3 }
                @{ Section = 'extensionRules'; TypeOrder = 4 }
                @{ Section = 'mimeRules'; TypeOrder = 5 }
                @{ Section = 'sizeRules'; TypeOrder = 6 }
                @{ Section = 'websiteRules'; TypeOrder = 7 }
            )

            foreach ($sec in $sectionsWithOrder) {
                $key = $sec.Section
                if ($typedRules.ContainsKey($key) -and $null -ne $typedRules[$key]) {
                    foreach ($rule in $typedRules[$key]) {
                        if ($rule.Enabled) {
                            $allRules += [PSCustomObject]@{
                                Rule      = $rule
                                TypeOrder = $sec.TypeOrder
                                Priority  = $rule.Priority
                            }
                        }
                    }
                }
            }

            # Sort sequentially during boot phase to avoid concurrent Sort-Object runspace deadlocks
            $sorted = $allRules | Sort-Object Priority, TypeOrder
            $typedRules['sortedEnabledRules'] = $sorted

            $this.CachedRules = $typedRules
            return $this.CachedRules
        }
        catch {
            throw "Failed to load/parse rules: $_"
        }
    }

    <#
        Retrieves cached rules, or loads them if not already cached.
    #>
    [hashtable] GetRules() {
        if ($this.CachedRules.Count -eq 0) {
            return $this.Load()
        }
        return $this.CachedRules
    }

    <#
        Forces a reload of rules from disk (hot reload support).
    #>
    [hashtable] Reload() {
        return $this.Load()
    }
}

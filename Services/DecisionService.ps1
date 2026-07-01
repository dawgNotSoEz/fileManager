# DecisionService.ps1
# Service responsible for executing sorting logic on FileContext using rules.

class DecisionService {
    DecisionService() {}

    <#
        Resolves the target destination for a FileContext by evaluating it against cached rules.
        Contains no file I/O operations (pure logic).
        Returns a ResolutionResult object, or $null if no match was found.
    #>
    [ResolutionResult] Resolve([FileContext]$fileContext, [hashtable]$rules) {
        if ($null -eq $fileContext -or $null -eq $rules) {
            return $null
        }

        # Retrieve the pre-sorted enabled rules list from cache
        $sorted = $rules['sortedEnabledRules']
        if ($null -eq $sorted) {
            return $null
        }

        $matchedResult = $null

        # Evaluate matching rules in sorted priority order
        foreach ($item in $sorted) {
            $rule = $item.Rule
            $cond = $rule.Conditions
            $isMatch = $false
            $reason = ""

            switch ($rule.Type) {
                'exactFilenameRules' {
                    $pattern = if ($cond.ContainsKey('Pattern')) { $cond['Pattern'] } else { $cond['Filename'] }
                    if ($null -ne $pattern -and $fileContext.Name -ieq $pattern) {
                        $isMatch = $true
                        $reason = "Matched exact filename '$pattern'"
                    }
                }
                
                'regexRules' {
                    $pattern = $cond['Pattern']
                    if ($null -ne $pattern -and $fileContext.Name -match $pattern) {
                        $isMatch = $true
                        $reason = "Matched regex pattern '$pattern'"
                    }
                }

                'keywordRules' {
                    $keyword = $cond['Keyword']
                    if ($null -ne $keyword -and $fileContext.Name.ToLower().Contains($keyword.ToLower())) {
                        $isMatch = $true
                        $reason = "Matched keyword '$keyword'"
                    }
                }

                'extensionRules' {
                    $extension = $cond['Extension']
                    if ($null -ne $extension) {
                        $extCheck = $extension
                        if (-not $extCheck.StartsWith(".")) { $extCheck = ".$extCheck" }
                        if ($fileContext.Extension -ieq $extCheck) {
                            $isMatch = $true
                            $reason = "Matched extension '$extension'"
                        }
                    }
                }

                'mimeRules' {
                    $mimeType = $cond['MimeType']
                    if ($null -ne $mimeType -and $null -ne $fileContext.MimeType) {
                        if ($fileContext.MimeType -like $mimeType) {
                            $isMatch = $true
                            $reason = "Matched MIME type '$($fileContext.MimeType)' against '$mimeType'"
                        }
                    }
                }

                'sizeRules' {
                    $minSize = if ($cond.ContainsKey('MinSize')) { $cond['MinSize'] } else { $null }
                    $maxSize = if ($cond.ContainsKey('MaxSize')) { $cond['MaxSize'] } else { $null }

                    $sizeMatched = $true
                    $reasons = @()

                    if ($null -ne $minSize -and $minSize -ne "") {
                        if ($fileContext.Size -lt [long]$minSize) {
                            $sizeMatched = $false
                        } else {
                            $reasons += "size >= $minSize bytes"
                        }
                    }
                    if ($null -ne $maxSize -and $maxSize -ne "") {
                        if ($fileContext.Size -gt [long]$maxSize) {
                            $sizeMatched = $false
                        } else {
                            $reasons += "size <= $maxSize bytes"
                        }
                    }
                    if ($null -eq $minSize -and $null -eq $maxSize) {
                        $sizeMatched = $false
                    }

                    if ($sizeMatched) {
                        $isMatch = $true
                        $reason = "Matched size criteria (" + ($reasons -join " and ") + ")"
                    }
                }

                'websiteRules' {
                    $domain = $cond['Domain']
                    if ($null -ne $domain -and $null -ne $fileContext.SourceUrl) {
                        try {
                            $uri = New-Object System.Uri($fileContext.SourceUrl)
                            $hostName = $uri.Host
                            if ($hostName -eq $domain -or $hostName -like "*.$domain") {
                                $isMatch = $true
                                $reason = "Matched download source website '$domain'"
                            }
                        } catch {}
                    }
                }
            }

            if ($isMatch) {
                $matchedResult = [ResolutionResult]::new($rule.Destination, $rule, $rule.Priority, $reason)
                if ($rule.StopProcessing) {
                    break
                }
            }
        }

        return $matchedResult
    }
}

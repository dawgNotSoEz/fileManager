# JsonUtilities.ps1
# Helpers for JSON serialization and deserialization across PowerShell versions.

function ConvertFrom-AppJson {
    <#
    .SYNOPSIS
        Converts JSON raw text into hashtables or objects securely.
    .DESCRIPTION
        Supports both Windows PowerShell 5.1 and PowerShell 7+ by providing a recursive
        custom object-to-hashtable fallback parser if the native -AsHashtable parameter fails.
    .PARAMETER JsonText
        The raw JSON text string.
    .PARAMETER AsHashtable
        Converts PSCustomObjects to Hashtables recursively if specified.
    .OUTPUTS
        [object] The parsed JSON structure.
    .EXAMPLE
        $data = ConvertFrom-AppJson -JsonText (Get-Content config.json -Raw) -AsHashtable
    #>
    param(
        [Parameter(Mandatory = $true)]
        [string]$JsonText,

        [switch]$AsHashtable
    )
    
    try {
        if ($AsHashtable) {
            try {
                return $JsonText | ConvertFrom-Json -AsHashtable -ErrorAction Stop
            } catch {
                # Fallback for Windows PowerShell 5.1 lacking -AsHashtable
                $obj = $JsonText | ConvertFrom-Json -ErrorAction Stop
                
                $convertToHashtable = {
                    param($InputObject)
                    if ($null -eq $InputObject) { return $null }
                    if ($InputObject -is [System.Collections.IDictionary]) { return $InputObject }
                    if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
                        $hash = @{}
                        foreach ($property in $InputObject.psobject.Properties) {
                            $hash[$property.Name] = & $MyInvocation.MyCommand.ScriptBlock $property.Value
                        }
                        return $hash
                    }
                    if ($InputObject -is [System.Collections.IEnumerable] -and $InputObject -isnot [string]) {
                        $arr = @()
                        foreach ($item in $InputObject) {
                            $arr += & $MyInvocation.MyCommand.ScriptBlock $item
                        }
                        return $arr
                    }
                    return $InputObject
                }
                
                return & $convertToHashtable $obj
            }
        } else {
            return $JsonText | ConvertFrom-Json -ErrorAction Stop
        }
    }
    catch {
        throw "JSON Deserialization failed: $_"
    }
}

function ConvertTo-AppJson {
    <#
    .SYNOPSIS
        Converts objects or hashtables to JSON format.
    .PARAMETER InputObject
        The object to convert.
    .PARAMETER Compress
        Returns single-line compressed JSON if set.
    .OUTPUTS
        [string] The serialized JSON.
    #>
    param(
        [Parameter(Mandatory = $true)]
        $InputObject,

        [switch]$Compress
    )
    try {
        if ($Compress) {
            return $InputObject | ConvertTo-Json -Compress -Depth 20 -ErrorAction Stop
        } else {
            return $InputObject | ConvertTo-Json -Depth 20 -ErrorAction Stop
        }
    }
    catch {
        throw "JSON Serialization failed: $_"
    }
}

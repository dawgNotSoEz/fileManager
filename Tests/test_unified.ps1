# Safe JSON parsing that works on both Windows PowerShell 5.1 and PowerShell Core (6+)
$json = Get-Content "..\Rules\rules.json" -Raw
$rules = $null
try {
    $rules = ConvertFrom-Json -InputObject $json -AsHashtable -ErrorAction Stop
} catch {
    # Fallback for Windows PowerShell 5.1 (which doesn't support -AsHashtable)
    $rulesObj = ConvertFrom-Json -InputObject $json
    $rules = @{}
    
    # helper to recursively convert PSCustomObject to hashtable
    function ConvertTo-Hashtable {
        param($InputObject)
        if ($null -eq $InputObject) { return $null }
        if ($InputObject -is [System.Collections.IDictionary]) { return $InputObject }
        if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
            $hash = @{}
            foreach ($property in $InputObject.psobject.Properties) {
                $hash[$property.Name] = ConvertTo-Hashtable $property.Value
            }
            return $hash
        }
        return $InputObject
    }
    
    $rules = ConvertTo-Hashtable $rulesObj
}

. "..\Core\RuleEngine.ps1"

$file = "llama.gguf"

# Get extension and fetch destination from extension rules
$extension = [System.IO.Path]::GetExtension($file)
$destination = Get-DestinationFromExtension $extension $rules.extensionRules

Write-Host "File: $file"
Write-Host "Extension: $extension"
Write-Host "Destination: $destination"

# Safe JSON parsing that works on both Windows PowerShell 5.1 and PowerShell Core (6+)
$json = Get-Content "..\Rules\extensions.json" -Raw
$rules = $null
try {
    $rules = ConvertFrom-Json -InputObject $json -AsHashtable -ErrorAction Stop
} catch {
    # Fallback for Windows PowerShell 5.1 (which doesn't support -AsHashtable)
    $rulesObj = ConvertFrom-Json -InputObject $json
    $rules = @{}
    foreach ($property in $rulesObj.psobject.Properties) {
        $rules[$property.Name] = $property.Value
    }
}

. "..\Core\RuleEngine.ps1"

$file = "llama.gguf"

$extension = [System.IO.Path]::GetExtension($file)

$destination = Get-DestinationFromExtension $extension $rules

Write-Host $destination

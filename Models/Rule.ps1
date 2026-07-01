# Rule.ps1
# Class model representing a sorting rule.

class Rule {
    [int]$Priority
    [bool]$Enabled
    [string]$Destination
    [bool]$StopProcessing
    [string]$Name
    [string]$Type
    [object]$Conditions

    Rule() {}

    Rule([object]$data) {
        if ($null -ne $data) {
            if ($data -is [System.Collections.IDictionary]) {
                $this.Priority       = if ($data.ContainsKey('Priority')) { [int]$data['Priority'] } else { 100 }
                $this.Enabled        = if ($data.ContainsKey('Enabled')) { [bool]$data['Enabled'] } else { $true }
                $this.Destination    = if ($data.ContainsKey('Destination')) { [string]$data['Destination'] } else { "" }
                $this.StopProcessing = if ($data.ContainsKey('StopProcessing')) { [bool]$data['StopProcessing'] } else { $true }
                $this.Name           = if ($data.ContainsKey('Name')) { [string]$data['Name'] } else { "" }
                $this.Type           = if ($data.ContainsKey('Type')) { [string]$data['Type'] } else { "" }
                $this.Conditions     = $data
            } else {
                # Handle PSCustomObject or other typed objects
                $this.Priority       = if ($null -ne $data.Priority) { [int]$data.Priority } else { 100 }
                $this.Enabled        = if ($null -ne $data.Enabled) { [bool]$data.Enabled } else { $true }
                $this.Destination    = if ($null -ne $data.Destination) { [string]$data.Destination } else { "" }
                $this.StopProcessing = if ($null -ne $data.StopProcessing) { [bool]$data.StopProcessing } else { $true }
                $this.Name           = if ($null -ne $data.Name) { [string]$data.Name } else { "" }
                $this.Type           = if ($null -ne $data.Type) { [string]$data.Type } else { "" }
                
                # Convert properties to a hashtable for Conditions
                $hash = @{}
                foreach ($property in $data.psobject.Properties) {
                    $hash[$property.Name] = $property.Value
                }
                $this.Conditions = $hash
            }
        }
    }
}

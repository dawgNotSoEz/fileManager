# Shutdown.ps1
# Helper script wrapper to shut down an active application session cleanly.

param(
    [Parameter(Mandatory = $true)]
    [PSCustomObject]$AppSession
)

if ($null -ne $AppSession) {
    Stop-App -AppSession $AppSession
}

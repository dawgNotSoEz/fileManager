# MetadataService.ps1
# Service extracting file metadata context and registries information.

class MetadataService {
    MetadataService() {}

    <#
        Extracts metadata properties from a file, returning a populated [FileContext] model.
        Does not compute file hash (lazy evaluation).
    #>
    [FileContext] Extract([string]$path) {
        if (-not (Test-Path -Path $path -PathType Leaf)) {
            throw "Metadata extraction failed: File not found at path '$path'"
        }

        try {
            $item = Get-Item -LiteralPath $path -ErrorAction Stop
            $context = [FileContext]::new()

            $context.FullPath     = $item.FullName
            $context.Name         = $item.Name
            $context.Extension    = $item.Extension
            $context.Size         = $item.Length
            $context.CreationTime = $item.CreationTime
            $context.LastWriteTime = $item.LastWriteTime

            # Resolve MIME type using helper loaded from FileUtilities.ps1
            $context.MimeType = Get-MimeType -Extension $item.Extension

            # Resolve Zone.Identifier source download URL using helper loaded from FileUtilities.ps1
            $context.SourceUrl = Get-DownloadSourceUrl -Path $item.FullName
            
            $context.Hash = $null
            $context.Destination = $null
            $context.MatchedRule = $null

            return $context
        }
        catch {
            throw "Failed to extract file metadata: $_"
        }
    }

    <#
        Lazily calculates and returns the SHA-256 hash of a file context, caching it in the context object.
    #>
    [string] GetHash([FileContext]$context) {
        if ($null -eq $context) { return $null }
        if ([string]::IsNullOrEmpty($context.Hash)) {
            # Compute hash using helper loaded from FileUtilities.ps1
            $context.Hash = Get-FileHashString -Path $context.FullPath
        }
        return $context.Hash
    }
}

# FileContext.ps1
# Class model storing file extraction metadata.

class FileContext {
    $FullPath
    $Name
    $Extension
    $Size
    $CreationTime
    $LastWriteTime
    $MimeType
    $SourceUrl
    $Hash
    $Destination
    $MatchedRule

    FileContext() {}
}

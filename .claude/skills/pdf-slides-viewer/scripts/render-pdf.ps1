# Renders PDF pages (or a link-shared Google Slides/Docs file) to PNG images.
# Uses the Windows built-in Windows.Data.Pdf API. Run with Windows PowerShell 5.1 (powershell.exe).
# Keep this file ASCII only: PowerShell 5.1 reads BOM-less scripts as ANSI.
param(
    [Parameter(Mandatory = $true)][string]$Source,
    [Parameter(Mandatory = $true)][string]$OutDir,
    [string]$Pages = '',
    [ValidateRange(200, 4000)][int]$Width = 1280
)

$ErrorActionPreference = 'Stop'

if ($PSVersionTable.PSEdition -eq 'Core') {
    throw 'WinRT is not available here. Run this script with powershell.exe (Windows PowerShell 5.1).'
}

Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
$null = [Windows.Storage.StorageFolder, Windows.Storage, ContentType = WindowsRuntime]
$null = [Windows.Data.Pdf.PdfDocument, Windows.Data.Pdf, ContentType = WindowsRuntime]

$asTaskMethods = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1
}
$asTaskResult = $asTaskMethods | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
$asTaskAction = $asTaskMethods | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction' } | Select-Object -First 1

function Wait-Result($operation, [type]$resultType) {
    $task = $asTaskResult.MakeGenericMethod($resultType).Invoke($null, @($operation))
    $task.GetAwaiter().GetResult()
}

function Wait-Action($action) {
    $task = $asTaskAction.Invoke($null, @($action))
    $task.GetAwaiter().GetResult() | Out-Null
}

$outPath = (New-Item -ItemType Directory -Force -Path $OutDir).FullName

if ($Source -match '^https://docs\.google\.com/(presentation|document)/d/([A-Za-z0-9_-]+)') {
    $kind = $Matches[1]
    $id = $Matches[2]
    if ($kind -eq 'presentation') {
        $url = "https://docs.google.com/presentation/d/$id/export/pdf"
    } else {
        $url = "https://docs.google.com/document/d/$id/export?format=pdf"
    }
    $pdfPath = Join-Path $outPath 'source.pdf'
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $url -OutFile $pdfPath -UseBasicParsing
} elseif ($Source -match '^https?://') {
    throw 'Only Google Slides/Docs URLs are supported. Download other files first and pass the local path.'
} else {
    $pdfPath = (Resolve-Path -LiteralPath $Source).Path
}

# A file that is not shared by link returns an HTML sign-in page instead of a PDF.
$header = New-Object byte[] 4
$stream = [IO.File]::OpenRead($pdfPath)
try { $null = $stream.Read($header, 0, 4) } finally { $stream.Dispose() }
if ([Text.Encoding]::ASCII.GetString($header) -ne '%PDF') {
    throw "Not a PDF: $pdfPath (is the file shared with 'anyone with the link'?)"
}

$file = Wait-Result ([Windows.Storage.StorageFile]::GetFileFromPathAsync($pdfPath)) ([Windows.Storage.StorageFile])
$document = Wait-Result ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($file)) ([Windows.Data.Pdf.PdfDocument])
$folder = Wait-Result ([Windows.Storage.StorageFolder]::GetFolderFromPathAsync($outPath)) ([Windows.Storage.StorageFolder])
$pageCount = [int]$document.PageCount

$targets = @()
if ($Pages) {
    foreach ($part in $Pages.Split(',')) {
        if ($part.Trim() -notmatch '^(\d+)(?:-(\d+))?$') { throw "Invalid -Pages value: $part" }
        $first = [int]$Matches[1]
        $last = if ($Matches[2]) { [int]$Matches[2] } else { $first }
        if ($first -lt 1 -or $last -gt $pageCount -or $first -gt $last) {
            throw "Page range $part is outside 1-$pageCount"
        }
        $targets += $first..$last
    }
} else {
    $targets = 1..$pageCount
}

Write-Output "pages: $pageCount"
foreach ($number in $targets) {
    $page = $document.GetPage($number - 1)
    try {
        $name = 'page-{0:D3}.png' -f $number
        $options = [Windows.Data.Pdf.PdfPageRenderOptions]::new()
        $options.DestinationWidth = $Width
        $png = Wait-Result ($folder.CreateFileAsync($name, [Windows.Storage.CreationCollisionOption]::ReplaceExisting)) ([Windows.Storage.StorageFile])
        $output = Wait-Result ($png.OpenAsync([Windows.Storage.FileAccessMode]::ReadWrite)) ([Windows.Storage.Streams.IRandomAccessStream])
        try {
            Wait-Action ($page.RenderToStreamAsync($output, $options))
        } finally {
            $output.Dispose()
        }
        Write-Output (Join-Path $outPath $name)
    } finally {
        $page.Dispose()
    }
}

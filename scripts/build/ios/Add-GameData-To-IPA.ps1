<#
.SYNOPSIS
    Puts your own Zero Hour game files into the Generals ZH iOS IPA (built-in game data).

.DESCRIPTION
    Writes a new IPA that is a copy of the original plus every file of the given game folder
    under Payload/GeneralsXZH.app/GameData/. Sideload the new IPA as usual (Sideloadly,
    AltStore, ...); the app then starts with the built-in data, no Files app copy needed.
    The original IPA is not changed. Large files are fine (ZIP64).

    by Ahmed Hasanen - Telegram @hmdev - ipafire.com

.EXAMPLE
    .\Add-GameData-To-IPA.ps1 -Ipa .\GeneralsZH-iOS-1.04-8.ipa -GameDir "D:\Games\Command & Conquer Generals - Zero Hour"
#>
param(
    [Parameter(Mandatory = $true)][string]$Ipa,
    [Parameter(Mandatory = $true)][string]$GameDir,
    [string]$Out
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$Ipa = (Resolve-Path -LiteralPath $Ipa).Path
$GameDir = (Resolve-Path -LiteralPath $GameDir).Path.TrimEnd('\', '/')
if (-not $Out) {
    $Out = Join-Path (Split-Path $Ipa -Parent) (([IO.Path]::GetFileNameWithoutExtension($Ipa)) + '-with-data.ipa')
}
$Out = [IO.Path]::GetFullPath($Out)
if ($Out -eq $Ipa) { throw 'Output must be a different file than the input IPA.' }

$hasIni = Get-ChildItem -LiteralPath $GameDir -File | Where-Object { $_.Name -ieq 'INIZH.big' }
$hasWnd = Get-ChildItem -LiteralPath $GameDir -File | Where-Object { $_.Name -ieq 'WindowZH.big' }
if (-not $hasIni -or -not $hasWnd) {
    throw "INIZH.big / WindowZH.big not found in '$GameDir'. Point -GameDir at the Zero Hour install folder."
}

$prefix = 'Payload/GeneralsXZH.app/GameData/'
$src = [IO.Compression.ZipFile]::OpenRead($Ipa)
$dstStream = [IO.File]::Open($Out, [IO.FileMode]::Create)
$dst = New-Object IO.Compression.ZipArchive($dstStream, [IO.Compression.ZipArchiveMode]::Create)
try {
    if (-not ($src.Entries | Where-Object { $_.FullName -like 'Payload/GeneralsXZH.app/*' } | Select-Object -First 1)) {
        throw "'$Ipa' is not the Generals ZH iOS IPA (no Payload/GeneralsXZH.app)."
    }

    Write-Host '==> Copying the app'
    foreach ($e in $src.Entries) {
        # Drop the placeholder and anything already in GameData; the new data replaces it.
        if ($e.FullName.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $n = $dst.CreateEntry($e.FullName, [IO.Compression.CompressionLevel]::Optimal)
        $n.LastWriteTime = $e.LastWriteTime
        try { $n.ExternalAttributes = $e.ExternalAttributes } catch { }  # keeps Unix modes (executable bit)
        if ($e.FullName.EndsWith('/')) { continue }
        $in = $e.Open(); $o = $n.Open()
        try { $in.CopyTo($o) } finally { $o.Dispose(); $in.Dispose() }
    }

    $files = Get-ChildItem -LiteralPath $GameDir -Recurse -File
    $total = ($files | Measure-Object Length -Sum).Sum
    $done = 0
    Write-Host ("==> Adding {0} game files ({1:N1} GB)" -f $files.Count, ($total / 1GB))
    $rwr = [Convert]::ToInt32('100644', 8) -shl 16
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($GameDir.Length).TrimStart('\', '/').Replace('\', '/')
        $n = $dst.CreateEntry($prefix + $rel, [IO.Compression.CompressionLevel]::Fastest)
        $n.LastWriteTime = $f.LastWriteTime
        try { $n.ExternalAttributes = $rwr } catch { }
        $in = [IO.File]::OpenRead($f.FullName); $o = $n.Open()
        try { $in.CopyTo($o, 1MB) } finally { $o.Dispose(); $in.Dispose() }
        $done += $f.Length
        Write-Progress -Activity 'Adding game data to the IPA' -Status $rel -PercentComplete ([int](100 * $done / [Math]::Max($total, 1)))
    }
    Write-Progress -Activity 'Adding game data to the IPA' -Completed
}
finally {
    $dst.Dispose(); $dstStream.Dispose(); $src.Dispose()
}

Write-Host ("Done: {0} ({1:N1} GB). Sideload this IPA." -f $Out, ((Get-Item -LiteralPath $Out).Length / 1GB))

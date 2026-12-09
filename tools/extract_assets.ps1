# 从 APK 抽出 assets/game 到 Resources/game（仅在你想把资源打进包里时用）
param(
    [Parameter(Mandatory = $true)][string]$Apk
)

Add-Type -AssemblyName System.IO.Compression.FileSystem

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent $here
$dest = Join-Path $root 'Resources\game'

if (-not (Test-Path -LiteralPath $Apk)) {
    throw "找不到 APK: $Apk"
}

if (Test-Path -LiteralPath $dest) {
    $answer = Read-Host "Resources\game 已存在，要清掉重抽吗？(y/N)"
    if ($answer -ne 'y') { return }
    Remove-Item -LiteralPath $dest -Recurse -Force
}

New-Item -ItemType Directory -Path $dest -Force | Out-Null

$zip = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $Apk))
try {
    $prefix = 'assets/game/'
    $items = $zip.Entries | Where-Object { $_.FullName.StartsWith($prefix) -and $_.Length -gt 0 }
    $total = $items.Count
    $index = 0

    foreach ($entry in $items) {
        $index++
        $relative = $entry.FullName.Substring($prefix.Length)
        if ([string]::IsNullOrWhiteSpace($relative)) { continue }
        $target = Join-Path $dest ($relative -replace '/', '\')
        $dir = Split-Path -Parent $target
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)

        if ($index % 2000 -eq 0 -or $index -eq $total) {
            Write-Host "已抽出 $index / $total"
        }
    }
}
finally {
    $zip.Dispose()
}

$size = (Get-ChildItem -LiteralPath $dest -Recurse -File | Measure-Object -Property Length -Sum).Sum
Write-Host ("完成：{0}  ({1:N1} MB)" -f $dest, ($size / 1MB))
Write-Host "注意：这个目录不要提交到 GitHub（单文件 100MB / 仓库 1GB 限制）。"

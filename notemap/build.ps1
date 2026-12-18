# NoteMap Build Script (Cangjie 1.0.5 + Windows winsqlite3.dll)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$src = Join-Path $root 'src'
$build = Join-Path $root 'build'
New-Item -ItemType Directory -Force -Path $build | Out-Null

$files = Get-ChildItem $src -Recurse -Filter *.cj | Sort-Object FullName | ForEach-Object { $_.FullName }
if ($files.Count -eq 0) {
    throw "No .cj source files found in $src"
}

$outExe = Join-Path $build 'notemap.exe'
Write-Host ("Building NoteMap ({0} Cangjie source files)..." -f $files.Count)
& cjc @files -L "C:\Windows\System32" -l winsqlite3 -o $outExe
if ($LASTEXITCODE -ne 0) {
    throw "Build failed with exit code $LASTEXITCODE"
}
Write-Host ("Build succeeded -> {0}" -f $outExe)

# NoteMap Unit Test Runner (std.unittest + winsqlite3.dll)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$src = Join-Path $root 'src'
$tests = Join-Path $root 'tests'
$build = Join-Path $root 'build'
New-Item -ItemType Directory -Force -Path $build | Out-Null

$libFiles = Get-ChildItem $src -Recurse -Filter *.cj |
    Where-Object { $_.Name -ne 'main.cj' } |
    Sort-Object FullName |
    ForEach-Object { $_.FullName }

$testFiles = Get-ChildItem $tests -Recurse -Filter *.cj |
    Sort-Object FullName |
    ForEach-Object { $_.FullName }

$allFiles = @($libFiles) + @($testFiles)
$outExe = Join-Path $build 'notemap_test.exe'

Write-Host ("Compiling tests ({0} files)..." -f $allFiles.Count)
& cjc --test @allFiles -L "C:\Windows\System32" -l winsqlite3 -o $outExe
if ($LASTEXITCODE -ne 0) {
    throw "Test compilation failed with exit code $LASTEXITCODE"
}

Write-Host "Running std.unittest suite..."
& $outExe
if ($LASTEXITCODE -ne 0) {
    throw "Unit tests failed with exit code $LASTEXITCODE"
}
Write-Host "All unit tests passed!"

# Makes a zip for Windows, 64-bit. Runs on Windows, in the project or anywhere else:
#
#     powershell -ExecutionPolicy Bypass -File tool\package_windows.ps1
#
# Older versions of PowerShell only read plain letters, so there are no others in here.
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')

function Stop-Here($text) { Write-Host $text -ForegroundColor Red; exit 1 }

# a second Flutter can be named in the same way as on the other systems
if ($env:MERGANSER_FLUTTER) { $env:PATH = "$env:MERGANSER_FLUTTER\bin;$env:PATH" }
if (Test-Path "$env:USERPROFILE\.cargo\bin") { $env:PATH = "$env:USERPROFILE\.cargo\bin;$env:PATH" }
foreach ($program in 'flutter', 'dart', 'cargo', 'git') {
    if (-not (Get-Command $program -ErrorAction SilentlyContinue)) { Stop-Here "$program can't be found. It has to be on the PATH." }
}

$found = Select-String -Path pubspec.yaml -Pattern '^version:\s*(\d+\.\d+\.\d+)' | Select-Object -First 1
if (-not $found) { Stop-Here 'The version in pubspec.yaml has to be three numbers, such as 1.6.0.' }
$version = $found.Matches[0].Groups[1].Value

# Microsoft's runtime isn't on every computer, and nothing starts without it. Visual Studio has it for programs to bring along.
$needed = 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll'
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
if (-not (Test-Path $vswhere)) { Stop-Here 'Visual Studio with "Desktop development with C++" is needed.' }
$runtime = $null
foreach ($studio in @(& $vswhere -latest -products * -property installationPath)) {
    $runtime = Get-ChildItem "$studio\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" -Directory -ErrorAction SilentlyContinue |
        Where-Object { $folder = $_.FullName; -not ($needed | Where-Object { -not (Test-Path (Join-Path $folder $_)) }) } |
        Sort-Object { [version](Get-Item (Join-Path $_.FullName 'vcruntime140.dll')).VersionInfo.FileVersionRaw } |
        Select-Object -Last 1
}
if (-not $runtime) { Stop-Here "Visual Studio doesn't have $($needed -join ', '). Add ""Desktop development with C++"" in its installer." }

# what an earlier build left there would end up in the zip
$built = 'build\windows\x64\runner\Release'
if (Test-Path $built) { Remove-Item $built -Recurse -Force }
# only a package knows its version, and looks for newer ones
flutter build windows --release "--dart-define=MERGANSER_VERSION=$version"
if ($LASTEXITCODE -ne 0) { Stop-Here "Flutter couldn't build it." }

$work = Join-Path ([IO.Path]::GetTempPath()) ('merganser-' + [Guid]::NewGuid())
try {
    $app = Join-Path $work 'merganser'
    New-Item $app -ItemType Directory | Out-Null
    Copy-Item "$built\*" $app -Recurse
    foreach ($file in $needed) { Copy-Item (Join-Path $runtime.FullName $file) $app }
    dart tool/packing.dart licences "$app\licences" "$app\data\flutter_assets" x86_64-pc-windows-msvc
    if ($LASTEXITCODE -ne 0) { Stop-Here "The licences couldn't be collected." }
    foreach ($file in @('merganser.exe', 'merganser_engine.dll', 'flutter_windows.dll', 'data\app.so', 'data\icudtl.dat', 'licences\GPL-3.txt') + $needed) {
        if (-not (Test-Path (Join-Path $app $file))) { Stop-Here "$file is missing from the build." }
    }

    # the name is the one that lib/model/updates.dart asks for
    $zip = "build/merganser_${version}_windows_x64.zip"
    if (Test-Path $zip) { Remove-Item $zip }
    # that of Windows itself, as the tar that comes with git can't make a zip
    & "$env:SystemRoot\System32\tar.exe" -a -c -f $zip -C $work merganser
    if ($LASTEXITCODE -ne 0) { Stop-Here "The zip couldn't be made." }
} finally {
    if (Test-Path $work) { Remove-Item $work -Recurse -Force }
}

Write-Host
Write-Host "$zip is ready, $([math]::Round((Get-Item $zip).Length / 1MB)) MB."
dart tool/packing.dart origin $zip
if ($LASTEXITCODE -ne 0) { Stop-Here "It couldn't be written down which commit it was made from." }

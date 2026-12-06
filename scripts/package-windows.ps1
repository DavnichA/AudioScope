$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')
cargo build --release --locked
if ($LASTEXITCODE -ne 0) { throw 'Rust build failed' }
New-Item -ItemType Directory -Force dist | Out-Null
$nsis = Get-Command makensis.exe -ErrorAction SilentlyContinue
$compiler = if ($nsis) { $nsis.Source } else { "${env:ProgramFiles(x86)}\NSIS\makensis.exe" }
if (!(Test-Path $compiler)) { throw 'Install NSIS from https://nsis.sourceforge.io and run this script again.' }
& $compiler packaging\windows\installer.nsi
if ($LASTEXITCODE -ne 0) { throw 'Installer packaging failed' }
Compress-Archive -Force target\release\audioscope.exe dist\AudioScope-0.3.2-Windows-x64-portable.zip

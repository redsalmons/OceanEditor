# Build both Windows installers (x64 + arm64).
#
# The installer icon comes from MUI_ICON/MUI_UNICON in setup.nsi -- the icon
# is embedded by makensis at compile time. Do NOT post-patch the exe with
# UpdateResource: NSIS payloads live in the PE overlay and UpdateResource
# truncates the file to a few hundred KB. setup.nsi must stay ASCII-encoded
# (makensis reads ACP).
#
# Prereq: bundles already built:
#   build\windows\x64\runner\Release   (see AGENTS cross-build notes)
#   build\windows\arm64\runner\Release (flutter build windows --release)
# Usage: powershell -File installer\build.ps1

$ErrorActionPreference = 'Stop'
$nsis = 'C:\Program Files (x86)\NSIS\makensis.exe'
$dist = Join-Path $PSScriptRoot '..\..\dist'

foreach ($arch in 'x64', 'arm64') {
    $out = Join-Path $dist "AdamantSetup-windows-$arch.exe"
    & $nsis "/DSRCDIR=..\build\windows\$arch\runner\Release" "/DARCH=$arch" "/DOUT=$out" (Join-Path $PSScriptRoot 'setup.nsi') | Select-Object -Last 3
}

Write-Host "installers ready in $dist"

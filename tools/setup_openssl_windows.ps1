# Installs a static OpenSSL (>= 3.2, for HPKE), zlib (payload compression) and libcurl (SMTP/IMAP mail transport)
# with vcpkg and prints the environment variables the Flutter Windows build needs. Run from a Developer PowerShell
# for VS. Requires git and Visual Studio 2022 C++ workload.
param(
  [string]$VcpkgRoot = $(if ($env:VCPKG_ROOT) { $env:VCPKG_ROOT } else { "$env:USERPROFILE\vcpkg" }),
  [string]$Triplet = $(if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64-windows-static-md" } else { "x64-windows-static-md" })
)
$ErrorActionPreference = "Stop"
if (-not (Test-Path $VcpkgRoot)) {
  git clone https://github.com/microsoft/vcpkg.git $VcpkgRoot
  & "$VcpkgRoot\bootstrap-vcpkg.bat" -disableMetrics
}
& "$VcpkgRoot\vcpkg.exe" install "openssl:$Triplet" "zlib:$Triplet" "curl[openssl]:$Triplet"
$root = "$VcpkgRoot\installed\$Triplet" -replace '\\', '/'
Write-Host ""
Write-Host "OpenSSL, zlib and libcurl installed. Export these before 'flutter build windows' (or set them permanently with setx):"
Write-Host "  `$env:OPENSSL_ROOT_DIR = '$root'"
Write-Host "  `$env:ZLIB_ROOT = '$root'"
Write-Host "  `$env:CURL_ROOT = '$root'   # enables OD_HAVE_CURL; without it mail sync reports UNSUPPORTED"

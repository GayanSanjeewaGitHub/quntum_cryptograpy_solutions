# Shared helper: find a usable openssl.exe.
#
# OpenSSL 3.5+ is required (native FIPS 203 ML-KEM support, no plugins).
# On this machine it ships inside Git for Windows but isn't on PATH, so
# we fall back to Git's bundled copy if `openssl` isn't found directly.

function Resolve-OpenSsl {
    $cmd = Get-Command openssl -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }

    $candidates = @(
        "$env:ProgramFiles\Git\mingw64\bin\openssl.exe",
        "$env:ProgramFiles\Git\usr\bin\openssl.exe",
        "C:\Program Files\OpenSSL-Win64\bin\openssl.exe"
    )
    foreach ($path in $candidates) {
        if (Test-Path $path) { return $path }
    }

    throw "openssl.exe not found. Install OpenSSL 3.5+ (e.g. via Git for Windows, " +
          "which bundles it under <Git install>\mingw64\bin) and ensure it's reachable."
}

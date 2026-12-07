# "App B" - the bank's TLS 1.3 server.
#
# Serves payload.txt (a fake confidential transaction) over TLS 1.3.
# Authentication: RSA 2048 certificate (certs/server.crt / server.key) - unchanged.
# Key exchange groups: hybrid PQC first (X25519MLKEM768 / SecP256r1MLKEM768),
# classical ECDHE kept as fallback (X25519 / P-256).
#
# This is the PQC MIGRATION branch. Diff against main to see that this
# -groups line is the ONLY change needed to make the key exchange
# quantum-resistant - no code changes, same cert, same TLS version.

param(
    [int]$Port = 4433
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
. "$root\common.ps1"
$openssl = Resolve-OpenSsl

Push-Location $PSScriptRoot
try {
    Write-Host "=== PQC-migrated TLS 1.3 server (RSA cert + hybrid ML-KEM-768 key exchange) ===" -ForegroundColor Cyan
    Write-Host "Listening on 127.0.0.1:$Port, serving payload.txt`n"

    & $openssl s_server `
        -accept $Port `
        -cert "$root\certs\server.crt" `
        -key  "$root\certs\server.key" `
        -tls1_3 `
        -groups X25519MLKEM768:SecP256r1MLKEM768:X25519:P-256 `
        -WWW
}
finally {
    Pop-Location
}

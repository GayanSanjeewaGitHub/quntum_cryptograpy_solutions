# "App B" - the bank's TLS 1.3 server.
#
# Serves payload.txt (a fake confidential transaction) over TLS 1.3.
# Authentication: RSA 2048 certificate (certs/server.crt / server.key).
# Key exchange groups: classical ECDHE only (X25519 / P-256 / P-384).
#
# This is the CLASSICAL baseline branch. See ../pqc-migration branch /
# README.md for the one-line change that makes this quantum-resistant.

param(
    [int]$Port = 4433
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
. "$root\common.ps1"
$openssl = Resolve-OpenSsl

Push-Location $PSScriptRoot
try {
    Write-Host "=== Classical TLS 1.3 server (RSA cert + ECDHE key exchange) ===" -ForegroundColor Cyan
    Write-Host "Listening on 127.0.0.1:$Port, serving payload.txt`n"

    & $openssl s_server `
        -accept $Port `
        -cert "$root\certs\server.crt" `
        -key  "$root\certs\server.key" `
        -tls1_3 `
        -groups X25519:P-256:P-384 `
        -WWW
}
finally {
    Pop-Location
}

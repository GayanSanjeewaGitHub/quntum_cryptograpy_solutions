# Generates a throwaway self-signed RSA 2048 certificate for the demo.
# Open-source tool used: OpenSSL (already on PATH). Good enough for a
# local POC - for anything beyond that, use a real CA (e.g. step-ca,
# smallstep, or your org's PKI) instead of self-signed certs.

$ErrorActionPreference = "Stop"
$certDir = $PSScriptRoot
. "$certDir\..\common.ps1"
$openssl = Resolve-OpenSsl

& $openssl req -x509 -newkey rsa:2048 `
    -keyout "$certDir\server.key" `
    -out    "$certDir\server.crt" `
    -days 365 -nodes `
    -subj "/CN=localhost" `
    -addext "subjectAltName=DNS:localhost,IP:127.0.0.1"

Write-Host "`nGenerated:"
Write-Host "  $certDir\server.key (RSA 2048 private key)"
Write-Host "  $certDir\server.crt (self-signed certificate)"

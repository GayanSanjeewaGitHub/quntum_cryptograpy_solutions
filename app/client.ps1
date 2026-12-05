# "App A" - the client that fetches a confidential payload from the bank server.
#
# By default it connects through the eavesdropper (sniffer/sniffer.py) on
# port 4444, which transparently forwards to the real server on 4433 and
# writes a copy of every byte to ../harvested/. That stands in for an
# attacker already positioned on the wire (compromised router, ISP, etc.).
#
# Connect straight to the server (-Port 4433) to see the same handshake
# without an observer in the path.

param(
    [string]$ConnectHost = "127.0.0.1",
    [int]$Port = 4444
)

$ErrorActionPreference = "Stop"
. "$PSScriptRoot\..\common.ps1"
$openssl = Resolve-OpenSsl

Write-Host "=== PQC-migrated TLS 1.3 client (RSA cert + hybrid ML-KEM-768 key exchange) ===" -ForegroundColor Cyan
Write-Host "Connecting to $ConnectHost`:$Port and requesting /payload.txt`n"

$requestFile = [System.IO.Path]::GetTempFileName()
try {
    # PowerShell has no native stdin-from-file redirection for external
    # programs (piping a string can leave openssl waiting for EOF), so
    # shell out to cmd.exe which supports plain `<` file redirection.
    [System.IO.File]::WriteAllText($requestFile, "GET /payload.txt HTTP/1.0`r`n`r`n")
    $cmdLine = "`"$openssl`" s_client -connect $ConnectHost`:$Port -tls1_3 -groups X25519MLKEM768:SecP256r1MLKEM768:X25519:P-256 -quiet < `"$requestFile`""
    cmd.exe /c $cmdLine
}
finally {
    Remove-Item $requestFile -ErrorAction SilentlyContinue
}

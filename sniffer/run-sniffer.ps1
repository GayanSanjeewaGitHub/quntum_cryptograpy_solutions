# Starts the "intermediate person" - a passive TCP relay sitting between
# the client and the server. Captures every raw byte to ../harvested/.

param(
    [int]$ListenPort = 4444,
    [int]$TargetPort = 4433
)

python "$PSScriptRoot\sniffer.py" --listen-port $ListenPort --target-port $TargetPort --out "$PSScriptRoot\..\harvested"

# Harvest-Now-Decrypt-Later: TLS 1.3 POC (RSA baseline -> PQC migration)

A minimal, two-process demo for showing *why* "we already use TLS 1.3" is
not, by itself, a quantum-safe answer — and exactly what changes when you
migrate to post-quantum cryptography (PQC).

This is the **PQC migration branch** (hybrid ML-KEM-768 key exchange).
Switch to `main` to see the classical RSA/ECDHE baseline and diff the two.

## The story in one paragraph

Two apps talk over TLS 1.3 with a standard RSA certificate. An attacker
sitting on the wire (`sniffer/sniffer.py`) can't read the traffic today —
but they don't need to. They just record it. TLS 1.3's confidentiality
comes from an **ephemeral (EC)DHE key exchange**, not from RSA — RSA here
only signs the certificate (authentication), it is not used to encrypt
anything. Both the elliptic-curve key exchange *and* RSA signatures are
broken by Shor's algorithm on a large enough quantum computer. So every
byte captured today is a time bomb: harmless now, readable the day a
cryptographically-relevant quantum computer (CRQC) exists. That's the
**Harvest Now, Decrypt Later (HNDL)** threat. The fix is to swap the key
exchange for a lattice-based KEM (ML-KEM, FIPS 203) that Shor's algorithm
does not break — see the `pqc-migration` branch for the one-line change.

## Components

| Path | Role |
|---|---|
| `certs/make-certs.ps1` | Generates a throwaway self-signed RSA 2048 cert (open-source tool: OpenSSL). For anything beyond a local POC, use a real CA (step-ca / your org PKI) instead. |
| `app/server.ps1` | "App B" — TLS 1.3 server, serves `app/payload.txt` (a fake confidential bank transaction) via `openssl s_server`. |
| `app/client.ps1` | "App A" — TLS 1.3 client, fetches the payload via `openssl s_client`. |
| `sniffer/sniffer.py` | The "intermediate person": a passive TCP relay with no private key. Forwards bytes transparently and writes a copy of everything it sees to `harvested/`. |
| `common.ps1` | Shared helper to locate `openssl.exe` (OpenSSL 3.5+ required). |

**Tooling note:** everything here runs on stock **OpenSSL 3.5**, which has
*native* FIPS 203 ML-KEM support (`openssl list -tls-groups` already shows
`MLKEM768`, `X25519MLKEM768`, etc. with the `default` provider — no
plugin like oqs-provider needed). That's the best open-source tool for a
quick, no-install POC — check your version with `openssl version`.

## Prerequisites

- OpenSSL 3.5+ (verify: `openssl version`). On Windows it's bundled with
  Git for Windows under `<Git install>\mingw64\bin\openssl.exe` even if
  it's not on `PATH` — `common.ps1` finds it automatically.
- Python 3.8+ (for the sniffer only).

## Running the PQC demo (this branch)

Open three terminals in the repo root.

**1. Generate the cert (once):**
```powershell
.\certs\make-certs.ps1
```

**2. Start the server:**
```powershell
.\app\server.ps1
```

**3. Start the eavesdropper** (sits between client and server):
```powershell
.\sniffer\run-sniffer.ps1
```

**4. Run the client** (connects *through* the sniffer, not directly to the server):
```powershell
.\app\client.ps1
```

You'll see the confidential payload delivered successfully over a real
TLS 1.3 handshake, **and** the sniffer terminal will show raw captured
bytes being written to `harvested/capture_<timestamp>.bin`. Open that
file in a hex viewer — it's ciphertext, not the transaction JSON. The
attacker still gets a copy, same as before — the difference is what
that copy is worth to them long-term.

### Proving what was actually negotiated

```powershell
$req = [System.IO.Path]::GetTempFileName()
[System.IO.File]::WriteAllText($req, "GET /payload.txt HTTP/1.0`r`n`r`n")
cmd /c "openssl s_client -connect 127.0.0.1:4444 -tls1_3 -groups X25519MLKEM768:SecP256r1MLKEM768:X25519:P-256 -trace -quiet < `"$req`"" | Select-String "NamedGroup"
```
On this branch the negotiated `NamedGroup` is `X25519MLKEM768` — a
hybrid of classical X25519 and lattice-based ML-KEM-768. ML-KEM's
security reduces to a lattice problem with no known efficient quantum
algorithm, so traffic harvested today stays safe even against a future
cryptographically-relevant quantum computer (CRQC). RSA still only
signs the certificate, same as on `main` — that part is unchanged here
(see "What this POC intentionally does NOT cover" below).

## Comparing against the classical baseline

```powershell
git checkout main
```

Re-run the same three steps (server, sniffer, client) on `main` — the
run instructions don't change between branches. Diff the two to see
exactly what migrating to PQC required:

```powershell
git diff main pqc-migration -- app/server.ps1 app/client.ps1
```

The entire change is the `-groups` list passed to OpenSSL: here, the
hybrid group `X25519MLKEM768` (classical X25519 **combined** with
ML-KEM-768, per the IETF hybrid-KEM design) is offered first, with
classical groups kept as fallback. No application code changed. No
certificate changed — the server still authenticates with the same RSA
cert; only the key exchange that derives the session's symmetric keys
is now post-quantum. On `main`, the same `-trace` command (with
`-groups X25519:P-256:P-384`) shows only classical `NamedGroup` values
(`ecdh_x25519`, `secp256r1`, ...) — exactly what Shor's algorithm solves
efficiently on a CRQC.

## Why hybrid (X25519MLKEM768) and not pure ML-KEM?

This mirrors what Chrome, Cloudflare, and AWS already ship in production:
the connection is secure as long as *either* component holds. If ML-KEM
turns out to have an unknown classical weakness, X25519 still protects
you; if a quantum computer arrives, ML-KEM does. It's strictly
risk-reducing during the transition period, at the cost of a larger
handshake (~1.2 KB bigger ClientHello/ServerHello — easy to see by
comparing the capture file sizes in `harvested/` between branches).

## What this POC intentionally does NOT cover

- **Certificate signatures are still classical (RSA).** HNDL doesn't
  apply to signatures the same way (an attacker can't forge a signature
  retroactively from recorded traffic), so it's lower priority than the
  key-exchange fix — but a full migration eventually also moves
  certificate signing to ML-DSA (FIPS 204). OpenSSL 3.5 supports this
  too (`openssl list -signature-algorithms | grep -i mldsa`); out of
  scope for this POC to keep the diff minimal and focused on HNDL.
- **Certificate management**: this POC uses a throwaway self-signed cert
  for speed. For real deployments, use an actual CA — `step-ca`/smallstep
  is a solid open-source choice, or your org's existing PKI.
- **Active MITM (tampering).** The sniffer here is passive (read-only,
  it doesn't try to strip or downgrade TLS) — the point is to demonstrate
  harvesting, not a live interception attack.

# Session Summary: RSA -> Post-Quantum (ML-KEM) Migration POC

## Context / goal

Demonstrate, with a working POC, why "we already use TLS 1.3" is not by
itself a quantum-safe answer, show an attacker harvesting ciphertext
today ("harvest now, decrypt later" / HNDL), then show the minimal real
change needed to migrate the key exchange to post-quantum (ML-KEM).

## What was built

Repo: this project. Two git branches:

- **`Main`** — classical baseline. `openssl s_server`/`s_client` do a
  real TLS 1.3 handshake using a self-signed RSA 2048 certificate and
  classical ECDHE groups (`X25519:P-256:P-384`). A Python TCP relay
  (`sniffer/sniffer.py`) sits between client and server with no private
  key, forwards bytes transparently, and writes a copy of every byte to
  `harvested/` — standing in for a passive network attacker.
- **`pqc-migration`** — same everything, except the `-groups` value
  passed to OpenSSL becomes `X25519MLKEM768:SecP256r1MLKEM768:X25519:P-256`
  (hybrid ML-KEM-768 first, classical kept as fallback). That one line
  is the entire diff (`git diff Main pqc-migration -- app/server.ps1
  app/client.ps1`) — no app code, no certificate change.

Tooling choice: **OpenSSL 3.5+**, which has *native* FIPS 203 ML-KEM
support — no oqs-provider or other plugin needed. Verified live with
`openssl s_client -trace`, confirming the real negotiated group switches
from classical `ecdh_x25519` (main) to `X25519MLKEM768` (pqc-migration).

## Q&A covered, in order

**1. Why RSA 2048 for the demo cert, and what is OpenSSL?**
RSA 2048 is just the common real-world default; the demo's point holds
at any RSA key size because Shor's algorithm breaks RSA by factoring the
modulus regardless of size — bigger keys raise the bar against
*classical* brute force, not quantum attacks. OpenSSL is the open-source
library/CLI toolkit implementing TLS and most crypto primitives
underneath most servers and languages; `openssl s_server`/`s_client`
were used directly as the demo's two "apps."

**2. How does TLS 1.3 group negotiation actually work?**
RSA in TLS 1.3 only signs the certificate (authentication) — it is
*not* used for key exchange. Confidentiality comes from ephemeral
(EC)DHE, negotiated via the `supported_groups`/`key_share` extensions in
ClientHello/ServerHello. If client and server don't initially agree, a
`HelloRetryRequest` forces one extra round trip to a mutually supported
group. This was proven empirically mid-session: a stale classical-only
test server forced a PQC-offering client to downgrade via HRR.

**3. FastAPI/Uvicorn and TLS 1.3 — where does it actually happen?**
FastAPI route code never touches TLS; it happens at whatever layer owns
the raw socket (Uvicorn directly, or a reverse proxy in front). Pinning
TLS 1.3 is `ssl.SSLContext` with `minimum_version = maximum_version =
TLSv1_3`; RSA shows up only as the `.crt`/`.key` files loaded via
`load_cert_chain`, never as crypto code you write. Key finding: CPython's
bundled `ssl` module links OpenSSL 3.0.16 in this environment, which has
**no ML-KEM support at all** — so a Uvicorn-terminated FastAPI app can't
do PQC key exchange until Python itself is linked against OpenSSL 3.5+.
Practical fix today: terminate TLS at a reverse proxy (nginx/Caddy/HAProxy)
built against OpenSSL 3.5+, keep FastAPI on plain HTTP behind it.

**4. Cross-language/runtime PQC support survey (Dec 2026 snapshot)**

| Runtime | TLS engine | ML-KEM default? |
|---|---|---|
| Node.js 22.20+ / 24.5+ | bundles its own OpenSSL 3.5.x | Yes, on by default |
| Java JDK 27+ (JEP 527, GA Sept 2026) | own pure-Java JSSE, no OpenSSL | Yes, `X25519MLKEM768` first in default list |
| nginx (any version) | passthrough to linked OpenSSL | Yes, if linked OpenSSL is 3.5+ |
| Python (CPython `ssl`) | wraps linked OpenSSL | Only if linked against OpenSSL 3.5+ (most current installs aren't) |
| Go 1.24+ | own pure-Go `crypto/tls` | Yes — **but** gated by the `go` line in `go.mod`, not the installed toolchain ("go.mod trap"); silently stays classical on an old `go.mod` line |
| .NET 10+ | **platform-dependent**: Schannel (Windows) / OpenSSL (Linux) / Apple Security Framework (macOS) | Linux: yes by default (needs right OpenSSL). Windows: Schannel got GA PQC support July 2026 but **off by default**, needs explicit enable |

Unifying rule: it's never "does language X support PQC" — it's "does the
specific crypto engine underneath (an OpenSSL build, a bundled copy, or
a from-scratch implementation) support it yet."

**5. Why does .NET bind to the OS's native stack instead of bundling
OpenSSL/its own implementation, unlike Go/Java/Node?**
Deliberate design choice, not an accident: (a) OS-delivered security
patches reach every .NET app on a box via `yum update`/Windows Update
without an app redeploy; (b) FIPS 140 validation is inherited from the
OS vendor instead of Microsoft needing a second certification; (c) one
fewer crypto stack to maintain/audit. Historical evidence: early .NET
Core *did* bundle its own OpenSSL on macOS, but moved to Apple's native
Security Framework in .NET Core 2.0 once Apple stopped shipping OpenSSL
in the OS — the "use whatever the OS provides" policy was locked in from
that point on. Contrast: Go/Java are self-contained for "build once,
behaves identically everywhere"; Node bundles a fixed OpenSSL copy for
cross-platform consistency without writing its own crypto.

**6. Fivetran — do they support ML-KEM/PQC yet?**
Checked Fivetran's Security page, Trust Center, and encryption docs
directly: **no mention of ML-KEM, Kyber, or post-quantum anywhere** as
of this research. They only state data is "encrypted in transit and at
rest" without algorithm/key-exchange specifics. Conclusion: no public
evidence of PQC support yet — confirm directly with Fivetran rather than
assume, since it may be an undocumented roadmap item.

**7. RHEL-specific readiness (on-prem .NET app scenario)**

| RHEL version | ML-KEM status |
|---|---|
| RHEL 9, pre-9.8 | Not available |
| RHEL 9.8 | Backported (OpenSSL 3.5), off by default — needs `update-crypto-policies --set DEFAULT:PQ` |
| RHEL 10.0 / 10.1 | Available; 10.1 turns it on by default |
| RHEL 10.2 | OpenSSL 3.5, on by default, zero config |

Needs **.NET 10+** on top (added the ML-KEM-aware code path for the
Linux/OpenSSL binding). Check commands:
```bash
cat /etc/redhat-release
rpm -q openssl
update-crypto-policies --show
dotnet --version
openssl s_client -connect <host>:443 -tls1_3 -groups X25519MLKEM768 -trace | grep NamedGroup
```

**8. SMTP scenario (on-prem RHEL sender -> GCP-hosted receiving MTAs)**
Confirmed the right approach: both ends must be checked independently
(RHEL minor + crypto policy + runtime version on each side), since TLS
negotiation needs overlap on both sides — PQC on one end only silently
falls back to classical. Two added caveats:
- SMTP typically uses **STARTTLS (opportunistic)** — if negotiation
  fails, many MTAs silently fall back to **plaintext**, not a hard
  failure. Fix that first (enforce `smtp_tls_security_level = encrypt`
  or MTA-STS) — a plaintext fallback is worse than "just classical TLS"
  and would hide behind a PQC-only check.
- Email can **relay through multiple intermediate MTAs** — each hop is
  a separate TLS connection; PQC on hop 1 doesn't protect hop 2. Check
  every hop, not just the two assumed endpoints.

**9. Performance: does moving from RSA/ECDHE to hybrid ML-KEM slow
down the connection?**
Yes, measurably, but the overhead is small and shrinking fast as
OpenSSL/implementations mature:
- Handshake gets a few KB bigger — the ML-KEM-768 key share alone is
  ~1.1–1.2 KB, which we saw directly in this session (ServerHello length
  jumped from ~118 bytes classical to ~1206 bytes with ML-KEM768).
- Measured end-to-end latency overhead: roughly **1–7% median** total
  handshake/TTFB overhead depending on OpenSSL version (newer
  OpenSSL 3.5.0 builds measured at the low end, ~1.2–1.3%, versus
  ~6.5–7.5% on OpenSSL 3.4.1) — absolute overhead on the order of a
  couple of milliseconds.
- The overhead is almost entirely **extra bytes to transmit**, not
  extra CPU cost — ML-KEM's own math is cheap. Under packet loss,
  ML-KEM can even come out *faster* than classical X25519 in some
  measurements, because fewer total round trips are needed to recover
  from loss relative to the data sent.
- Conclusion: noticeable in a byte-for-byte trace (as seen in this
  demo), but not something end users would perceive in practice over a
  normal network.

## Overall conclusion

"TLS 1.3" alone is not a quantum-safe guarantee: RSA in TLS 1.3 only
authenticates the certificate, and the actual confidentiality comes from
an ECDHE key exchange that Shor's algorithm breaks just as completely as
RSA. The fix is swapping that key exchange for a lattice-based KEM
(ML-KEM, FIPS 203), ideally as a hybrid group (`X25519MLKEM768`) so the
connection stays safe even if a weakness is later found in either
component alone. Whether that fix is actually active on any given
connection is never a language-level question — it depends on the exact
version of the OS, crypto library, and runtime on **both** ends of the
connection, checked explicitly rather than assumed, and (for anything
beyond two direct endpoints, like SMTP relay chains) checked at every
hop.

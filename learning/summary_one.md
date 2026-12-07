# Session Log: RSA → Post-Quantum (ML-KEM) Migration — Full Q&A

Everything discussed in this session, in order: the POC built, every
question asked, the answer/clarification given, and diagrams at the
points where a picture explains it faster than text.

---

## 0. Goal and what was built

**Goal:** demonstrate why "we already use TLS 1.3" is not, by itself, a
quantum-safe answer, by actually harvesting ciphertext with a passive
attacker and then showing the minimal real change needed to migrate the
key exchange to post-quantum (ML-KEM).

**Built:** two git branches in this repo.

- `Main` — classical baseline: `openssl s_server`/`s_client` perform a
  real TLS 1.3 handshake with a self-signed RSA 2048 cert and classical
  ECDHE groups (`X25519:P-256:P-384`). `sniffer/sniffer.py` is a
  passive TCP relay with no private key sitting between client and
  server, forwarding bytes untouched and saving a copy of every byte to
  `harvested/`.
- `pqc-migration` — identical, except `-groups` becomes
  `X25519MLKEM768:SecP256r1MLKEM768:X25519:P-256` (hybrid ML-KEM-768
  first, classical as fallback). That line is the *entire* diff.

Tooling: OpenSSL 3.5+ (native FIPS 203 ML-KEM, no plugin needed).
Verified live with `-trace` that the real negotiated group is
`ecdh_x25519` on `Main` and `X25519MLKEM768` on `pqc-migration`.

```
  Client (App A)            Sniffer / Attacker              Server (App B)
                             (no private key)
       |                           |                               |
       |--- TLS 1.3 ClientHello -->|------- forwarded unchanged --->|
       |                           |                               |
       |<---------- forwarded unchanged ----| ServerHello + RSA Cert + key_share
       |                           |
       |                     [ saves every byte to harvested/*.bin ]
       |                           |
       |--- encrypted application payload -->|--- forwarded unchanged -->|
       |                           |
       |                     [ ciphertext captured - unreadable TODAY ]
       |                           |
       |                     ... stored for years ...
       |                           |
       |          future quantum computer breaks RSA signatures
       |          AND the ECDHE key exchange, via Shor's algorithm
       |                           |
       |    classical-only traffic  -> readable retroactively
       |    ML-KEM-protected traffic -> stays safe (no known quantum break)
```

```
  +-------------------------------------+    git checkout -b pqc-migration    +----------------------------------------------+
  |  Main branch                        |        (one line changed)          |  pqc-migration branch                         |
  |  RSA cert + ECDHE                    | ----------------------------------> |  same RSA cert, same app code                 |
  |  -groups X25519:P-256:P-384          |                                     |  -groups X25519MLKEM768:SecP256r1MLKEM768:... |
  +-------------------------------------+                                     +----------------------------------------------+
```

---

## Q1. How did you make the certificate, and why RSA 2048 and not higher?

**Answer:** Generated via `certs/make-certs.ps1`:
```
openssl req -x509 -newkey rsa:2048 -keyout server.key -out server.crt -days 365 -nodes -subj "/CN=localhost" ...
```
2048 is just the common real-world default. The demo's point holds at
*any* RSA key size, because Shor's algorithm breaks RSA by factoring the
modulus regardless of size — a bigger key raises the bar against
**classical** brute force, not quantum attacks. Bigger RSA is not a
quantum-safe upgrade path.

## Q2. Is OpenSSL just "a software that creates certificates"?

**Answer:** It's an open-source library *and* CLI toolkit implementing
TLS/SSL and most of the crypto underneath it (RSA, ECDSA, AES, SHA-2,
and as of 3.5, ML-KEM/ML-DSA). `openssl s_server`/`s_client` are a
complete minimal TLS client and server on their own — that's why the
whole demo was built directly on them instead of custom code.

## Q3. If client and server both want ML-KEM, how do they agree on it?

**Answer:** Automatically, via the TLS 1.3 handshake itself — no
out-of-band coordination needed. The `supported_groups`/`key_share`
extensions carry an ordered list of key-exchange groups the client is
willing to use; the server picks the first one it also supports.

```
Case A - server supports the client's top choice
--------------------------------------------------
  Client                                       Server
    |--- ClientHello                              |
    |    groups: X25519MLKEM768, X25519            |
    |    key_share sent for X25519MLKEM768 ------->|
    |                                              |
    |<---- ServerHello (chosen: X25519MLKEM768) ---|
    |                                              |
    done in 1 round trip


Case B - server only supports a lower-preference group
(this actually happened mid-session: a stale classical-only
 test server forced a PQC-offering client to downgrade)
--------------------------------------------------
  Client                                       Server
    |--- ClientHello                              |
    |    key_share only for X25519MLKEM768 ------->|
    |                                              |
    |<-- HelloRetryRequest ("use X25519 instead") -|
    |                                              |
    |--- ClientHello #2                            |
    |    key_share for X25519 -------------------->|
    |                                              |
    |<-------- ServerHello (chosen: X25519) -------|
    |                                              |
    costs 1 extra round trip - a silent downgrade
```
If there's no overlap at all, the handshake just fails. Practical
implication: **both sides' TLS libraries need ML-KEM support built in**
— you don't ask in advance, the negotiation does it per-connection, and
listing classical groups as fallback (not removing them) is what lets
you degrade gracefully instead of failing outright against an older peer.

## Q4. FastAPI backend — how do you specifically pin TLS 1.3, and where does RSA show up in Python code?

**Answer:** FastAPI route code never touches TLS — that happens at
whichever layer owns the raw socket (Uvicorn directly, or a reverse
proxy in front). Pinning the version:
```python
ssl_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ssl_ctx.minimum_version = ssl.TLSVersion.TLSv1_3
ssl_ctx.maximum_version = ssl.TLSVersion.TLSv1_3
ssl_ctx.load_cert_chain(certfile="certs/server.crt", keyfile="certs/server.key")
```
RSA never appears as crypto code you write — it's just the cert/key
*files* `load_cert_chain` points at. To verify enforcement in practice:
try `openssl s_client -connect host:port -tls1_2` — if pinning works,
that connection is rejected.

**Key finding from this session:** this sandbox's Python (3.12.10)
links OpenSSL **3.0.16**, which has **no ML-KEM support at all** — so a
Uvicorn-terminated FastAPI app here cannot do PQC key exchange no matter
what Python code you write. Fix: terminate TLS at a reverse proxy
(nginx/Caddy/HAProxy) built against OpenSSL 3.5+, and let FastAPI/Uvicorn
keep speaking plain HTTP behind it on the private network — the standard
production pattern anyway.

## Q5. Does Node.js/Java suffer the same limitation as Python? What about nginx, and its latest version?

**Answer — survey as of December 2026:**

```
Pattern A - defer to OpenSSL (PQC arrives when that OpenSSL build is upgraded)
  +----------------------------------------------------------------+
  | Python (CPython ssl)                                            |
  |   links system/bundled OpenSSL - gated: usually still 3.0.x      |
  +----------------------------------------------------------------+
  | nginx (any version)                                              |
  |   passthrough to linked OpenSSL - gated: needs 3.5+ at link time  |
  +----------------------------------------------------------------+
  | Node.js 22.20+ / 24.5+                                           |
  |   bundles its OWN OpenSSL 3.5.x - already upgraded, default ON   |
  +----------------------------------------------------------------+

Pattern B - own built-in TLS stack (PQC arrives on that runtime's own release schedule)
  +----------------------------------------------------------------+
  | Java JDK 27+ (JEP 527, Sept 2026)                                 |
  |   pure-Java JSSE, no OpenSSL - default ON, X25519MLKEM768 first   |
  +----------------------------------------------------------------+
  | Go 1.24+                                                          |
  |   pure-Go crypto/tls - default ON, but see the go.mod trap (Q7)   |
  +----------------------------------------------------------------+
```

- **Node.js**: fixed already. 22.20+/24.5+ bundle OpenSSL 3.5.x and
  negotiate `X25519MLKEM768` **by default, zero config**. Only old
  Node 20 (OpenSSL 3.0.17) lacks it.
- **Java**: fixed as of **JDK 27** (GA Sept 15, 2026) via **JEP 527** —
  hybrid PQC key exchange native in the JVM's own TLS stack
  (`javax.net.ssl`), `X25519MLKEM768` first in the default group list,
  zero code change for existing `javax.net.ssl` users. (JDK 24 added the
  raw ML-KEM *algorithm*, JEP 496 — JDK 27 is what wired it into TLS.)
- **nginx**: doesn't implement crypto itself — pure passthrough to
  whatever OpenSSL it's compiled against. Per nginx's own blog: support
  is automatic "when it uses OpenSSL 3.5 or later," no nginx version
  requirement. Latest nginx as of Dec 2026 is **1.31.10** (23 Nov 2026).
- **Python**: same rule as nginx (just an OpenSSL wrapper) — **Python
  3.15** built against OpenSSL 3.5+ gets it automatically too. The
  catch is practical, not architectural: most real installs (incl. this
  sandbox) are still linked to an older bundled OpenSSL.

**Unifying rule:** it's never "does language X support ML-KEM" — it's
"does the specific crypto engine underneath (an OpenSSL build, a bundled
copy, or a from-scratch implementation) support it yet."

## Q6. Across different backend frameworks, is there one single component that actually does the HTTPS handshake?

**Answer:** Yes conceptually — it's never the web framework. Frameworks
(FastAPI, Gin, Express, Spring Boot) only route requests; one specific
library underneath always owns the handshake, and *which* library
depends on the language, not the framework.

```
Python:   FastAPI / Flask / Django  -->  CPython ssl module  -->  Linked OpenSSL

Node.js:  Express / Fastify / NestJS -->  Node tls/https module  -->  OpenSSL bundled INSIDE the node binary

Java:     Spring Boot / Micronaut  -->  javax.net.ssl (JSSE)  -->  JVM's own pure-Java TLS implementation

Go:       Gin / Echo / net/http  -->  crypto/tls (stdlib)  -->  Go's own pure-Go TLS implementation

.NET:     ASP.NET Core  -->  SslStream  -+-- Windows --> Schannel (OS native)
                                         +-- Linux   --> System OpenSSL
                                         +-- macOS   --> Apple Security Framework
```
Two architectural camps only: **defer to OpenSSL** (Python, Node,
nginx, Apache, HAProxy) or **own built-in stack, no OpenSSL at all**
(Java, Go). No framework in either camp touches crypto itself.

## Q7. Go backend specifics — OpenSSL or its own? Any PQC release gotchas?

**Answer:** Go's `crypto/tls` is pure Go, no OpenSSL dependency.
`X25519MLKEM768` landed in **Go 1.24** (Feb 2025), on by default —
**but** there's a real trap: Go ties this default to the `go` line in
`go.mod`, **not** the installed compiler version.

```
Project has "go 1.23" in go.mod
        |
        | install Go 1.27 toolchain
        v
Does PQC turn on automatically?
        |
        +--> NO (silent, no warning) --> still negotiates plain X25519 forever

Fix option 1: bump go.mod to "go 1.24+"              --> X25519MLKEM768 sent by default
Fix option 2: add 'godebug tlsmlkem=1' to go.mod
              (without touching the go line)          --> X25519MLKEM768 sent by default
```
Also silently disabled if code sets `Config.CurvePreferences` explicitly
without including the hybrid group, or pins `MaxVersion:
tls.VersionTLS12` (hybrids only exist in TLS 1.3).

## Q8. What about .NET — OpenSSL or its own wrapper? Any recent PQC release?

**Answer:** Neither, uniformly — **.NET is platform-dependent**, unlike
Go/Java (always self-contained) or Node (always its own bundled
OpenSSL copy):

| Platform | TLS backend |
|---|---|
| Windows | Schannel (Windows's own native TLS stack) |
| Linux | system OpenSSL |
| macOS | Apple's native Security Framework |

**Recent PQC releases (confirmed):**
- **.NET 10** added ML-KEM APIs (`System.Security.Cryptography.MLKem.IsSupported`)
  and negotiates `X25519MLKEM768` **by default on Linux** (via OpenSSL 3.5).
- **Windows Schannel** got hybrid ML-KEM support **GA July 14, 2026**
  (`X25519_MLKEM768`, etc.) — but it ships **off by default** on
  Windows, unlike Linux, and needs an explicit enable.

## Q9. Why does .NET bind to the OS instead of bundling OpenSSL/its own crypto like the others?

**Answer:** Deliberate design choice, with real history behind it:

1. **OS-delivered patching** — a Red Hat `yum update` for an OpenSSL CVE
   fixes every .NET app on that box instantly, no app redeploy. Go/Java
   can't do this — their TLS stack is compiled *into* the binary/JVM.
2. **FIPS 140 compliance inherited from the OS vendor** — Microsoft
   avoids a second, separate FIPS certification effort for its own crypto.
3. **One fewer crypto stack to maintain and audit.**

**Historical proof this is policy, not accident:** early .NET Core *did*
bundle its own OpenSSL on macOS (same model as Node). Apple then
stopped shipping OpenSSL in the OS at all, breaking that dependency.
Microsoft's .NET Core 2.0 fix was to switch to Apple's native Security
Framework — not to bundle a copy like Node does — locking in the
"use whatever the OS provides" policy from that point on.

**Contrast:** Go/Java chose self-contained for "build once, behaves
identically everywhere." Node bundles a *fixed* OpenSSL copy for
cross-platform consistency without writing its own crypto. .NET chose
neither — consistent behavior isn't the goal, consistent patch/compliance
posture with whatever OS you're on is.

## Q10. Fivetran — do they support ML-KEM yet? (asked for a sourced answer)

**Answer:** Checked Fivetran's own Security page, Trust Center, and
encryption documentation directly — **no mention of ML-KEM, Kyber, or
post-quantum cryptography anywhere.** They only state data is
"encrypted in transit and at rest" without algorithm or key-exchange
specifics. **Conclusion: no public evidence of PQC support as of this
research** — confirm directly with Fivetran's account team rather than
assume either way, since it may be an undocumented roadmap item.

## Q11. On-prem .NET app on Red Hat — does that detail help determine readiness?

**Answer:** Yes — it's the deciding factor, independent of .NET version:

```
                              Check readiness
                                    |
                              RHEL version?
      +----------------+----------------+------------------+
      |                |                |                  |
  9, pre-9.8          9.8          10.0 / 10.1           10.2+
      |                |                |                  |
 No ML-KEM at    DEFAULT:PQ       Available;          OpenSSL 3.5,
 all             policy set?      10.1 default ON     ON by default,
                   |    |                               zero config
                  No   Yes
                   |    |
            Backported  ML-KEM
            but OFF     available
                   \    /
                    \  /
               .NET >= 10 ?
                 /      \
               No        Yes
                |          |
        Upgrade .NET   Ready - verify live,
            first       don't assume
```
Verification commands:
```bash
cat /etc/redhat-release
rpm -q openssl
update-crypto-policies --show
dotnet --version
openssl s_client -connect <host>:443 -tls1_3 -groups X25519MLKEM768 -trace | grep NamedGroup
```

## Q12. SMTP scenario — on-prem RHEL sender talking to GCP-hosted receiving MTAs. Is "check both ends" the right plan?

**Answer:** Yes, confirmed correct — TLS negotiation needs overlap on
**both** sides; PQC on one end only silently falls back to classical.
Two things the plan needs to add on top of "check both ends":

```
 On-prem RHEL sending MTA              Intermediate relay           GCP-hosted receiving MTA
 (check RHEL ver +                     (if the path has one)        (check its OS + crypto
  crypto policy + runtime)                                           policy + software)
         |                                     |                              |
         |--- TLS hop 1 (STARTTLS, opportunistic!) ------------------------->|
         |                                     |                              |
         |                                     |--- TLS hop 2 (separate connection,
         |                                     |     separate PQC check needed) ------>|
         |                                                                             |
         '--------------------- direct path, if no relay in between -------------------'
```
1. **SMTP typically uses STARTTLS (opportunistic)** — if PQC (or even
   plain TLS) negotiation fails, many MTAs silently fall back to
   **plaintext**, not a hard error. Enforce `smtp_tls_security_level =
   encrypt` or MTA-STS first — a plaintext fallback is strictly worse
   than "just classical TLS," and would hide behind a PQC-only check.
2. **Each relay hop is a separate TLS connection** — PQC on hop 1 does
   not protect hop 2. Check every hop in the actual delivery path, not
   just the two endpoints assumed.

## Q13. Does migrating from RSA/ECDHE to hybrid ML-KEM make the connection noticeably slower?

**Answer:** Measurably, but small, and shrinking as implementations
mature:

- Handshake size grows — the ML-KEM-768 key share alone is ~1.1–1.2 KB,
  seen directly in this session (ServerHello jumped from ~118 bytes
  classical to ~1206 bytes with ML-KEM768).
- Measured end-to-end overhead: roughly **1–7% median** total
  handshake/TTFB time depending on OpenSSL version — newer OpenSSL 3.5.0
  builds measured at the low end (~1.2–1.3%), vs ~6.5–7.5% on 3.4.1.
  Absolute cost: a couple of milliseconds.
- Overhead is almost entirely **extra bytes to transmit**, not extra
  CPU — ML-KEM's own math is cheap. Under packet loss, ML-KEM can even
  come out *faster* than classical X25519 in some measurements.
- **Conclusion: visible in a byte-level trace (as in this demo), not
  something end users would perceive on a normal network.**

---

## Overall conclusion

"TLS 1.3" alone is not a quantum-safe guarantee: RSA in TLS 1.3 only
authenticates the certificate; the actual confidentiality comes from an
ECDHE key exchange that Shor's algorithm breaks just as completely as
RSA. The fix is swapping that key exchange for a lattice-based KEM
(ML-KEM, FIPS 203), ideally as a hybrid group (`X25519MLKEM768`) so the
connection stays safe even if a weakness is later found in either
component alone.

Whether that fix is actually active on any given connection is never a
language-level question — it depends on the exact version of the OS,
crypto library, and runtime on **both** ends of the connection, checked
explicitly rather than assumed, and — for anything beyond two direct
endpoints, like an SMTP relay chain — checked at **every hop**.

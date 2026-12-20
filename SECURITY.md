# Security Policy

## Security Model & Trust Boundaries

NDBus is built for **direct point-to-point Thunderbolt Bridge** connections between two personal Macs that you control. Please understand the following deliberate design trade-offs before deploying it:

1. **Thunderbolt Bridge Network Isolation**
   - By default, NDBus binds its UDP discovery socket (`IP_BOUND_IF`), TCP control listener (`47810`), and UDP PCM receivers (`47811–47812`) to the active Thunderbolt Bridge interface (`bridge0` / `bridge*`) and only accepts peers within that bridge's IPv4 subnet (plus loopback).
   - Devices on Wi-Fi or your general LAN are rejected unless you explicitly enter a **Manual Peer IP** in Advanced settings.
2. **Unencrypted Local Transport**
   - To achieve sub-millisecond latency and minimal CPU usage on a direct cable, control JSON (`TCP 47810`) and raw PCM frames (`UDP 47811–47812`) are **not encrypted or authenticated with passwords/TLS**.
   - **Do not** route or forward NDBus ports over untrusted LANs, public Wi-Fi, or the internet.
3. **Virtual Microphone Shared Memory (`/ndbus.mic.v1`)**
   - Because `NDBus.app` runs under the logged-in user while `NDBusMic.driver` executes inside CoreAudio's driver host under `_coreaudiod`, the POSIX shared memory ring buffer is created with permissions `0666`.
   - **Memory safety**: The HAL driver validates and caches `channels` and `capacityFrames` once at map time and bounds all ring deltas, preventing header tampering from crashing `coreaudiod` or causing out-of-bounds memory access.
   - **Local confidentiality**: Other local processes on the Remote Mac can read or write the shared memory region while microphone streaming is active. Only use NDBus on trusted personal Macs, or turn off microphone sharing when not needed.

## Reporting a Vulnerability

If you discover a security vulnerability (such as a crash in `NDBusMic.driver`, privilege escalation in installation scripts, or bypass of the bridge subnet trust check):

1. **Do not** open a public issue with exploit details.
2. Use GitHub's **Private Vulnerability Reporting** ("Report a vulnerability" under the repository's **Security** tab), or contact the maintainer privately.
3. Include macOS version, architecture (`arm64` / `x86_64`), reproduction steps, and any relevant crash logs.

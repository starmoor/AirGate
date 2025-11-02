# AirGate Architecture

AirGate is a modular mobile network gateway subsystem. It decouples the platform-neutral control plane and IPC protocol from the OS-specific networking driver so that external tools (such as Axon), CLIs, settings panels, and future Android ports share one contract.

## File Map

| Path | Role | Scope |
|---|---|---|
| `docs/PROTOCOL.md` | Unix socket JSON-RPC 2.0 specification, config schema, error codes | Platform-neutral |
| `docs/IOS_DRIVER.md` | iOS driver internals (`wifid`, `misd`, `pf`, `bridge100`, USB) | iOS-specific |
| `src/shared/AGPaths.h` | Roothide/rootless path resolution (`jbroot` wrapper) | Shared |
| `src/shared/AGConfig.h,.m` | Atomic JSON config read/write, schema defaults, validation | Shared |
| `src/shared/AGLog.h,.m` | Lightweight rolling file + os_log logger | Shared |
| `src/hooks/wifi/WiFiHook.x` | Thin `wifid` hook: suppress SoftAP/MIS STA disassociation (`0x3ef`) | iOS hook |
| `src/hooks/mis/MISHook.x` | Thin `misd` hook: uplink override, offline-cellular bypass, max-hosts | iOS hook |
| `src/daemon/main.m` | `airgated` entry point, signal handling, dispatch runloop | Daemon |
| `src/daemon/AGRpcServer.h,.m` | Unix domain socket JSON-RPC 2.0 server | Daemon |
| `src/daemon/AGNetworkMonitor.h,.m` | Interface inventory (`wifi`, `cellular`, `vpn`, `usb`, `bridge`) & events | Daemon |
| `src/daemon/AGPfEngine.h,.m` | Kernel PF anchor management (block, redirect, DNS) | Daemon (M2) |
| `src/daemon/AGTelemetry.h,.m` | Opt-in ARP/DHCP client inventory & throughput counters | Daemon (M2) |
| `src/daemon/AGCapture.h,.m` | Opt-in on-demand BPF/pcap stream capture | Daemon (M2) |
| `src/cli/main.m` | `airgatectl` CLI (human-readable & `--json`) | CLI |
| `src/prefs/` | `AirGatePrefs` Settings bundle (standalone basic controls) | UI (M2) |
| `src/app/` | Optional standalone `AirGate.app` dashboard | UI (M3) |

## Layer Boundaries

1. **System Hooks (`AirGateWiFi`, `AirGateMIS`)**: Must stay thin and deterministic. Never perform blocking I/O, network probing, or heavy allocations inside `wifid` or `misd`. Read-only access to the shared JSON config file.
2. **Core Daemon (`airgated`)**: Runs as an isolated root LaunchDaemon. Owns state coordination, interface enumeration, PF anchor mutations, optional telemetry, and optional packet capture. Exposes a single Unix socket (`/var/run/airgate.sock` under jbroot on roothide).
3. **Clients (`airgatectl`, `AirGatePrefs`, `AirGate.app`, Axon)**: Stateless RPC clients. No direct manipulation of `/dev/pf`, `misd`, or `wifid`.

## Resource & Power Constraints

- **Idle = Zero Polling**: When the hotspot bridge is inactive, `airgated` performs no periodic timers.
- **Kernel Data Plane**: All packet forwarding and NAT run in XNU (`pf` + `bridge100`), never copied through userspace.
- **Opt-In Heavy Modules**: Telemetry (`telemetry.enabled`), Failover (`failover.enabled`), Traffic Redirect (`redirect.enabled`), and Packet Capture (`capture.enabled`) default to `false`.
- **Android Porting Boundary**: An Android port implements the `docs/PROTOCOL.md` contract over `SoftApManager`, `ip rule`/`ip route`, and `nftables`/`iptables`, reusing the exact same CLI semantics and Axon integration.

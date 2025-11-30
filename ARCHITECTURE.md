# AirGate Architecture

AirGate is a modular mobile network gateway subsystem. It decouples the platform-neutral control plane and IPC protocol from the OS-specific networking driver so that external tools (such as Axon), CLIs, settings panels, and future Android ports share one contract.

## File Map

| Path | Role | Scope |
|---|---|---|
| `docs/PROTOCOL.md` | Unix socket JSON-RPC 2.0 specification, config schema, error codes | Platform-neutral |
| `docs/IOS_DRIVER.md` | iOS driver internals & **Hook / Conflict Audit inventory** (`wifid`, `misd`, `pf`, `Netrb`, `MobileWiFi`) | iOS-specific |
| `src/shared/AGPaths.h` | Roothide/rootless path resolution (`jbroot` wrapper) | Shared |
| `src/shared/AGConfig.h,.m` | Atomic JSON config read/write, schema defaults, interface inventory, uplink resolver | Shared |
| `src/shared/AGLog.h,.m` | Lightweight rolling file logger (256 KB cap) | Shared |
| `src/shared/AGIPv4Classifier.h,.m` | Offline bitwise IPv4 classifier (`Fake-IP`, `CGNAT`, `Link-Local`, `Public`) & country flag badges | Shared |
| `src/shared/AGRpcClient.h,.m` | Shared Unix socket JSON-RPC 2.0 client & byte formatter | Shared |
| `src/hooks/wifi/WiFiHook.x` | Thin `wifid` hook: suppress SoftAP/MIS STA disassociation (`0x3ef`) and concurrency primary-rank demotion (`__WiFiDeviceManagerSetInterfaceRank`) | iOS hook |
| `src/hooks/mis/MISHook.x` | Thin `misd` hook: uplink override, offline-cellular & AirplaneMode bypass (`SCPreferencesGetValue` + CT status/callback), max-hosts | iOS hook |
| `src/daemon/main.m` | `airgated` entry point, signal handling, module lifecycle | Daemon |
| `src/daemon/AGRpcServer.h,.m` | Concurrent Unix socket JSON-RPC 2.0 server, NDJSON framing, event pub/sub, handler dispatch table, `rpc.methods` introspection, typed param helpers | Daemon |
| `src/daemon/AGRpcHandlers+System.m` | RPC handlers for `system.*`, `rpc.methods`, `config.*`, `gateway.*`, `hotspot.*`, `failover.*`, `power.*`, `wifi.keepalive.*`, `events.subscribe`, runtime config apply | Daemon |
| `src/daemon/AGRpcHandlers+Network.m` | RPC handlers for `network.*`, `bridge.*`, `route.static.*`, `arp.static.*`, `interface.*`, `dhcp.*`, `wifi.*`, `cellular.radio`, `lan.*` | Daemon |
| `src/daemon/AGRpcHandlers+Services.m` | RPC handlers for `pf.*`, `clients.*`, `telemetry.*`, `redirect.*`, `dns_override.*`, `forward.*`, `capture.*`, `dns_snoop.*`, `tls_snoop.*`, `mdns.*`, `subnet_router.*`, `natpmp.*`, `upnp.*`, `usb_wan.*`, `local_dns.*`, `ipv6_gateway.*` | Daemon |
| `src/daemon/AGNetworkMonitor.h,.m` | Bridge ARP clients, gateway status, `IP_BOUND_IF` probe, MTU ioctl | Daemon |
| `src/daemon/AGNetTools.h,.m` | Classic net tools: IPv4 routes, `route get`, DNS show/flush, link up/down, ARP neighbors, multi-uplink probe | Daemon |
| `src/daemon/AGNetConfigManager.h,.m` | Facade for persistent network config + interface MAC override (`SIOCSIFLLADDR`) | Daemon |
| `src/daemon/AGRouteArpManager.h,.m` | Persistent static IPv4 routes (`PF_ROUTE`) & static ARP bindings with canonical dirty tracking | Daemon |
| `src/daemon/AGDhcpConfigManager.h,.m` | DHCP client control (`SystemConfiguration` + `SIOCAIFADDR` fallback) & hotspot static DHCP leases (`bootpd`) | Daemon |
| `src/daemon/AGHotspotController.h,.m` | Personal Hotspot toggle (`Netrb` + `MobileWiFi`) and idle auto-off watcher | Daemon |
| `src/daemon/AGRouteCompat.h` | XNU routing & BPF ABI definitions + shared `ROUNDUP` macro for iOS SDK | Daemon |
| `src/daemon/AGPfEngine.h,.m` | Thread-safe `PacketFilter.framework` PF anchors (client block, MITM `rdr`, DNS hijack, static & NAT-PMP/UPnP port forwarding, VPN inbound subnet router pass + masquerade) | Daemon |
| `src/daemon/AGPfStateInspector.h,.m` | On-demand `/dev/pf` `DIOCGETSTATES` active state table snapshot & filtering | Daemon |
| `src/daemon/AGTelemetry.h,.m` | DHCP lease parser, OUI vendor lookup, client aliases, opt-in bridge & per-client BPF telemetry | Daemon |
| `src/daemon/AGCapture.h,.m` | Opt-in on-demand `/dev/bpf*` pcap file capture and zero-disk live pcap streaming (`capture.stream`) | Daemon |
| `src/daemon/AGFailoverWatcher.h,.m` | Opt-in uplink health watcher with debounced fallback to backup interface | Daemon |
| `src/daemon/AGDnsSnooper.h,.m` | Opt-in lightweight BPF UDP/53 DNS query snooper (200-entry ring buffer, auto-timeout) | Daemon |
| `src/daemon/AGTlsSnooper.h,.m` | Opt-in BPF TLS ClientHello SNI snooper (IPv4/IPv6, Ethernet/utun, 200-entry ring buffer, auto-timeout) | Daemon |
| `src/daemon/AGMdnsReflector.h,.m` | Opt-in UDP `224.0.0.251:5353` mDNS/Bonjour reflector between `bridge100` and multicast-capable uplink (`en0`/USB) with loop prevention | Daemon |
| `src/daemon/AGBonjourBrowser.h,.m` | On-demand DNS-SD / mDNS LAN service scanner (`_airplay._tcp`, `_hap._tcp`, `_matter._tcp`, `_smb._tcp`, `_ssh._tcp`, etc.) with zero idle overhead | Daemon |
| `src/daemon/AGLocalDnsServer.h,.m` | Opt-in local LAN DNS resolver (`.lan` static hosts + auto-registered static DHCP leases + upstream forwarding, wired via PF `rdr` on `bridge100:53`) | Daemon |
| `src/daemon/AGIpv6Gateway.h,.m` | Opt-in IPv6 gateway passthrough (upstream `/64` prefix SLAAC Router Advertisements on `bridge100`, NDP proxy, `net.inet6.ip6.forwarding` lifecycle) | Daemon |
| `src/daemon/AGLanScanner.h,.m` | On-demand LAN alive host scanner (ICMP sweep + kernel ARP harvest, capped at `/24`) and parallel non-blocking TCP port scanner (24 common or custom ranges) | Daemon |
| `src/daemon/AGUpnpIgdServer.h,.m` | Opt-in UPnP IGD v1 server (SSDP UDP `239.255.255.250:1900` + concurrent HTTP/SOAP `WANIPConnection:1`) sharing `AGPfEngine` dynamic port forwards alongside NAT-PMP/PCP | Daemon |
| `src/daemon/AGUpnpXml.h,.m` | UPnP IGD XML/SOAP builders, strict XML tag parser, and HTTP framing helpers | Daemon |
| `src/daemon/AGWifiKeepAlive.h,.m` | Opt-in lock-screen Wi-Fi keep-alive (`off` / `hotspot` / `always`) using IOKit sleep assertions + `MobileWiFi` background/WoW client; auto-suspends on PowerGuard | Daemon |
| `src/daemon/AGPowerGuard.h,.m` | Event-driven battery & iOS Low Power Mode guard (`IOKit` + Darwin notify); defaults to `system` (follow system) | Daemon |
| `src/daemon/AGGatewayTuning.h,.m` | XNU kernel TCP/IP & bridge sysctl tuning (TTL, bridge MSS, ECN, TFO, buffers) + stack telemetry & default restore | Daemon |
| `src/daemon/AGBridgeManager.h,.m` | `bridge100` L2 MAC learning table, IPv6 NDP neighbors, and USB L2 bridge member attach/detach | Daemon |
| `src/daemon/AGWiFiRadio.h,.m` | On-demand `CoreWiFi` RF telemetry (RSSI/Noise/SNR/CCA/per-antenna/PHY/MCS/MIMO/AWDL) & nearby AP/channel scan | Daemon |
| `src/daemon/AGCellularRadio.h,.m` | On-demand `CoreTelephony` 5G/LTE RF telemetry (Dual-SIM, RAT, RSRP/SNR, Band/EARFCN/BW/PCI/TAC/CellID, IMS VoLTE) | Daemon |
| `src/daemon/AGEgressInspector.h,.m` | On-demand interface-bound (`IP_BOUND_IF`) WAN egress inspector (public IP, ISP/ASN, Geo, RFC 5389 STUN Cone vs Symmetric NAT, direct DNS bypassing VPN Fake-IP) | Daemon |
| `src/daemon/AGDiagnostics.h,.m` | Interface-bound ICMP Ping (RTT/jitter/loss), TTL-incrementing Traceroute, and Wake-on-LAN UDP magic packet | Daemon |
| `src/daemon/AGNatPmpServer.h,.m` | Opt-in RFC 6886 (NAT-PMP v0) & RFC 6887 (PCP v2 MAP) UDP :5351 automatic port-mapping server backed by `AGPfEngine` dynamic rules | Daemon |
| `src/daemon/AGUsbWanWatcher.h,.m` | Opt-in event-driven (`SCDynamicStore`) USB Ethernet WAN takeover watcher (NAT or L2 bridge portable router mode, auto-restore on unplug) | Daemon |
| `src/daemon/AGTopologyBuilder.h,.m` | On-demand smart network topology snapshot & anomaly synthesizer (`network.topology` RPC) | Daemon |
| `src/cli/main.m` | `airgatectl` entry point, global flags (`--json`, `--brief`, `--help`), standardized exit codes (`0`/`1`/`2`/`3`), `watch` & `capture stream` | CLI |
| `src/cli/AGCliCommands.h,.m` | Strict CLI subcommand parser (`iproute2`-style + `topology` + `methods` + `reset`) | CLI |
| `src/cli/AGCliFormatters.h,.m` | Human-readable & JSON output formatters for `airgatectl` | CLI |
| `src/prefs/AGPrefsController.m` | `AirGatePrefs` Settings bundle (standalone basic controls + reset, zh/en) | UI |
| `src/app/main.m` | 4-tab `UITabBarController` shell (`Gateway`, `Network`, `Inspect`, `Tools`) with foreground/background telemetry lifecycle | UI |
| `src/app/AGAppTheme.h,.m` | Apple Pro design system (`AGCardView`, `AGCapsuleToggle`, `AGMetricTile`, `AGProRow`, `AGPillLabel`, hierarchical SF Symbols, glass toast) | UI |
| `src/app/AGVisualWidgets.h,.m` | Live throughput sparkline area graph (`AGSparklineView`) and horizontal RF/RTT/CCA meter bar (`AGSignalBarView`) | UI |
| `src/app/AGAppDataStore.h,.m` | Centralized foreground state store & notification bus (zero background polling) | UI |
| `src/app/AGFlowPipelineView.h,.m` | Compact 3-node route strip embedded in Gateway hero card | UI |
| `src/app/AGTopologyCanvasView.h,.m` | Interactive spatial dot-grid topology canvas (WAN -> Uplink/Failover -> Core + Side Branches -> Client fan-out tree) with animated bezier fiber links | UI |
| `src/app/AGGatewayViewController.h,.m` | Tab 1: Gateway command center (Control-Center capsules, live route strip, sparkline waveform, active uplink card, 2x2 module grid, clients) | UI |
| `src/app/AGTopologyModalController.h,.m` | Full-screen pan/zoom topology workbench with floating glass Bottom Node Inspector & direct node actions | UI |
| `src/app/AGUplinkPickerController.h,.m` | Dedicated uplink route picker sheet with smart strategies, live interface pinning, inline multi-uplink RTT test, and failover controls | UI |
| `src/app/AGNetworkViewController.h,.m` | Tab 2: Segmented `[Clients | Interfaces]` hub with device action sheet and grouped interface buckets | UI |
| `src/app/AGInterfaceDetailController.h,.m` | Deep interface inspector (quick actions, `en0` Wi-Fi RF, `pdp_ip*` 5G/LTE RF, `bridge100` L2 MAC/NDP, MTU/MAC/DHCP controls) | UI |
| `src/app/AGInspectViewController.h,.m` | Tab 3: Traffic & capture studio (PCAP, DNS/TLS SNI snooping + live log streams, MITM redirect, DNS override, DNAT, PCAP files) | UI |
| `src/app/AGToolsViewController.h,.m` | Tab 4: Network toolkit (WAN egress/NAT, multi-uplink probe, Ping, Traceroute, LAN/port scanner, Bonjour, WoL, kernel/static tables, reset) | UI |
| `src/app/AGHotspotSettingsController.h,.m` | Hotspot radio & security, concurrency/failover toggles, mDNS reflector, and PowerGuard settings | UI |
| `src/app/AGServicesController.h,.m` | Extended gateway services (NAT-PMP, UPnP, VPN subnet router, USB WAN, `.lan` DNS, IPv6 gateway, lock-screen keep-alive) & XNU sysctl tuning | UI |
| `src/app/AGAuxControllers.h,.m` | Kernel PF active NAT sessions table (`AGSessionsController`) and nearby Wi-Fi AP/channel radar (`AGWiFiRadarController`) | UI |
| `src/app/AGAdapterHelper.h,.m` | Adapter naming, purpose descriptions, primary/system/idle grouping, and RPC error helpers | UI |

## Layer Boundaries

1. **System Hooks (`AirGateWiFi`, `AirGateMIS`)**: Must stay thin and deterministic. Never perform blocking I/O, network probing, or heavy allocations inside `wifid` or `misd`. Read-only access to the shared JSON config file.
2. **Core Daemon (`airgated`)**: Runs as an isolated root LaunchDaemon. Owns state coordination, interface enumeration, PF anchor mutations, optional telemetry, and optional packet capture. Exposes a single Unix socket (`/var/run/airgate.sock` under jbroot on roothide).
3. **Clients (`airgatectl`, `AirGatePrefs`, `AirGate.app`, Axon)**: Stateless RPC clients. No direct manipulation of `/dev/pf`, `misd`, or `wifid`.

## Resource & Power Constraints (Low-Energy Invariants)

- **Idle = Zero Periodic Timers**: When `enabled == false` or `bridge100` is inactive, `airgated` MUST run **zero** periodic timers. Any timer gated on hotspot activity MUST be started/stopped via event-driven `com.apple.system.config.network_change` (or lease count > 0) rather than polling `if_nametoindex("bridge100")` in the background.
- **Timer Leeway & Callback Discipline**: Active periodic timers MUST set a meaningful `leeway` (typically 10%–20% of interval) for XNU wakeup coalescing, and MUST NOT perform disk writes, `IOKit` polling, or network probes when idle.
- **Wakeup Source Registration**: Every new periodic timer, Darwin notification, or `SCDynamicStore`/XPC observer MUST be recorded in the **Background Timers & Wakeup Sources Inventory** in `docs/IOS_DRIVER.md`.
- **Kernel Data Plane**: All packet forwarding and NAT run in XNU (`pf` + `bridge100`), never copied through userspace.
- **Opt-In Heavy Modules**: Telemetry (`telemetry.enabled`), Failover (`failover.enabled`), Traffic Redirect (`redirect.enabled`), Packet Capture (`capture.enabled`), and Lock-Screen Wi-Fi Keep-Alive (`wifi_keepalive.mode = "off"`) default to off.
- **Android Porting Boundary**: An Android port implements the `docs/PROTOCOL.md` contract over `SoftApManager`, `ip rule`/`ip route`, and `nftables`/`iptables`, reusing the exact same CLI semantics and Axon integration.

## Master Switch (`enabled`) Invariants — Required for All New Features

Every new hook, daemon module, or system mutator MUST satisfy these invariants at design time:

1. **Silent Hook Passthrough**: When `enabled == false`, all `wifid` / `misd` hooks MUST pass straight through to `%orig`, reset any in-memory override state machines (e.g., offline-cellular synthetic state), and emit zero log writes.
2. **Lazy Background Listeners (Zero Wakeups When Disabled)**: Timers, sockets, Darwin notifications (`notify_register_dispatch`), and private-framework/XPC observers (`CARSessionStatus`, `SCDynamicStore`, etc.) MUST only be registered when both `enabled == true` and the specific sub-feature is active, and MUST be torn down immediately when disabled.
3. **Dirty-Tracked Rollback Only**: Any module mutating OS state (`sysctl`, PF anchors, static routes/ARP, MAC overrides, SoftAP band, `dhcpd_leases`, IPv6 forwarding) MUST track what AirGate itself changed and restore only those AirGate-owned mutations on disable. Disabled cold starts and config refreshes MUST NOT overwrite existing OS settings (which may be managed by iOS Settings or external orchestrators like Axon).
4. **RPC Primitive Boundary**: `enabled` governs AirGate's autonomous gateway management and system hooks—NOT standalone on-demand RPC primitives (capture, DNS/TLS snooping, diagnostics, interface tools, static route/ARP calls) so orchestrators like Axon can compose low-level primitives without enabling hotspot hijacking. User-facing guardrails belong in `AirGate.app` UI.

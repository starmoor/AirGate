# iOS Platform Driver Internals

Verified on iPhone 15 Pro, iOS 17.2, roothide Dopamine 3 (`arm64e`).

## 0. Hook & System Touchpoint Inventory (Conflict Audit)

Single source of truth for every process AirGate injects into and every kernel/system resource it modifies. Use this table to audit compatibility with other tweaks (e.g. TetherMe, network/VPN tweaks, Control Center tweaks).

### Injected Processes & Hooked Symbols

| Dylib | Filter Target | Symbol / Selector | Hook Type | Condition & Behavior | Conflict Surface |
|---|---|---|---|---|---|
| `AirGateWiFi.dylib` (`AirGateWiFi.plist`) | `wifid` | `WiFiDeviceManagerDisassociate(mgr, dev, reason)` (dynamic xref lookup) | `MSHookFunction` | Only suppresses when `enabled && hotspot.keep_wifi_connected && reason == 0x3ef` (`1007`). All other disconnect reasons pass straight through to `%orig`. | Other tweaks hooking `WiFiDeviceManagerDisassociate` or `wifid` SoftAP teardown. |
| `AirGateWiFi.dylib` (`AirGateWiFi.plist`) | `wifid` | `__WiFiDeviceManagerSetInterfaceRank(mgr, network, override, rank)` (dynamic xref lookup) | `MSHookFunction` | Only overrides `rank` from `3` (`Never`) to `0` (`Default`) when `enabled && hotspot.keep_wifi_connected && override == 1` and caller matches `" Concurrency"` call site (or active SoftAP), keeping `en0` primary during Personal Hotspot. | Tweaks modifying `wifid` primary interface rank or STA+SoftAP concurrency policy. |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `SCPreferencesGetValue(prefs, key)` | `MSHookFunction` | Only returns `kCFBooleanFalse` for `key == "AirplaneMode"` when `enabled && uplink.allow_offline_cellular` and ABI check passed. All other keys pass through to `%orig`. | Other tweaks hooking `SCPreferencesGetValue` inside `misd`. |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `-[CoreTelephonyClient initWithQueue:]` | ObjC `%hook` | Read-only capture of `misd`'s CT dispatch queue (`gMisQueue`) so synthetic offline-cellular callbacks execute on `misd`'s queue. `%orig` unmodified. | None (read-only observer). |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `-[misCTClientSharedInstance registerCellularDataStatusNotification:callback:callbackArg:]` | ObjC `%hook` | Captures `misd`'s event callback pointer/arg on enable and resets offline-cellular synthetic state on disable. `%orig` unmodified. | None (read-only observer). |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `-[misCTClientSharedInstance getTetheringInterfaceName:]` | ObjC `%hook` | When `enabled` and resolved uplink interface exists, overwrites output `ifname` (e.g. `en0`, `utun13`, `en2`) and returns `0`. Otherwise passes through `%orig`. | Other tethering uplink overrides (e.g. TetherMe) targeting `misd`. |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `-[misCTClientSharedInstance misPdpMaxHosts]` | ObjC `%hook` | Only overrides when `enabled && hotspot.max_hosts > 0`. Default `0` passes through `%orig`. | Tweaks modifying Personal Hotspot max client limit. |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `-[misCTClientSharedInstance isDataPlanEnabled:]` | ObjC `%hook` | Only forces `*enabled = YES` when `enabled && uplink.allow_offline_cellular` and a non-cellular uplink is resolved. Default `false` passes through `%orig`. | Carrier/tethering entitlement bypass tweaks in `misd`. |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `-[misCTClientSharedInstance getTetheringStatus:]` | ObjC `%hook` | Verified against runtime ObjC type encoding (`mis_ctinterface_tethering_status`). Patches `carrier_enabled`/`user_auth`/`conn_avail`/`ifname` (and `state=3` in synthetic hold) only when `enabled && uplink.allow_offline_cellular` with a non-cellular uplink and CT reports unavailable. | Other `misd` offline-tethering tweaks. |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `-[misCTClientSharedInstance convertTetheringStatus:CTStatus:]` | ObjC `%hook` | Keeps `state=3` / non-cellular `ifname` patched if cellular drops mid-session while hotspot is active and `uplink.allow_offline_cellular` is enabled. | Other `misd` offline-tethering tweaks. |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `-[misCTClientSharedInstance convertConnectionStatus:ctInterfaceConnStatus:]` | ObjC `%hook` | Same synthetic-hold guard for `ag_mis_ct_conn_status_t` when cellular drops during an active non-cellular hotspot session. | Other `misd` offline-tethering tweaks. |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `-[misCTClientSharedInstance activateTethering:]` | ObjC `%hook` | Tracks requested state; if `%orig` fails while `enabled && uplink.allow_offline_cellular` with a non-cellular uplink, returns `0` and dispatches a synthetic `tethering_status` (`state=3`) callback on `gMisQueue`. | Other `misd` offline-tethering tweaks. |

### Non-Hook System Touchpoints (`airgated` Daemon)

| Subsystem | API / Mechanism | When Invoked | Notes |
|---|---|---|---|
| XNU Packet Filter | `PacketFilter.framework` (`PFUserCreate` on `kPFInternetSharing`: `kPFHost_v4`, `kPFShared_v4`) + `/dev/pf` (`DIOCGETSTATES`, `O_RDONLY`) | Rules only on active block/redirect/DNS/forward/local-DNS/subnet-router; `/dev/pf` opened on-demand for `pf.states` snapshot | Never touches `misd` NAT rules directly; zero polling. |
| Hotspot Control | `Netrb.framework`, `MobileWiFi.framework` (MIS state & password), `CoreWiFi.framework` (`-[CWFInterface updateSoftAPBand:]`) | Explicit user action (`hotspot.set`, `set_password`, `set_band`), `auto_off_idle_sec`, or CarPlay yield | Official iOS Settings / Control Center APIs. |
| Wi-Fi RF & Scan | `CoreWiFi.framework` (`CWFInterface` live RF properties + `performScanWithParameters:error:`) | Explicit on-demand RPC (`wifi.radio`, `wifi.scan`) | Activated and invalidated per call; zero background polling. |
| Cellular 5G/LTE RF | `CoreTelephony.framework` (`CoreTelephonyClient` SPIs, `CTServiceDescriptor`) | Explicit on-demand RPC (`cellular.radio`) | Defensive `respondsToSelector:` checks; bounded 2s timeout for cell info. |
| Wireless CarPlay | `CarKit.framework` (`CARSessionStatus`) + Darwin notification `com.apple.carkit.connectionchanged` | Event-driven observer when `hotspot.carplay_yield` is enabled | Zero polling; yields Personal Hotspot when CarPlay connects. |
| Power Guard | `IOKit.framework` (`IOPSCopyPowerSourcesInfo`) + Darwin notifications (`lowpowermode`, `powersources.*`) | Event-driven observer registered only when `enabled && mode == "custom"` | Defaults to `mode = "system"` (unregistered, zero wakeups); pauses heavy modules or hotspot only under `custom` mode. |
| Wi-Fi Keep-Alive | `IOKit.framework` (`IOPMAssertionCreateWithName`: `PreventUserIdleSystemSleep`, `NetworkClientActive`), `MobileWiFi.framework` (`WiFiManagerClientSetType`, `WiFiManagerClientSetWoWState`), Darwin `network_change` (only in `hotspot` mode) | Opt-in `wifi_keepalive.mode` (`hotspot` or `always`) while `enabled == true` | Defaults to `mode = "off"`; auto-releases assertions on disable, `PowerGuard` trigger, or `SIGTERM`. |
| Kernel Sysctl & IPv6 | `sysctlbyname` (`AGGatewayTuning`, `AGIpv6Gateway`), raw ICMPv6 socket (`ND_ROUTER_ADVERT` / NDP proxy) | Explicit tuning RPC or opt-in `ipv6_gateway.enabled` while `bridge100` is active | Saves original values and restores only AirGate-modified keys on disable or `SIGTERM`. |
| Routing, ARP, MAC, DHCP | `PF_ROUTE` sockets, `ioctl(SIOCSIFLLADDR / SIOCAIFADDR / SIOCSIFMTU / SIOCSIFFLAGS)`, `SystemConfiguration` (`SCPreferences` / `SCDynamicStore`), `/var/db/dhcpd_leases` + `SIGHUP bootpd` | Explicit user/CLI action or configured persistent entries (`static_routes`, `static_arp`, `mac_overrides`, `static_dhcp_leases`) | `static_dhcp_leases` only touches `/var/db/dhcpd_leases` when non-empty; tracked entries restored on disable / `SIGTERM`. |
| USB WAN & L2 Bridge | `SCDynamicStore` interface watcher (`AGUsbWanWatcher`), `ioctl(SIOCSDRVSPEC)` (`AGBridgeManager`) | Opt-in `usb_wan.enabled` or explicit `bridge.attach_usb` | Auto-detaches tracked bridge members on disable / `SIGTERM`. |
| LAN Services (Opt-In) | UDP `:5353` (`AGMdnsReflector`), UDP `:5354` (`AGLocalDnsServer`), UDP `:5351` (`AGNatPmpServer`), SSDP UDP `239.255.255.250:1900` + TCP `:5352` (`AGUpnpIgdServer`), on-demand mDNS browser (`AGBonjourBrowser`) & ICMP/TCP scanner (`AGLanScanner`) | Opt-in config flags (`mdns_reflector_enabled`, `local_dns.enabled`, `natpmp.enabled`, `upnp.enabled`) or on-demand RPCs (`mdns.browse`, `lan.scan`, `lan.ports`) | All background services default to `false`, use zero idle timers when empty, and pause under `AGPowerGuard`. |
| Packet Tap | `/dev/bpf0..31` (`O_RDONLY`, non-blocking) | Opt-in only: `telemetry.enabled`, `capture.start`/`stream`, `dns_snoop.start`, `tls_snoop.start` | Closed immediately when stopped or when `bridge100` goes down. |
| DNS Cache Flush | `kill(mDNSResponder, SIGHUP)` | Explicit user/CLI action only (`network.dns_flush`) | Standard Darwin DNS cache reload signal. |

### Background Timers & Wakeup Sources Inventory (Low-Power Audit)

Every periodic timer, Darwin notification, and persistent system observer in `airgated` MUST be registered here. When `enabled == false` or `bridge100` is inactive, zero periodic timers may run.

| Module | Wakeup Source | Interval & Leeway | Active Gate | Idle / Disabled State |
|---|---|---|---|---|
| `AGTelemetry` | GCD Timer + Darwin `network_change` | `interval_ms` (default 2s) / `250ms` leeway | Timer runs only when `enabled && telemetry.enabled && bridge100 up` | Bridge down: timer cancelled, BPF closed; Disabled: `network_change` unregistered. |
| `AGFailoverWatcher` | GCD Timer + Darwin `network_change` | `10s` / `2s` leeway | Timer runs only when `enabled && failover_enabled && bridge100 up && !failover_triggered && uplink.mode != "native"` | Bridge down / triggered / `native` mode: timer cancelled; Disabled: `network_change` unregistered. |
| `AGMdnsReflector` | GCD Timer + UDP `:5353` + Darwin `network_change` | `15s` / `2s` leeway | Timer & socket run only when `enabled && mdns_reflector_enabled && bridge100 up` and a multicast-capable WAN exists | Bridge down or cellular-only WAN: timer cancelled & socket closed; Disabled: `network_change` unregistered. |
| `AGIpv6Gateway` | GCD Timer + ICMPv6 socket + Darwin `network_change` | `30s` / `2s` leeway | Timer runs only when `enabled && ipv6_gateway.enabled && bridge100 up` and WAN has an IPv6 `/64` prefix | Bridge down or IPv4-only WAN: timer cancelled; Disabled: socket closed, `ip6.forwarding` restored, `network_change` unregistered. |
| `AGHotspotController` | GCD Timer + Darwin `network_change` | `30s` / `5s` leeway | Timer runs only when `enabled && auto_off_idle_sec > 0 && bridge100 up` | Bridge down: timer cancelled; Disabled: `network_change` unregistered. |
| `AGHotspotController` | `CARSessionStatus` + Darwin `carkit.connectionchanged` | Event-driven (no timer) | Only when `enabled && hotspot.carplay_yield` | Torn down & released when disabled. |
| `AGNatPmpServer` | GCD Timer + UDP `:5351` | `30s` / `2s` leeway | Timer runs only when `leases.count > 0` | Empty leases: timer cancelled; Disabled: socket closed. |
| `AGUpnpIgdServer` | GCD Timer + SSDP `:1900` + TCP `:5352` | `30s` / `2s` leeway | Timer runs only when `leases.count > 0` | Empty leases: timer cancelled; Disabled: sockets closed. |
| `AGPowerGuard` | Darwin `lowpowermode`, `powersources.percent`, `powersources.source` | Event-driven (no timer) | Only when `enabled && power.mode == "custom"` and an action is checked | Default `system` mode & disabled: all 3 tokens cancelled, zero IOKit reads. |
| `AGWifiKeepAlive` | Darwin `network_change` (+ IOKit assertions when engaged) | Event-driven (no timer) | `network_change` registered only when `enabled && mode == "hotspot"` | `off` / disabled: unregistered & all assertions/WoW released; `always`: zero watchers. |
| `AGUsbWanWatcher` | `SCDynamicStore` interface watcher | Event-driven (no timer) | Only when `enabled && usb_wan.enabled` | Torn down when disabled. |
| `AGCapture` / `AGDnsSnooper` / `AGTlsSnooper` | One-shot timeout GCD timer + `/dev/bpf*` | Bounded timeout (auto-stop) | On-demand RPC only | Closed immediately on stop or timeout. |

## 1. Wi-Fi Concurrency (`wifid`)

- Modern Apple Broadcom SoCs (RSDB) natively support `STA + SoftAP` and `STA + AWDL + SoftAP` concurrency (`en0` + `ap1` + `awdl0`).
- On older chips or specific band/compatibility transitions, `/usr/sbin/wifid` forcibly disconnects `en0` by calling internal C function `WiFiDeviceManagerDisassociate(mgr, dev, reason)` with `reason == 0x3ef` (`1007`, logged as `"Enabling SoftAP. Now disconnecting from %@"` / `"Enabling MIS. Now disconnecting from %@"`).
- **Dynamic Symbol Resolution**: `AirGateWiFi.dylib` locates `WiFiDeviceManagerDisassociate` at runtime with zero hardcoded offsets by scanning the main `MH_EXECUTE` image's `__TEXT,__cstring` for `"WiFiDeviceManagerDisassociate"`, finding the `ADRP + ADD` xref in `__TEXT,__text`, and walking backwards to `pacibsp` (`0xd503237f`).
- **Safety**: Only `reason == 0x3ef` is suppressed when `hotspot.keep_wifi_connected == true`. Manual disconnects, roaming, and AWDL/AirDrop/AirPlay are untouched.
- **SoftAP Low-Level Boundary (iOS 17.2 Empirical Findings)**:
  - Framework-level controls are limited to `CoreWiFi` `-[CWFInterface updateSoftAPBand:]` (`1` = 2.4 GHz WPA2-PSK, `2` = 5 GHz WPA2/WPA3-SAE Transition) and `MobileWiFi` `WiFiManagerClientSetMisPassword` / `WiFiManagerClientSetMISDiscoveryState`.
  - Independent custom SSID, hidden SSID, open AP, WPA3-only, and fixed SoftAP channel are managed inside stripped internal `/usr/sbin/wifid` routines (`__WiFiDeviceManagerCreateMISStartRequest`, `__WiFiDeviceManagerStartMIS`) coupled to `misd` and Broadcom RSDB firmware. AirGate intentionally does not ship fragile binary patches against those internal structs.

## 2. Uplink Routing & Bridging (`misd`)

- `/usr/libexec/misd` (`MobileInternetSharing`) manages `bridge100` (which bridges `ap1`, USB tether interfaces, and Bluetooth PAN), `bootpd` DHCP, and XNU `PacketFilter.framework` NAT/NAT64/NAT66 rules.
- **Uplink Override**: `misd` queries the external interface name via Objective-C method `-[misCTClientSharedInstance getTetheringInterfaceName:(char *)ifname]` (returns `0` on success, writes BSD interface name up to `IFNAMSIZ`).
  - Returning `"en0"` configures `bridge100` NAT and IPv6 prefix delegation against Wi-Fi (verified live on iOS 17.2: `bridge100` receives the upstream router's IPv6 prefix and routes IPv4/IPv6 over `en0`).
  - Returning `"utunX"` routes hotspot clients through an active VPN/proxy tunnel (e.g., Shadowrocket).
  - Returning `"en1"` / `"en2"` / `"anpi0"` routes hotspot clients through a USB Ethernet adapter.
- **Wi-Fi to USB Tethering**: Because `misd` bridges USB tethering interfaces into the same `bridge100`, overriding the external interface to `en0` natively enables Wi-Fi-to-USB sharing with zero extra NAT code.
- **Offline Cellular / Airplane Mode**: When cellular data is off, `misCTClientSharedInstance` reports data plan disabled or tethering inactive. `AirGateMIS.dylib` hooks `isDataPlanEnabled:` and `misPdpMaxHosts` (when configured) to allow non-cellular uplinks.
- **Note on Cellular Assertion**: When `uplink.allow_offline_cellular` is enabled and a non-cellular uplink is active, `misd` still expects connection state callbacks; further refinement in M1/M2 verifies full Airplane Mode activation.

## 3. Roothide & Entitlements

- All binaries targeting system daemons (`wifid`, `misd`) must be fat `arm64 + arm64e`.
- `airgated`, `airgatectl`, and `AirGate.app` require roothide sandbox-escape entitlements (`platform-application`, `com.apple.private.security.no-sandbox`, `AppBundles`, `AppDataContainers`).
- `airgated` additionally requires `com.apple.pf.allow` to open `PacketFilter.framework` handles (`PFUserCreate` with `kPFInternetSharing`).
- LaunchDaemon plist at `/Library/LaunchDaemons/com.starmoor.airgated.plist` must be `0644 root:wheel`.
- Runtime writable paths (config, socket, logs, `.pcap` captures) live strictly under `jbroot("/var/...")`.

## 4. Android Porting Correspondence

| AirGate Concept | iOS Driver | Android Equivalent |
|---|---|---|
| STA + SoftAP Concurrency | `wifid` (`en0` + `ap1`) | `WifiManager` / `SoftApManager` (`wlan0` + `wlan1`/`ap0`) |
| Downstream Bridge | `bridge100` (`misd` + `bootpd`) | `TetheringManager` / `dnsmasq` |
| Uplink NAT & Redirect | XNU `/dev/pf` (`PacketFilter`) | `nftables` / `iptables` + `ip rule` / `ip route` |
| Client Telemetry | `ARP` + `getifaddrs` + `pf` | `/proc/net/arp` + `netlink` + `xt_quota` |
| On-Demand Capture | `/dev/bpf*` | `AF_PACKET` / `libpcap` |

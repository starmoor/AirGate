# iOS Platform Driver Internals

Verified on iPhone 15 Pro, iOS 17.2, roothide Dopamine 3 (`arm64e`).

## 0. Hook & System Touchpoint Inventory (Conflict Audit)

Single source of truth for every process AirGate injects into and every kernel/system resource it modifies. Use this table to audit compatibility with other tweaks (e.g. TetherMe, network/VPN tweaks, Control Center tweaks).

### Injected Processes & Hooked Symbols

| Dylib | Filter Target | Symbol / Selector | Hook Type | Condition & Behavior | Conflict Surface |
|---|---|---|---|---|---|
| `AirGateWiFi.dylib` (`AirGateWiFi.plist`) | `wifid` | `WiFiDeviceManagerDisassociate(mgr, dev, reason)` (dynamic xref lookup) | `MSHookFunction` | Only suppresses when `enabled && hotspot.keep_wifi_connected && reason == 0x3ef` (`1007`). All other disconnect reasons pass straight through to `%orig`. | Other tweaks hooking `WiFiDeviceManagerDisassociate` or `wifid` SoftAP teardown. |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `-[misCTClientSharedInstance getTetheringInterfaceName:]` | ObjC `%hook` | When `enabled` and resolved uplink interface exists, overwrites output `ifname` (e.g. `en0`, `utun13`, `en2`) and returns `0`. Otherwise passes through `%orig`. | Other tethering uplink overrides (e.g. TetherMe) targeting `misd`. |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `-[misCTClientSharedInstance misPdpMaxHosts]` | ObjC `%hook` | Only overrides when `enabled && hotspot.max_hosts > 0`. Default `0` passes through `%orig`. | Tweaks modifying Personal Hotspot max client limit. |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `-[misCTClientSharedInstance isDataPlanEnabled:]` | ObjC `%hook` | Only forces `*enabled = YES` when `enabled && uplink.allow_offline_cellular` and a non-cellular uplink is resolved. Default `false` passes through `%orig`. | Carrier/tethering entitlement bypass tweaks in `misd`. |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `-[misCTClientSharedInstance getTetheringStatusSync:]` / `getTetheringStatus:` | ObjC `%hook` | Only patches `carrier_enabled`/`user_auth`/`conn_avail`/`ifname` when `enabled && uplink.allow_offline_cellular` with a non-cellular uplink and CT reports unavailable. | Other `misd` offline-tethering tweaks. |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `-[misCTClientSharedInstance setTetheringActive:]` | ObjC `%hook` | Only suppresses CT assertion error code when `enabled && uplink.allow_offline_cellular` with a non-cellular uplink. | Other `misd` offline-tethering tweaks. |
| `AirGateMIS.dylib` (`AirGateMIS.plist`) | `misd` | `-[misCTClientSharedInstance activateTethering:]` | ObjC `%hook` | Pass-through logging only (`%orig` always called unmodified). | None (read-only observer). |

### Non-Hook System Touchpoints (`airgated` Daemon)

| Subsystem | API / Mechanism | When Invoked | Notes |
|---|---|---|---|
| XNU Packet Filter | `PacketFilter.framework` (`PFUserCreate` on `kPFInternetSharing`: `kPFHost_v4`, `kPFShared_v4`) + `/dev/pf` (`DIOCGETSTATES`, `O_RDONLY`) | Rules only on active block/redirect/DNS/forward; `/dev/pf` opened on-demand for `pf.states` snapshot | Never touches `misd` NAT rules directly; zero polling. |
| Hotspot Control | `Netrb.framework`, `MobileWiFi.framework` (MIS state & password), `CoreWiFi.framework` (`-[CWFInterface updateSoftAPBand:]`) | Explicit user action (`hotspot.set`, `set_password`, `set_band`), `auto_off_idle_sec`, or CarPlay yield | Official iOS Settings / Control Center APIs. |
| Wi-Fi RF & Scan | `CoreWiFi.framework` (`CWFInterface` live RF properties + `performScanWithParameters:error:`) | Explicit on-demand RPC (`wifi.radio`, `wifi.scan`) | Activated and invalidated per call; zero background polling. |
| Wireless CarPlay | `CarKit.framework` (`CARSessionStatus`) + Darwin notification `com.apple.carkit.connectionchanged` | Event-driven observer when `hotspot.carplay_yield` is enabled | Zero polling; yields Personal Hotspot when CarPlay connects. |
| Packet Tap | `/dev/bpf0..31` (`O_RDONLY`, non-blocking) | Opt-in only: when `telemetry.enabled == true` while `bridge100` is up, or during explicit `capture.start` | Closed immediately when telemetry is off or hotspot is inactive. |
| Interface Controls | `ioctl(SIOCSIFMTU)`, `ioctl(SIOCSIFFLAGS)` | Explicit user/CLI action only (`network.set_mtu`, `network.link_set`) | Never called automatically. |
| DNS Cache Flush | `kill(mDNSResponder, SIGHUP)` | Explicit user/CLI action only (`network.dns_flush`) | Standard Darwin DNS cache reload signal. |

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

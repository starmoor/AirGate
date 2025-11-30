# AirGate Control Protocol (v1)

Platform-neutral control protocol shared across iOS (`airgated`), future Android ports, `airgatectl`, UI frontends, and external orchestrators (e.g., Axon).

## Transport

- **Socket**: Unix domain stream socket (`AF_UNIX`, `SOCK_STREAM`).
  - iOS roothide: `jbroot("/var/run/airgate.sock")`
  - iOS rootless: `/var/jb/var/run/airgate.sock`
  - Android (planned): `/data/local/tmp/airgate.sock` or abstract `@airgate`
- **Framing**: Newline-delimited JSON (NDJSON). One JSON-RPC 2.0 object per line (`\n`), max request size 64 KB.
- **Permissions**: Socket mode `0666` on iOS (so mobile UI clients `AirGate.app` and `AirGatePrefs` can connect alongside root `airgatectl`). Capture file paths are strictly sandboxed to `jbroot("/var/tmp/airgate-*.pcap")`.

## Config Schema (`/var/mobile/Library/Preferences/com.starmoor.airgate.json` under jbroot)

```json
{
  "version": 1,
  "enabled": true,
  "uplink": {
    "mode": "wifi",
    "interface": "",
    "allow_offline_cellular": false,
    "failover_enabled": false,
    "fallback_interface": "pdp_ip0",
    "excluded_utuns": []
  },
  "hotspot": {
    "max_hosts": 0,
    "keep_wifi_connected": true,
    "carplay_yield": true,
    "auto_off_idle_sec": 0,
    "band": "auto"
  },
  "telemetry": {
    "enabled": false,
    "interval_ms": 2000
  },
  "firewall": {
    "blocked_ips": []
  },
  "redirect": {
    "enabled": false,
    "rules": []
  },
  "dns_override": {
    "enabled": false,
    "server": "",
    "port": 53
  },
  "port_forwards": [],
  "clients": {
    "aliases": {}
  },
  "gateway": {
    "ip_ttl": 0,
    "bridge_mss_reduce": -1,
    "tcp_ecn_out": -1,
    "tcp_ecn_in": -1,
    "tcp_fastopen": -1,
    "tcp_autorcvbufmax": 0,
    "tcp_autosndbufmax": 0
  },
  "network": {
    "static_routes": [],
    "static_arp": [],
    "mac_overrides": {},
    "static_dhcp_leases": [],
    "mdns_reflector_enabled": false
  },
  "power": {
    "mode": "system",
    "low_battery_threshold": 0,
    "pause_heavy_on_lpm": true,
    "disable_hotspot_on_lpm": false
  },
  "subnet_router": {
    "enabled": false,
    "inbound_if": "auto",
    "targets": ["en0"],
    "masquerade": true
  },
  "natpmp": {
    "enabled": false,
    "listen_if": "bridge100",
    "external_if": "auto",
    "max_leases": 64,
    "max_lifetime_sec": 7200
  },
  "upnp": {
    "enabled": false,
    "listen_if": "bridge100",
    "external_if": "auto",
    "http_port": 5352,
    "max_leases": 64,
    "max_lifetime_sec": 7200
  },
  "usb_wan": {
    "enabled": false,
    "mode": "nat",
    "auto_hotspot": true
  },
  "local_dns": {
    "enabled": false,
    "domain": "lan",
    "listen_port": 5354,
    "upstream": "223.5.5.5",
    "auto_dhcp_hosts": true,
    "hosts": {}
  },
  "ipv6_gateway": {
    "enabled": false,
    "upstream_if": "auto"
  },
  "wifi_keepalive": {
    "mode": "off"
  },
  "capture": {
    "enabled": false
  }
}
```

### Uplink Modes

| Mode | Resolution Behavior |
|---|---|
| `native` | Passthrough to OS default (cellular). |
| `wifi` | Force primary Wi-Fi station interface (`en0` on iOS, `wlan0` on Android). |
| `vpn` | Auto-select active VPN/TUN interface (`utun*` with VPN agent/route on iOS, `tun0` on Android), or explicit `uplink.interface`. |
| `usb` | Auto-select active USB Ethernet uplink (`en1`/`en2`/`anpi*` on iOS, `eth0`/`usb0` on Android), or explicit `uplink.interface`. |
| `interface` | Use exact BSD/Linux interface name in `uplink.interface`. |
| `auto` | Priority order: active `usb` -> active `vpn` -> active `wifi` -> `native`. |

### Master Switch (`enabled`) & RPC Boundary

- `enabled: false` disables all autonomous AirGate behavior: `wifid`/`misd` hooks silently pass through (`%orig`), all managed background listeners/timers tear down (zero background wakeups), and any AirGate-applied OS mutations (PF rules, sysctl overrides, static routes/ARP/MAC/DHCP pins, SoftAP band) are rolled back.
- `airgated` remains in cold standby on its Unix socket. Standalone on-demand RPC primitives (diagnostics, capture, DNS/TLS snooping, interface/route/ARP tools) remain callable by `airgatectl` and external orchestrators (e.g., Axon) without requiring `enabled: true`. Only RPCs that directly depend on AirGate-managed hotspot takeover (such as `bridge.attach_usb` and `hotspot.set_band`) require `enabled: true`.

## JSON-RPC 2.0 Methods

### `system.ping`
Health check and daemon metadata.
- **Params**: `{}`
- **Result**: `{ "pong": true, "version": "0.1.0", "platform": "ios", "pid": 1234, "uptime_sec": 42, "subscribers": 0 }`

### `rpc.methods`
Self-discovery endpoint listing all supported JSON-RPC methods (sorted alphabetically) for CLI and AI-agent introspection.
- **Params**: `{}`
- **Result**: `{ "count": 103, "methods": ["arp.static.add", "..."] }`

### `network.interfaces`
Enumerate all candidate uplink and downlink interfaces.
- **Params**: `{}`
- **Result**:
```json
{
  "interfaces": [
    {
      "name": "en0",
      "kind": "wifi",
      "up": true,
      "running": true,
      "ipv4": "192.168.2.19",
      "ipv6": "2409:8a02:...",
      "mac": "02:b1:46:8f:ff:98",
      "rx_bytes": 123456,
      "tx_bytes": 654321
    }
  ]
}
```
`kind` enum: `wifi`, `cellular`, `vpn`, `usb`, `ap`, `bridge`, `loopback`, `other`.

### `network.topology`
On-demand smart network topology snapshot (zero background polling). Synthesizes the active scenario (`wifi_repeat`, `vpn_share`, `usb_nat`, `usb_bridge`, `failover`, `cellular_nat`, `standby`, `disabled`), uplink with offline IPv4 classification (`Fake-IP`, `CGNAT`, `Link-Local`, `Public`) and cached egress country badge, gateway core with only active data-plane services, conditional side branches (MITM, DNS override, VPN inbound subnet router, USB L2 members), downstream clients, canonical `nodes[]`/`edges[]` graph arrays, and diagnostic `anomalies[]`.
- **Params**: `{}`
- **Result**: `{ "scenario", "forward_mode", "uplink": {...}, "fallback": {...}, "gateway": {...}, "side_branches": [...], "clients": {...}, "nodes": [...], "edges": [...], "anomalies": [...] }`

### `gateway.status`
Current gateway state, resolved uplink, downlink bridge state, and active client count.
- **Params**: `{}`
- **Result**:
```json
{
  "enabled": true,
  "hotspot_active": true,
  "bridge_interface": "bridge100",
  "bridge_ipv4": "172.20.10.1",
  "ap_active": true,
  "uplink_mode": "wifi",
  "resolved_uplink": "en0",
  "effective_uplink": "en0",
  "clients_count": 1,
  "telemetry_enabled": false,
  "redirect_enabled": false,
  "capture_active": false
}
```

### `config.get`
Return full current configuration object.

### `config.set`
Partial or full configuration update (atomic write + live notification).
- **Params**: Partial JSON matching the config schema (e.g. `{ "uplink": { "mode": "vpn" } }`).
- **Result**: Updated full config object + `{ "resolved_uplink": "utun11" }`.

### `clients.list`
List downstream clients attached to the hotspot bridge (ARP + DHCP hostnames + block status).

### `clients.block` / `clients.unblock`
Block or unblock a downstream client IP on `bridge100` via PF (`AGPfEngine`).

### `clients.rename`
Persist or clear a human-readable alias for a client MAC address.
- **Params**: `{ "mac": "aa:bb:cc:dd:ee:ff", "alias": "Work iPad" }` (empty `alias` clears).

### `system.reset`
Reset all AirGate-owned settings to factory defaults, clear PF anchors, stop active capture/DNS snooping, and hand system-owned controls (Personal Hotspot, OS networking) back to iOS default control.

### `hotspot.set` / `hotspot.disable`
Toggle iOS Personal Hotspot service (`Netrb` + `MobileWiFi` MIS discovery state).
- **Params**: `{ "enabled": true | false }`

### `hotspot.wireless` / `hotspot.set_password` / `hotspot.set_band`
Inspect and configure hotspot radio & security parameters:
- `hotspot.wireless`: returns `password`, `password_len`, `band`, `maximize_compatibility`, `security`, `max_hosts`, `keep_wifi_connected`, `carplay_yield`, `carplay_active`, `auto_off_idle_sec`.
- `hotspot.set_password`: `{ "password": "..." }` (8–63 chars via `MobileWiFi`).
- `hotspot.set_band`: `{ "band": "auto" | "2.4ghz" | "5ghz" }` (aliases `"2.4g"`, `"compat"`, `"5g"` accepted; `CoreWiFi` SoftAP band / Maximize Compatibility toggle). When `enabled == false`, config is updated without mutating the active radio until enabled.

### `pf.states`
On-demand snapshot of XNU `/dev/pf` active state table (`DIOCGETSTATES`).
- **Params** (optional): `{ "iface": "bridge100", "proto": "tcp", "ip": "172.20.10.2", "nat_only": true, "limit": 200 }`
- **Result**: `{ "count": N, "states": [...] }`

### `network.probe` / `network.probe_all`
Interface-bound TCP reachability & RTT probe (`IP_BOUND_IF`).

### `network.set_mtu` / `network.link_set`
Adjust interface MTU (`SIOCSIFMTU`) or bring an interface up/down (`SIOCSIFFLAGS`).

### `network.routes` / `network.route_get` / `network.dns` / `network.dns_flush` / `network.neighbors` / `network.ndp`
Classic `iproute2` / `ipconfig` diagnostics: IPv4 routing table, longest-prefix route lookup, active system resolvers (`<resolv.h>`), `mDNSResponder` cache flush, ARP neighbor table, and IPv6 NDP neighbor cache (`network.ndp`).

### `bridge.info` / `bridge.attach_usb`
Inspect `bridge100` L2 configuration, member ports, L2 MAC learning table (cross-referenced with ARP/NDP/aliases), and IPv6 neighbors; attach or detach a secondary USB Ethernet interface as an L2 passthrough member (`{ "interface": "en2", "attached": true }`).

### `gateway.tuning` / `gateway.set_tuning`
Read and tune XNU kernel TCP/IP & bridge parameters (`ip_ttl`, `bridge_mss_reduce`, `tcp_ecn_out`, `tcp_ecn_in`, `tcp_fastopen`, `tcp_autorcvbufmax`, `tcp_autosndbufmax`) plus live read-only XNU stack telemetry (`ip_forwarding`, `ip6_forwarding`, CUBIC/NewReno socket counts, LEDBAT++/rLEDBAT, `maxsockbuf`). Initial system values are captured at daemon startup and restored on `system.reset`.

### `wifi.radio` / `wifi.scan`
On-demand Wi-Fi RF telemetry and nearby spectrum scan (zero background polling):
- `wifi.radio`: returns `en0` SSID, channel/band/width, PHY mode, security, RSSI/noise/SNR, CCA %, per-antenna RSSI array, Tx/Rx rate, TxPower, MCS, MIMO NSS, guard interval, and AWDL peer summary.
- `wifi.scan`: performs an on-demand active scan returning `networks` (sorted by descending RSSI) and `channels` (per-channel AP count and strongest RSSI congestion summary).

### `dns_override.set` / `dns_override.clear`
Transparently redirect UDP/TCP 53 on `bridge100` to a target DNS server (`{ "server": "223.5.5.5", "port": 53 }`).

### `forward.set` / `forward.clear`
Configure PF DNAT port forwarding from an uplink/specified interface to a LAN client (`in_iface`, `listen_port`, `target_ip`, `target_port`, `proto`).

### `dns_snoop.start` / `dns_snoop.stop` / `dns_snoop.status` / `dns_snoop.logs`
Opt-in lightweight BPF UDP/53 query snooper on `bridge100` (or specified interface) with 200-entry ring buffer and automatic timeout.

### `capture.files` / `capture.delete`
List or delete `/var/tmp/airgate-*.pcap` files managed by `AGCapture`.

### `failover.status`
Inspect uplink auto-failover watcher state (`watching`, `triggered`, `fallback_interface`, `reason`).

### `events.subscribe` (Long-Lived Notification Stream)
Keep the Unix socket open after subscribing. `airgated` pushes NDJSON JSON-RPC notifications:
```json
{"jsonrpc":"2.0","method":"event","params":{"type":"config.changed","ts":1764499200,"data":{"resolved_uplink":"en0"}}}
```
- **Params**: `{}`
- **Result**: `{ "subscribed": true }` (initial handshake line, followed by pushed `event` notifications).
- **Event types**: `config.changed`, `hotspot.changed`, `hotspot.password_changed`, `hotspot.band_changed`, `clients.renamed`, `clients.block`, `clients.unblock`, `redirect.changed`, `dns_override.changed`, `forward.changed`, `capture.started`, `capture.stopped`, `dns_snoop.started`, `dns_snoop.stopped`, `dns_snoop.query`, `tls_snoop.started`, `tls_snoop.stopped`, `tls_snoop.hello`, `mdns.changed`, `bridge.member_changed`, `gateway.tuning_changed`, `subnet_router.changed`, `natpmp.changed`, `upnp.changed`, `usb_wan.changed`, `local_dns.changed`, `ipv6_gateway.changed`, `wifi_keepalive.changed`, `power.changed`, `power.guard_triggered`, `power.guard_cleared`, `failover.triggered`, `system.reset`.

### `telemetry.status`
Return current throughput snapshot (`bridge_rx_bps`, `bridge_tx_bps`, `uplink_rx_bps`, `uplink_tx_bps`, `session_rx_bytes`, `session_tx_bytes`). Zero background sampling unless `telemetry.enabled == true`.

### `redirect.set` / `redirect.clear`
Manage PF transparent `rdr` rules for development traffic interception/modification:
```json
{
  "rules": [
    {
      "client_ip": "172.20.10.4",
      "proto": "tcp",
      "dst_ports": [80, 443],
      "target_host": "192.168.2.10",
      "target_port": 8888
    }
  ]
}
```

### `capture.start` / `capture.stop` / `capture.status`
On-demand BPF/pcap capture on a selected interface with auto-stop timeout (default 60s, max 600s) and max size cap (default 20 MB).
- **`capture.start` Params**: `{ "interface": "bridge100", "timeout_sec": 60, "max_bytes": 20971520, "output_path": "" }`
- **Result**: `{ "active": true, "interface": "bridge100", "output_path": ".../airgate-173...pcap", "packets": 0, "bytes": 24, "active_streams": 0 }`

### `capture.stream` (Long-Lived Binary PCAP Stream)
Zero-disk live packet streaming over the Unix socket for `wireshark -k -i -` or `tcpdump -r -` (max 4 concurrent streams):
- **Params**: `{ "interface": "bridge100", "timeout_sec": 0, "snaplen": 65535 }` (`timeout_sec: 0` streams until client disconnect).
- **Wire Protocol**: Server writes one NDJSON handshake line (`{"jsonrpc":"2.0","id":1,"result":{"streaming":true,"interface":"...","dlt":1,"snaplen":65535}}\n`), followed immediately by raw libpcap v2.4 binary frames starting with the 24-byte global header (`0xa1b2c3d4`). Disconnecting the socket tears down `/dev/bpfN` immediately.

### `route.static.list` / `route.static.add` / `route.static.delete`
Manage persistent kernel IPv4 static routes (`PF_ROUTE` `RTM_ADD` / `RTM_DELETE`, persisted under `network.static_routes`):
- `route.static.add`: `{ "dst": "10.8.0.0/16", "gateway": "192.168.2.1", "interface": "en0", "comment": "" }`
- `route.static.delete`: `{ "dst": "10.8.0.0/16", "gateway": "", "interface": "" }`

### `arp.static.list` / `arp.static.add` / `arp.static.delete`
Manage persistent static ARP entries (`PF_ROUTE` `RTF_HOST | RTF_STATIC | RTF_LLINFO`, persisted under `network.static_arp`):
- `arp.static.add`: `{ "ip": "172.20.10.5", "mac": "4c:49:e3:d7:f1:8b", "interface": "bridge100" }`
- `arp.static.delete`: `{ "ip": "172.20.10.5" }`

### `interface.set_mac` / `interface.restore_mac`
Modify or restore an interface's Ethernet MAC address via `SIOCSIFLLADDR` (original MAC is snapshotted before first override):
- `interface.set_mac`: `{ "interface": "bridge100", "mac": "02:aa:bb:cc:dd:ee" | "random", "persist": false }`
- `interface.restore_mac`: `{ "interface": "bridge100" }`

### `dhcp.client.info` / `dhcp.client.renew` / `dhcp.client.set_static` / `dhcp.client.set_auto`
Inspect and control IPv4 DHCP client configuration via `SystemConfiguration` (with `SIOCAIFADDR` fallback for unmanaged interfaces):
- `dhcp.client.info` / `dhcp.client.renew` / `dhcp.client.set_auto`: `{ "interface": "en0" }`
- `dhcp.client.set_static`: `{ "interface": "en0", "ip": "192.168.2.50", "netmask": "255.255.255.0", "router": "192.168.2.1" }`

### `dhcp.static.list` / `dhcp.static.add` / `dhcp.static.delete`
Manage hotspot static DHCP IP reservations (`bootpd` `/var/db/dhcpd_leases` + `SIGHUP`, persisted under `network.static_dhcp_leases`):

### `tls_snoop.start` / `tls_snoop.stop` / `tls_snoop.status` / `tls_snoop.logs` / `tls_snoop.clear`
Opt-in BPF TLS ClientHello SNI snooper (IPv4/IPv6, Ethernet/utun) with 200-entry ring buffer and auto-timeout (default 300s, max 1800s). Complements `dns_snoop` when clients use DoH/DoT.
- `tls_snoop.start`: `{ "interface": "bridge100", "timeout_sec": 300 }`
- `tls_snoop.logs`: `{ "limit": 100 }` -> `{ "status": {...}, "logs": [{ "ts", "client_ip", "dst_ip", "dst_port", "sni", "tls_version" }] }`

### `mdns.status` / `mdns.set`
Opt-in UDP `224.0.0.251:5353` mDNS/Bonjour reflector between `bridge100` and multicast-capable uplink (`en0` / USB Ethernet) with 500ms payload-hash loop dedup.
- `mdns.set`: `{ "enabled": true | false }` (persisted under `network.mdns_reflector_enabled`)

### `power.status` / `power.set`
Event-driven battery & iOS Low Power Mode guard (`com.apple.system.lowpowermode` + `IOKit` power sources). Defaults to `mode: "system"` (Follow System, zero interference).
- `power.set`: `{ "mode": "system" | "custom", "low_battery_threshold": 0 | 10..50, "pause_heavy_on_lpm": true, "disable_hotspot_on_lpm": false }`

### `cellular.radio`
On-demand `CoreTelephony` 5G/LTE RF telemetry snapshot (zero background polling, supports Dual-SIM):
- **Result**: `{ "available": true, "sim_count": 2, "primary": {...}, "sims": [{ "slot", "label", "data_preferred", "carrier", "mcc", "mnc", "rat", "indicator", "attached", "ims_voice", "bars", "max_bars", "rsrp", "snr", "serving_cell": { "band", "earfcn", "bandwidth_rb", "bandwidth_mhz", "pci", "tac", "cell_id" } }] }`

### `network.egress`
On-demand interface-bound WAN egress & RFC 5389 STUN NAT type inspector (uses direct interface-bound UDP DNS when `interface` is specified to bypass VPN Fake-IP):
- **Params**: `{ "interface": "en0" }` (optional; omit for current default route)
- **Result**: `{ "ok": true, "interface", "local_ip", "public_ip", "isp", "org", "asn", "country", "region", "city", "nat_type", "stun_mapped_ip", "stun_mapped_port", "stun_servers_ok", "elapsed_ms" }`

### `network.ping` / `network.traceroute` / `network.wol`
Interface-bound classic diagnostic tools:
- `network.ping`: `{ "host": "223.5.5.5", "interface": "en0", "count": 4, "interval_ms": 250, "timeout_ms": 1500 }` -> `{ "sent", "received", "loss_pct", "min_ms", "avg_ms", "max_ms", "jitter_ms", "replies": [...] }`
- `network.traceroute`: `{ "host": "223.5.5.5", "interface": "en0", "max_hops": 20, "timeout_ms": 1000 }` -> `{ "reached", "hops": [{ "hop", "ip", "rtt_ms", "timeout" }] }`
- `network.wol`: `{ "mac": "aa:bb:cc:dd:ee:ff", "interface": "en0", "broadcast": "", "port": 9 }` -> `{ "ok": true, "sent": true, "broadcast": "192.168.2.255", "bytes": 102 }`

### `subnet_router.status` / `subnet_router.set`
VPN inbound subnet routing (`utun*` -> local `en0`/`bridge100` or custom CIDR via PF pass + source masquerade NAT + `net.inet.ip.forwarding=1`) and multi-`utun` uplink exclusion (`uplink.excluded_utuns`):
- `subnet_router.set`: `{ "enabled": true, "inbound_if": "auto", "targets": ["en0"], "masquerade": true, "excluded_utuns": [] }`
- **Result**: `{ "enabled", "inbound_if", "configured_inbound_if", "masquerade", "active_routes", "targets": [...], "ip_forwarding", "utuns": [...] }`

### `natpmp.status` / `natpmp.set` / `natpmp.clear`
Opt-in RFC 6886 (NAT-PMP v0) and RFC 6887 (PCP v2 MAP) UDP `:5351` automatic port-mapping server backed by dynamic `AGPfEngine` DNAT rules:
- `natpmp.set`: `{ "enabled": true, "listen_if": "bridge100", "external_if": "auto", "max_leases": 64, "max_lifetime_sec": 7200 }`
- **Result**: `{ "enabled", "port": 5351, "listen_if", "external_if", "external_ip", "active_leases", "leases": [...] }`

### `usb_wan.status` / `usb_wan.set`
Opt-in event-driven (`SCDynamicStore`) USB Ethernet WAN takeover watcher (portable travel-router mode):
- `usb_wan.set`: `{ "enabled": true, "mode": "nat" | "bridge", "auto_hotspot": true }`
- **Result**: `{ "enabled", "engaged", "mode", "auto_hotspot", "usb_iface", "usb_ipv4", "saved_uplink_mode" }`

### `mdns.browse`
On-demand DNS-SD / mDNS LAN service browser across active Wi-Fi/hotspot/USB interfaces (zero background overhead):
- **Params**: `{ "types": ["_airplay._tcp.local", "_hap._tcp.local"], "timeout_ms": 1500 }` (both optional)
- **Result**: `{ "count", "duration_ms", "interfaces": [...], "services": [{ "name", "type", "host", "port", "ipv4", "ipv6", "interface", "txt": [...] }] }`

### `local_dns.status` / `local_dns.set` / `local_dns.host_set` / `local_dns.host_delete`
Opt-in local LAN DNS resolver (`.lan` custom hosts + automatic static DHCP lease hostnames + upstream forwarding, paired with PF `rdr` on `bridge100:53`):
- `local_dns.set`: `{ "enabled": true, "domain": "lan", "listen_port": 5354, "upstream": "223.5.5.5", "auto_dhcp_hosts": true }`
- `local_dns.host_set`: `{ "host": "nas", "ip": "192.168.2.10" }`
- `local_dns.host_delete`: `{ "host": "nas" }`
- **Result**: `{ "enabled", "active", "domain", "listen_port", "upstream", "auto_dhcp_hosts", "host_count", "hosts", "effective_hosts", "local_hits", "forwarded_queries", "nxdomain_local" }`

### `ipv6_gateway.status` / `ipv6_gateway.set`
Opt-in IPv6 gateway passthrough (SLAAC Router Advertisements on `bridge100` + NDP Proxy on upstream + automatic `net.inet6.ip6.forwarding` management):
- `ipv6_gateway.set`: `{ "enabled": true, "upstream_if": "auto" }`
- **Result**: `{ "enabled", "active", "configured_upstream_if", "upstream_if", "lan_if", "prefix", "ip6_forwarding", "ip6_forwarding_managed", "ra_sent", "ndp_proxied" }`

### `lan.scan` / `lan.ports`
On-demand LAN alive host scanner and parallel TCP port scanner (zero background overhead):
- `lan.scan`: `{ "interface": "en0", "timeout_ms": 1500 }` (both optional; capped at `/24`) -> `{ "interface", "local_ip", "cidr", "scanned_count", "alive_count", "duration_ms", "hosts": [{ "ip", "mac", "hostname", "is_self", "rtt_ms", "methods": [...] }] }`
- `lan.ports`: `{ "host": "192.168.1.1", "ports": "22,80,443,8000-8010", "timeout_ms": 800, "interface": "" }` (`ports` optional, defaults to 24 common ports, max 512) -> `{ "host", "resolved_ip", "scanned_count", "open_count", "closed_count", "filtered_count", "duration_ms", "open_ports": [{ "port", "service", "rtt_ms" }] }`

### `upnp.status` / `upnp.set` / `upnp.clear`
Opt-in UPnP IGD v1 automatic port-mapping server (`UDP 239.255.255.250:1900` SSDP + HTTP/SOAP `WANIPConnection:1`, default TCP `:5352`), sharing `AGPfEngine` dynamic port forwards alongside NAT-PMP/PCP:
- `upnp.set`: `{ "enabled": true, "listen_if": "bridge100", "external_if": "auto", "http_port": 5352, "max_leases": 64, "max_lifetime_sec": 7200 }`
- `upnp.clear`: clears all active UPnP leases and removes their PF rules.
- **Result**: `{ "enabled", "active", "listen_if", "external_if", "external_ip", "http_port", "location", "max_leases", "max_lifetime_sec", "lease_count", "ssdp_replies", "soap_requests", "leases": [...] }`

### `wifi.keepalive.status` / `wifi.keepalive.set`
Opt-in lock-screen Wi-Fi keep-alive controller (`off` follow-system default, `hotspot` active only while `bridge100` is up, `always` for pure Wi-Fi gateway/SSH); auto-releases assertions on PowerGuard trigger:
- `wifi.keepalive.set`: `{ "mode": "off" | "hotspot" | "always" }`
- **Result**: `{ "mode", "active", "suspended_by_power_guard", "sys_assertion_active", "sys_assertion_id", "net_assertion_active", "net_assertion_id", "wifi_client_active", "wow_enabled", "hotspot_active", "en0_up", "screen_locked", "active_since_ts" }`

## Error Codes

| Code | Meaning |
|---|---|
| `-32600` | Invalid JSON-RPC request (malformed JSON or >64 KB payload) |
| `-32601` | Method not found |
| `-32602` | Invalid parameters / config schema validation error |
| `-32603` | Internal server error (caught exception) |
| `-32003` | Platform driver or persistence error (PF / socket / capture / config save) |
| `-32004` | Operation failed or subsystem error (sysctl, routing, ARP, DHCP, radio, bridge, etc.) |

[English](#english)

# AirGate

把越狱 iPhone 变成可控的随身网络网关与迷你路由器。

原生 iOS 个人热点只能共享蜂窝流量，且缺乏客户端管理、内核调优与抓包调试能力。AirGate 通过事件驱动的后台守护进程、内核态 PF 转发引擎与极薄的系统 Hook，在不拖慢系统网络进程的前提下，把 Wi-Fi 中继、代理透明共享、USB 网卡桥接、局域网服务、射频遥测和实时抓包统一成一套可编程控制面。

### 核心能力

- **多源上游与自动故障切换**：将个人热点出口切至当前 Wi-Fi、活跃 VPN/代理网卡、USB 网卡、自动优先级或系统蜂窝默认；支持无蜂窝与飞行模式下开启中继、断网自动回落与多 `utun` 角色隔离。
- **USB 便携路由与二层桥接**：支持 USB 网卡接入自动接管为 WAN 出口（NAT 路由或直通二层桥接模式），拔出自动恢复；可将手机 Wi-Fi 经 USB 共享给电脑，并查看 `bridge100` 的二层 MAC 学习表与 IPv6 NDP 邻居。
- **局域网网关服务**：按需启用本地 `.lan` DNS 解析（自动同步静态 DHCP 租约）、IPv6 `/64` 前缀 SLAAC 透传与 NDP 代理、跨网段 mDNS/Bonjour 反射、NAT-PMP / PCP 自动端口映射，以及 VPN 入站子网路由。
- **XNU 内核调优与网络配置**：按需调节 IPv4 TTL、网桥 MSS 钳制、TCP ECN、TCP Fast Open 与收发缓冲上限；支持持久化静态 IPv4 路由、静态 ARP、接口 MAC 修改、DHCP 客户端控制与热点静态 DHCP 租约，一键恢复默认。
- **Wi-Fi 与 5G/LTE 射频遥测及诊断**：按需读取 Wi-Fi RSSI/底噪/信噪比/信道占用/分天线/MCS/MIMO/AWDL 与双卡 5G/LTE RSRP/SNR/频段/小区信息；内置周边 AP 信道扫描、Bonjour 服务扫描、公网出口与 NAT 类型检测、Ping、Traceroute 与 Wake-on-LAN。
- **客户端管理、流量调试与实时抓包**：查看接入设备 IP、MAC、主机名、厂商与实时/累计流量，支持备注、单设备 PF 封禁、热点密码/频段/上限与 CarPlay 自动退让；支持透明代理重定向、DNS 劫持、DNAT 端口转发、PF 活跃连接表、DNS/TLS SNI 实时监听，以及 `.pcap` 落盘与零落盘管道流抓包。
- **低功耗与多入口控制**：转发与 NAT 全程运行在内核态，可选模块默认关闭，并提供事件驱动的低电量守卫；同时提供 `iproute2` 风格的 `airgatectl`（支持 `--json`）、独立 `AirGate` 仪表盘 App、系统设置页与平台无关的 Unix Socket JSON-RPC 2.0 协议。

完整架构、协议规范与 Hook 冲突清单见 [ARCHITECTURE.md](ARCHITECTURE.md)、[docs/PROTOCOL.md](docs/PROTOCOL.md) 与 [docs/IOS_DRIVER.md](docs/IOS_DRIVER.md)。

---

# English

Turn a jailbroken iPhone into a programmable pocket network gateway and mini-router.

Stock iOS Personal Hotspot is locked to cellular data and exposes no client visibility, kernel tuning, or packet diagnostics. AirGate pairs an event-driven root daemon and kernel PF engine with minimal system hooks to unify Wi-Fi repeating, transparent VPN/proxy sharing, USB Ethernet routing, LAN gateway services, RF telemetry, and live packet capture behind one programmable control plane.

### Capabilities

- **Multi-Uplink Routing & Failover**: Route Personal Hotspot traffic through Wi-Fi, active VPN/proxy tunnels, USB Ethernet adapters, auto priority, or native cellular, with offline-cellular/Airplane Mode bypass, health-based failover, and multi-`utun` role separation.
- **USB Travel Router & L2 Bridging**: Automatically promote an attached USB Ethernet adapter as WAN in NAT or L2 bridge mode and restore on unplug; share Wi-Fi over USB, and inspect the `bridge100` L2 MAC learning table and IPv6 NDP neighbors.
- **LAN Gateway Services**: Opt-in local `.lan` DNS resolver with auto-synced static DHCP hostnames, IPv6 `/64` SLAAC passthrough with NDP proxy, cross-subnet mDNS/Bonjour reflector, NAT-PMP/PCP automatic port mapping, and VPN inbound subnet router.
- **XNU Kernel Tuning & Network Config**: Tune IPv4 TTL, bridge MSS clamping, TCP ECN, TCP Fast Open, and auto socket buffer caps; manage persistent static IPv4 routes, static ARP, interface MAC overrides, DHCP client settings, and hotspot static DHCP leases with one-click reset.
- **Wi-Fi & 5G/LTE RF Telemetry and Diagnostics**: Query on-demand Wi-Fi RSSI/noise/SNR/CCA/per-antenna/MCS/MIMO/AWDL and Dual-SIM 5G/LTE RSRP/SNR/band/cell telemetry, plus nearby AP/channel scan, Bonjour LAN browser, WAN egress/STUN NAT detector, Ping, Traceroute, and Wake-on-LAN.
- **Client Control, Traffic Debugging & Live PCAP**: Inspect connected clients by IP, MAC, DHCP hostname, OUI vendor, and live/session throughput; rename or PF-block clients, manage hotspot password/band/client cap and CarPlay yield; configure PF transparent redirects, DNS hijacking, DNAT forwarding, active PF states, DNS/TLS SNI snooping, `.pcap` capture, and zero-disk live pcap streaming.
- **Low-Power Design & Multi-Surface Control**: Kernel-space forwarding and NAT, opt-in heavy modules disabled by default, and an event-driven power guard; ships with `airgatectl` with `--json`, the standalone `AirGate` dashboard app, a Settings bundle, and a platform-neutral Unix socket JSON-RPC 2.0 protocol.

See [ARCHITECTURE.md](ARCHITECTURE.md), [docs/PROTOCOL.md](docs/PROTOCOL.md), and [docs/IOS_DRIVER.md](docs/IOS_DRIVER.md) for the full architecture, IPC protocol, and hook audit inventory.

---

## Build & CLI / 构建与命令行

```sh
# Build roothide package (iphoneos-arm64e)
THEOS=~/theos-roothide make clean package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=roothide

# Build rootless package (iphoneos-arm64)
THEOS=~/theos-roothide make clean package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=rootless

# Common CLI commands
airgatectl status
airgatectl --json status
airgatectl link list
airgatectl uplink wifi
airgatectl clients
airgatectl states --nat
airgatectl bridge show
airgatectl tuning show
airgatectl wifi radio
airgatectl cellular radio
airgatectl egress
airgatectl bonjour scan
airgatectl local-dns status
airgatectl ipv6 status
airgatectl natpmp status
airgatectl redirect set 192.168.2.10 8888 80,443
airgatectl capture start bridge100 60

# Live Wireshark streaming over SSH (zero disk writes on iPhone)
ssh -T root@<iphone-ip> "airgatectl capture stream bridge100" | wireshark -k -i -
```

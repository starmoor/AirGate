[English](#english)

# AirGate

把越狱 iPhone 变成可控的随身网络网关与迷你路由器。

原生 iOS 个人热点只能共享蜂窝流量，且缺乏客户端管理、内核调优与抓包调试能力。AirGate 通过事件驱动的后台守护进程、内核态 PF 转发引擎与极薄的系统 Hook，在不拖慢系统网络进程的前提下，把 Wi-Fi 中继、代理透明共享、USB 网卡桥接、射频遥测和实时抓包统一成一套可编程控制面。

### 核心能力

- **多源上游与自动故障切换**：将个人热点出口切至当前 Wi-Fi、活跃 VPN/代理网卡、USB 网卡、自动优先级或系统蜂窝默认；支持无蜂窝/飞行模式下开启中继与断网自动回落。
- **双向 USB 共享与二层桥接**：可将外接 USB 网卡转为 Wi-Fi 热点，或将手机 Wi-Fi 经 USB 共享给电脑；支持将 USB 网卡直接作为二层成员桥接进 `bridge100`，并查看二层 MAC 学习表与 IPv6 NDP 邻居。
- **XNU 内核网关调优**：按需调节 IPv4 TTL、网桥 MSS 钳制、TCP ECN、TCP Fast Open 与收发缓冲上限，查看内核转发与拥塞控制状态，并支持一键恢复系统默认值。
- **Wi-Fi 射频遥测与信道扫描**：按需读取主网卡 RSSI/底噪/信噪比、信道占用率、分天线信号、协商速率、MCS/MIMO/保护间隔与 AWDL 状态，并扫描周边 AP 与信道拥挤度。
- **按需客户端监控与无线管理**：查看接入设备的 IP、MAC、主机名、厂商与实时/累计流量，支持别名标记、单设备 PF 封禁、热点密码修改、2.4/5 GHz 频段切换、连接数上限与无客户端自动关闭。
- **开发调试重定向与实时流式抓包**：支持内核 PF 透明流量重定向、DNS 劫持、DNAT 端口转发、活跃连接表查询、按需 DNS 查询监听，以及 `.pcap` 落盘抓包与零落盘实时 pcap 管道流。
- **多入口与模块集成**：提供 `iproute2` 风格的 `airgatectl` 命令行、`AirGate` 独立仪表盘 App、独立系统设置页，以及平台无关的 Unix Socket JSON-RPC 2.0 协议，便于外部编排工具集成与未来 Android 移植。

### 低功耗与架构原则

- 转发与 NAT 全程运行在内核态，热点未开启时后台零轮询。
- 流量统计、故障切换、透明重定向、DNS 监听与抓包均为独立可选开关，默认关闭。
- 完整架构、协议规范与 Hook 冲突清单见 [ARCHITECTURE.md](ARCHITECTURE.md)、[docs/PROTOCOL.md](docs/PROTOCOL.md) 与 [docs/IOS_DRIVER.md](docs/IOS_DRIVER.md)。

---

# English

Turn a jailbroken iPhone into a programmable pocket network gateway and mini-router.

Stock iOS Personal Hotspot is locked to cellular data and exposes no client visibility, kernel tuning, or packet diagnostics. AirGate pairs an event-driven root daemon and kernel PF engine with minimal system hooks to unify Wi-Fi repeating, transparent VPN/proxy sharing, USB Ethernet bridging, RF telemetry, and live packet capture behind one programmable control plane.

### Capabilities

- **Multi-Uplink Routing & Failover**: Route Personal Hotspot traffic through Wi-Fi, active VPN/proxy tunnel interfaces, USB Ethernet adapters, auto priority, or native cellular, with optional offline-cellular bypass and health-based failover.
- **Bidirectional USB Tethering & L2 Bridging**: Share a USB Ethernet adapter over Wi-Fi hotspot or share Wi-Fi over USB; attach secondary USB Ethernet interfaces directly to `bridge100` as L2 members and inspect the L2 MAC learning table and IPv6 NDP neighbors.
- **XNU Kernel Gateway Tuning**: Tune IPv4 TTL, bridge MSS clamping, TCP ECN, TCP Fast Open, and auto socket buffer caps on demand, inspect kernel forwarding and congestion control stats, and restore original system defaults in one call.
- **Wi-Fi RF Telemetry & Channel Scanner**: Query on-demand RSSI/noise/SNR, CCA busy percentage, per-antenna RSSI, Tx/Rx link rates, MCS/MIMO/guard interval, and AWDL status, plus scan nearby APs and per-channel congestion.
- **Opt-In Client Telemetry & Hotspot Radio Controls**: Inspect connected clients by IP, MAC, DHCP hostname, OUI vendor, and live/session throughput; rename or PF-block clients, update hotspot password, toggle 2.4/5 GHz band, cap max clients, and set idle auto-off timers.
- **Developer Redirect, PF States & Live PCAP Streaming**: Configure kernel PF transparent redirects, DNS hijacking, and DNAT port forwarding; inspect active PF NAT states, snoop DNS queries, record `.pcap` files, or stream raw live pcap frames directly to Wireshark/tcpdump with zero disk writes.
- **CLI, UI & External Integration**: Ships with an `iproute2`-style `airgatectl` CLI supporting `--json`, a standalone `AirGate` dashboard app, a Settings bundle, and a platform-neutral Unix socket JSON-RPC 2.0 protocol ready for external orchestrators and future Android ports.

### Architecture & Efficiency

- All forwarding and NAT stay in the XNU kernel data plane; the daemon performs zero background polling when idle.
- Telemetry, failover, transparent redirect, DNS snooping, and packet capture are strictly opt-in and disabled by default.
- See [ARCHITECTURE.md](ARCHITECTURE.md), [docs/PROTOCOL.md](docs/PROTOCOL.md), and [docs/IOS_DRIVER.md](docs/IOS_DRIVER.md) for the full architecture, IPC protocol, and hook audit inventory.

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
airgatectl wifi scan
airgatectl redirect set 192.168.2.10 8888 80,443
airgatectl capture start bridge100 60

# Live Wireshark streaming over SSH (zero disk writes on iPhone)
ssh -T root@<iphone-ip> "airgatectl capture stream bridge100" | wireshark -k -i -
```

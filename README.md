[English](#english)

# AirGate

把越狱 iPhone 变成可控的随身网络网关与迷你路由器。

原生 iOS 开启个人热点只能共享蜂窝流量，且缺乏客户端管理与调试能力。AirGate 通过事件驱动的后台守护进程、内核态 PF 转发引擎与极薄的系统 Hook，在不拖慢系统网络进程的前提下，把 Wi-Fi 中继、代理透明共享、USB 网卡互转和开发抓包重定向统一成一套可编程接口。

### 核心能力

- **多源上游切换**：支持将个人热点出口切至当前 Wi-Fi（中继）、活跃 VPN/代理网卡、USB 网卡、自动选择或系统蜂窝默认；支持无蜂窝/飞行模式下开启中继。
- **双向 USB 共享**：可将外接 USB 网卡转为 Wi-Fi 热点，也可将手机 Wi-Fi 经 USB 共享给电脑。
- **按需客户端监控**：读取接入设备的 IP、MAC、主机名并支持单设备 PF 封禁；实时网速与流量统计默认关闭，按需开启以保持零后台轮询。
- **开发调试重定向与抓包**：基于内核 PF 透明重定向热点流量至外部或本地调试代理（无需在下游设备配置代理），并提供带超时与体积上限的按需 BPF `.pcap` 抓包。
- **多入口与模块集成**：提供 `airgatectl` 命令行（支持 `--json`）、独立设置页、可选独立 App，以及平台无关的 Unix Socket JSON-RPC 2.0 协议，方便 Axon 等外部工具直接调用与未来 Android 移植。

### 低功耗与架构原则

- 转发与 NAT 全程运行在内核态，热点未开启时后台零轮询。
- 流量统计、透明重定向与原始抓包均为独立可选开关，默认关闭。
- 完整架构、协议规范与 iOS/Android 驱动映射见 [ARCHITECTURE.md](ARCHITECTURE.md)、[docs/PROTOCOL.md](docs/PROTOCOL.md) 与 [docs/IOS_DRIVER.md](docs/IOS_DRIVER.md)。

---

# English

Turn a jailbroken iPhone into a programmable pocket network gateway and mini-router.

Stock iOS Personal Hotspot is locked to cellular data and offers no client visibility or debugging controls. AirGate pairs an event-driven root daemon and kernel PF rules with minimal system hooks to provide Wi-Fi repeating, transparent VPN/proxy sharing, USB Ethernet bridging, and on-demand traffic inspection through one unified control plane.

### Capabilities

- **Multi-Uplink Routing**: Route Personal Hotspot traffic through Wi-Fi (repeater), active VPN/proxy tunnel interfaces, USB Ethernet adapters, auto priority, or native cellular, with optional offline-cellular bypass.
- **Bidirectional USB Bridging**: Share a USB Ethernet adapter over Wi-Fi hotspot, or share Wi-Fi to a host computer over USB tethering.
- **Opt-In Client Telemetry & Firewall**: Inspect connected clients by IP, MAC, and DHCP hostname, block individual client IPs via PF, and optionally sample live throughput and session bytes.
- **Developer Traffic Redirect & Capture**: Transparently redirect hotspot ports via kernel PF to an external or local debugging proxy with zero client configuration, plus on-demand BPF `.pcap` capture with automatic timeout and size caps.
- **CLI, UI & External Integration**: Includes `airgatectl` (`--json` supported), a standalone Settings panel, an optional standalone dashboard app, and a platform-neutral Unix socket JSON-RPC 2.0 protocol designed for external orchestrators and future Android ports.

### Architecture & Efficiency

- All forwarding and NAT stay in the kernel data plane; the daemon performs zero background polling when idle.
- Telemetry, transparent redirect, and packet capture are strictly opt-in and disabled by default.
- See [ARCHITECTURE.md](ARCHITECTURE.md), [docs/PROTOCOL.md](docs/PROTOCOL.md), and [docs/IOS_DRIVER.md](docs/IOS_DRIVER.md) for the full design and Android porting map.

---

## Build & CLI / 构建与命令行

```sh
# Build roothide package
THEOS=~/theos-roothide make package THEOS_PACKAGE_SCHEME=roothide

# Common CLI commands
airgatectl status
airgatectl --json status
airgatectl interfaces
airgatectl uplink wifi
airgatectl uplink vpn
airgatectl clients
airgatectl telemetry on
airgatectl block 172.20.10.4
airgatectl redirect set 192.168.2.10 8888 80,443
airgatectl capture start bridge100 60
```

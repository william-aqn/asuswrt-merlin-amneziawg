# AmneziaWG for Asuswrt-Merlin

![logo](assets/logo.png)


[[русский]](README.md) [[english]](README_EN.md)

💬 Discussion & help — [community Telegram chat](https://t.me/asusxray/26094)

A DPI-bypassing VPN **client and server** based on [AmneziaWG](https://github.com/amnezia-vpn/amneziawg-go) with a web UI for ASUS routers running [Asuswrt-Merlin](https://www.asuswrt-merlin.net/) firmware. Client — per-device policy routing and selective GeoIP/GeoSite routing. Server — inbound connections to your home from anywhere in the world via a QR code, with the same obfuscation. Both roles run simultaneously.

Fully userspace implementation -- no kernel module required, works on any kernel version.

**Protocol: AmneziaWG 3.1** (daemon `amneziawg-go v3.1.20260828` since addon 1.5.25; 3.1 since 1.5.20; 3.0 since 1.5.9, first shipped in 1.5.0). All 1.5/2.0 obfuscation params are supported (`Jc/Jmin/Jmax`, `S1-S4`, `H1-H4`, `I1-I5`), the 3.0 ones: `HeaderProtectionKey` (packet-header encryption with a shared key), `ContentPaddingAddition` and the configurable timings `RekeyAfterTime` / `RekeyTimeout` / `RejectAfterTime` / `KeepaliveTimeout` / `MaxHandshakeAttempts`, — and the new 3.1 ones: `RandomTrailers` (a random tail on handshake packets — size obfuscation; symmetric, must match on both sides) and `DisableCookies` (never send cookie replies — a DPI-visible message). Range params accept either a single number or `lo-hi`; so does `PersistentKeepalive`. Existing 2.0/3.0 configs keep working unchanged. Works on every supported architecture, the `armv7-2.6` package for old ARM32 routers on 2.6.3x kernels included — verified on a real RT-AC66U_B1 (kernel 2.6.36.4).

> **About:** originally a fork of [r0otx/asuswrt-merlin-amneziawg](https://github.com/r0otx/asuswrt-merlin-amneziawg), but the project has changed substantially since forking and is now maintained independently. Thanks to r0otx for the excellent foundation.

<details>
    <summary>Supported devices</summary>

All aarch64 (ARM64) routers running Asuswrt-Merlin (`384.15` or later, `3006.x`) with Entware installed:

- GT-AX11000
- GT-AXE11000
- GT-AX6000
- RT-AX86U
- RT-AX86U Pro
- RT-AX88U
- RT-AX88U Pro
- RT-AX58U
- RT-AX56U
- TUF-AX5400

Other aarch64 Merlin routers should also work.

</details>

![widget](assets/widget.png)

<details>
<summary>Admin page screenshot</summary>

![screenshot](assets/screenshot.png)

</details>

<details>
<summary>Traffic Analyzer screenshot</summary>

![analyse](assets/analyse.png)

</details>

<details>
<summary>Server admin page screenshot</summary>

![screenshot-server](assets/screenshot_server.png)

</details>

## Changelog

See [CHANGELOG.md](CHANGELOG.md) for the full changelog (in Russian).

## Features

- **AmneziaWG 3.0 protocol** -- WireGuard with DPI obfuscation: Jc, Jmin, Jmax, S1-S4, H1-H4, long I1-I5 (AWG 2.x) + the 3.0 params — header protection (header encryption with a shared key), ContentPaddingAddition and configurable timings
- **Userspace daemon** -- based on [amneziawg-go](https://github.com/amnezia-vpn/amneziawg-go), no kernel module; runs even on old ARM32 routers with 2.6.x kernels (RT-AC68U) — a dedicated legacy daemon build ships for them
- **Web UI** -- ROG-styled addon page (VPN > AmneziaWG), **bilingual RU/EN** (follows the firmware language), plus a **status widget in the header** of every router page with quick tunnel start/stop
- **Config import** -- upload a `.conf` file exported from the Amnezia VPN client
- **Per-device routing** -- a policy per device: `VPN: all traffic`, any geo policy, `Direct`
- **Server mode** -- the router accepts inbound AmneziaWG connections: reach your home network and the internet through your home from a phone/laptop anywhere, fully obfuscated (works where plain WireGuard is DPI-blocked). A dedicated **VPN > AmneziaWG Server** page: peer management, key + **QR generation right in the browser**, per-peer routing policy (including the **double hop** — peer traffic exits through the client tunnel), smart coexistence with Xray/XRAYUI. Client and server run simultaneously (see [Server mode](#server-mode--inbound-connections-v130))
- **Multiple geo policies** -- independent geo policies as tabs (up to 8); each with its own GeoIP / GeoSite / GeoCustom / Antifilter set, chosen per device. Identical lists download once into a shared pool
- **Policy mode** -- *include* (only the lists go via VPN) or *exclude* (everything goes via VPN **except** the lists)
- **Pointwise exclusions** -- own domains/IPs/files/URLs carved out of a policy (or, in exclude mode, carved back in)
- **Blocking (blackhole)** -- lists that open on no device at home: ads and trackers, adult sites, your own domains and subnets, lists by link (since 1.5.33, see [Blocking](#blocking-blackhole))
- **GeoIP service routing** -- IP ranges for Telegram, Google, Netflix, Twitter, etc. via [Loyalsoldier/geoip](https://github.com/Loyalsoldier/geoip)
- **GeoSite domain routing** -- domain lists via [v2fly/domain-list-community](https://github.com/v2fly/domain-list-community) + dnsmasq ipset
- **Geo Antifilter** -- ready-made lists of resources blocked in Russia via [antifilter.download](https://antifilter.download/)
- **GeoCustom — own entries** -- manual domains, CIDR subnets, own files and URL sources
- **Traffic analyzer** -- per device, see which domains/connections go via VPN, which go direct and which are blocked; one button sends what you tick (domains, addresses, whole subnets) to the lists of a policy, to its pointwise exclusions or to the block lists (see [Traffic analysis](#traffic-analysis))
- **DNS interception** -- forces DNS through dnsmasq, blocks DoH/DoT for reliable geo routing
- **DNS via tunnel** -- optionally the whole LAN resolves through the config's DNS servers inside the tunnel (provider-internal resolvers like `100.64.0.1` work too); ISP DNS poisoning is out of the picture, and the firmware DNS returns automatically when the tunnel goes down
- **Kill switch** -- optional fail-closed mode: if the tunnel dies unexpectedly (daemon crash), traffic of VPN-policied devices is blocked instead of leaking to the WAN in the clear
- **WebRTC leak protection** -- optional, for devices with a geo policy: the WebRTC connections that tell a site your provider's address go through the tunnel or are blocked (since 1.5.31, details and limits in the [FAQ](#faq))
- **Compatibility mode** -- peaceful coexistence with co-resident DPI tools (zapret/zapret2, xray/XRAYUI, b4): auto-detection, operation without the `:53` intercept, a dedicated routing table that never collides with theirs
- **Priority over Xray** -- while XRAYUI runs in "redirect all traffic" mode, devices with a **VPN: all traffic** policy or an include-mode geo policy automatically get priority into the tunnel **ahead of Xray** (an `AWG_PRIO` chain at the top of PREROUTING, since 1.3.12); the rest of the LAN — and an exclude-mode "Direct by lists" geo policy — keeps using Xray, and Xray's own rules are left untouched
- **Self-healing** -- a post-start health check (ping/TCP/handshake through the tunnel) with auto-rollback of a dead tunnel, a 5-minute watchdog (revives a fallen tunnel, repairs rules after firewall restarts), and a deadman guard against losing the LAN
- **Conflict warnings** -- on-page banners: co-resident DPI/proxy tools (zapret/b4), Xray/XRAYUI (a two-mode banner with a "Stop Xray" button + a peer-subnet coverage guard), the firmware's own VPN client (wgc/VPN Fusion), hardware CTF acceleration on old Broadcom (one-click "disable & reboot"), a private/CGNAT WAN address and a busy port for the server, domain Geo without DNS interception, a foreign match-all dnsmasq rule
- **In-app updates** -- one-click check & install of new versions (via jsDelivr when GitHub is blocked), installing a specific version (rollback); a local `.ipk` installs over SSH (`S99amneziawg install_ipk`, see «CLI management») — the firmware does not let a page upload a package; the changelog is shown before updating
- **Diagnostics** -- a page button collects a full report for troubleshooting (platform, binaries, routing, rules, dnsmasq, geo, logs) with keys automatically redacted
- **MSS clamping** -- automatic TCP MSS fix for tunnel traffic
- **Auto-update** -- daily cron for geo list refresh

## Requirements

- [Asuswrt-Merlin firmware](https://www.asuswrt-merlin.net/download) (`384.15` or later, `3006.x`)
- [Entware](https://github.com/Entware/Entware/wiki/Install-on-Asus-stock-firmware) installed (use [amtm](https://diversion.ch/amtm.html) to install)
- SSH access to the router
- For **client mode**: an AmneziaWG server to connect to — a VPN provider config or self-hosted (one-command install: [amneziawg-installer](https://github.com/bivlked/amneziawg-installer))
- For **server mode**: a public (white) IP on the WAN — or a UDP port forward on the upstream router (inbound connections won't reach you behind CGNAT; the page warns about it)

## Installation

### Quick install (one command)

```shell
curl -sfL https://raw.githubusercontent.com/william-aqn/asuswrt-merlin-amneziawg/main/install-online.sh | sh
```

The script auto-detects the router architecture, downloads the matching package from the latest release and installs it.

**If GitHub is blocked:** install via the jsDelivr mirror —

```shell
curl -sfL https://cdn.jsdelivr.net/gh/william-aqn/asuswrt-merlin-amneziawg@main/install-online.sh | sh
```

The script downloads the `.ipk` through mirror proxies. The SHA256 checksum is verified whenever the GitHub API is reachable; with GitHub fully blocked the check is skipped (jsDelivr serves only repository files and cannot attest release-asset hashes).

### From an .ipk package

Copy the package to the router and install:

```shell
scp amneziawg_1.0.0-1_aarch64-3.10.ipk admin@<router-ip>:/tmp/
```

```shell
ssh admin@<router-ip>
opkg install /tmp/amneziawg_1.0.0-1_aarch64-3.10.ipk
```

### Manual install

The project is fully **userspace**: the `amneziawg-go` daemon + the `awg` tool, no custom kernel module (only the stock `tun` is needed). For a clean install the easiest path is to build the `.ipk` (`./build-ipk.sh`) and install it via `opkg` (see "From an .ipk package") — the package lays out the binaries in `/opt/amneziawg`, the addon in `/jffs/addons/amneziawg`, creates the `S99amneziawg` init script and registers the pages.

To quickly update **only the addon** (backend scripts and web pages) without rebuilding binaries — copy the files straight into `/jffs/addons/amneziawg/` and restart:

```shell
scp addon/amneziawg.sh addon/amneziawg_page.asp addon/amneziawg_widget.js \
    addon/amneziawg_server.sh addon/amneziawg_server_page.asp addon/awg_qr.js \
    admin@<router-ip>:/jffs/addons/amneziawg/
ssh admin@<router-ip>
/jffs/addons/amneziawg/amneziawg.sh install_page    # re-register the pages in the router menu
/jffs/addons/amneziawg/amneziawg.sh restart          # restart the client tunnel with the new code
/jffs/addons/amneziawg/amneziawg_server.sh restart   # (if the server is running) restart it too
```

> GUI SCP clients: [WinSCP](https://winscp.net/eng/download.php) for Windows, [MacSCP](https://www.macscp.co/) for macOS.

### After installation

1. Log out and back into the router web UI
2. **Client** (internet through an external VPN): **VPN > AmneziaWG** → **Import Config** → upload the `.conf` from the Amnezia VPN client → **Apply**
3. **Server** (inbound connections to your home): **VPN > AmneziaWG Server** → **Generate** the keys → add a peer → **Apply** → **Start server** → scan the QR with the AmneziaWG app

The roles are independent: use either one alone or both at once.

## Usage

### Quick start (client)

1. Export a config from the Amnezia VPN client (a `.conf` file)
2. In the router UI: **VPN > AmneziaWG > Import Config** -- upload the file
3. Click **Apply** -- the tunnel starts automatically
4. Add devices under **Device Rules** with the policy you want

Inbound connections (reaching your home from your own devices) are configured separately — see [Server mode](#server-mode--inbound-connections-v130).

### Routing policies

In Device Rules every device gets a policy:

| Policy | Description |
|--------|-------------|
| **VPN: all traffic** | All the device's traffic goes via VPN |
| **VPN: \<geo policy name\>** | Routing by the chosen geo policy (see below). There are as many of these entries as geo policies you created |
| **Direct** | The device bypasses the VPN |

Instead of the address of a device you can enter a whole subnet, for example `192.168.101.0/24` for the guest network (for "VPN: all traffic" and "Direct" since version 1.5.35). If a device of that subnet has a row of its own, that one counts.

### Geo policies (tabs)

There can be several geo policies (up to 8) — they live in **tabs** (the "+ Add geo policy" button). Each tab has its own independent source set: **GeoIP**, **GeoSite**, **GeoCustom** (own domains/IPs/files/URLs) and **Geo Antifilter**. Which device uses which policy is chosen in Device Rules.

All policies feed **one** tunnel — only *which* destinations enter it differs (each policy has its own `ipset`). Identical lists across policies are downloaded and stored **once** (a shared pool); each policy's tunnel gets only what that policy selected. On low-memory routers the total `ipset` budget is split between policies so memory can't be exhausted.

**Policy mode** — a switch at the top of the tab:

| Mode | Behavior |
|------|----------|
| **VPN by lists** (include) | Only matches from the lists go into the tunnel; the rest goes direct |
| **Direct by lists** (exclude) | The other way around: all the device's traffic goes into the tunnel, **except** what's in the lists |

> Exclude mode pulls nearly all traffic into the tunnel (like "all traffic", with carve-outs) — keep that in mind when coexisting with zapret/Xray/b4.

**Pointwise exclusions** — a block at the end of the tab (own domains/IPs/subnets/files/URLs). Its entries behave as exceptions respecting the mode: in include mode they go **direct** (carved out of the VPN), in exclude mode — **into the VPN**. Handy when a large list (e.g. a GeoSite category) drags in too much. [Traffic analysis](#traffic-analysis) shows which domains and addresses to exclude, and adds them with one button.

### GeoIP Service Lists

Enter comma-separated service names to route their IP ranges via VPN:

```
telegram,google,facebook,twitter,netflix,cloudflare
```

These work by IP -- independent of DNS, ideal for Telegram and other apps that connect directly by IP.

### GeoSite Service Lists

Enter service names for domain-based routing via dnsmasq:

```
youtube,google,discord,netflix,spotify,instagram
```

Requires devices to use the router as their DNS server. For iPhone: **Settings > Wi-Fi > (i) > DNS > Manual > router IP only**.

### Geo Antifilter

Ready-made lists of resources blocked in Russia from [antifilter.download](https://antifilter.download/). Tick the ones you need — the IP lists are loaded into this geo policy's ipset (alongside GeoIP) and routed via VPN:

- **allyouneed** (~15K) -- all the needed subnets (= `ipsum` + `subnet`); the recommended pick
- **community** (~900) -- community-maintained subnets
- **ipsum** / **subnet** / **ip** (~48K) -- alternative slices, heavily overlapping with `allyouneed`
- **ipresolve** (~154K) -- IPs from DNS resolution; a very large list
- **community domains** (~485) -- a small domain list → dnsmasq

The full `domains.lst` (1.4M domains / 27 MB) is deliberately not offered — it is too large for dnsmasq on a router. These update with the same **Update Now** button and the same auto-update as the other geo lists.

### GeoCustom — own entries

- **Own domains** -- domains comma- or newline-separated (e.g. `example.com,service.org`), subdomains included
- **Own IPs / subnets** -- IP/CIDR comma-separated (e.g. `8.8.8.8,1.1.1.0/24`)
- **Own files** -- named lists you can paste/edit right in the UI or upload from a file (domain → DNS, IP/subnet → ipset; `#` lines are comments)
- **URL sources** -- links to downloadable lists of the same format

The same fields exist in the **"Pointwise exclusions"** block — but there they act as exceptions (see [Geo policies](#geo-policies-tabs)).

A list by link may also be a hosts file, a dnsmasq list or an AdBlock / AdGuard filter: of a filter only the rules for a whole domain are taken (`||site.com^`).

### Traffic analysis

Open the analysis with the icon next to a device in Device Rules, press "Start" and open the site or the app on that device. The table fills with the names the device asks for (the DNS tag) and with its connections; next to each stands where it goes and who owns the address. "No DNS answer" and "No address" (there is no such name) mean that the site opens neither through the VPN nor past it.

Tick the rows you need, choose a geo policy and press a button. The addon works out from the policy's mode which list the entry belongs to:

| Button | Policy "Route the lists via VPN" | Policy "Lists go direct, everything else via VPN" |
|--------|----------------------------------|---------------------------------------------------|
| **Via VPN** | the policy's lists (GeoCustom) | "Pointwise exclusions" |
| **Direct** | "Pointwise exclusions" | the policy's lists (GeoCustom) |
| **Block** | [Blocking](#blocking-blackhole) — for all devices at home, no policy needed | the same |

**Subnets.** A click on an owner takes the subnet that holds this address. "Take their subnets instead" does the same for all ticked rows, "Take all networks of this owner" takes every network of the same autonomous system, its number (AS…) is on the button. A long list goes in as a link, and the router downloads it itself. Big companies, Google for example, have several such systems: click the owner of the other addresses too. Your browser looks up subnets and owners at outside services: ipwho.is, RIPE, jsDelivr (GitHub if it does not answer).

Nothing changes until "Apply". Example: a bank's app does not work through the VPN — tick its domains in the analysis, press "Direct", close the window and press "Apply". Lists do not affect a device with "VPN: all traffic": first give it a geo policy with the mode "Lists go direct, everything else via VPN".

### Blocking (blackhole)

The section "Blocking (blackhole) — for all devices" stands below the geo policies (since 1.5.33). Sites and addresses from its lists do not open **on any device at home**, whatever its policy.

| Field | What goes in |
|-------|--------------|
| **GeoSite service lists** | categories of domains: ads and trackers — `category-ads-all`, adult sites — `category-porn`, telemetry — `category-telemetry` |
| **Custom domains** | blocked together with their subdomains |
| **Custom IPs / subnets** | everything that runs on such an address is blocked with it |
| **GeoIP service lists** | the same for whole services; country codes, `google` or `cloudflare` take lots of ordinary sites with them |
| **URL sources** | a plain list, a hosts file or an AdBlock / AdGuard filter |
| **Never block** | domains, IPs and subnets that stay open even if they are on the lists above |
| **Pause** | block nothing for now, keep the lists |

For a blocked domain the router's DNS answers that there is no such name, and connections to blocked addresses are refused at once, so pages do not hang waiting. The heading of the section shows how many domains and ranges are in force now.

**A site broke?** Open the traffic analysis of your device, press "Start" and open the site. Tick the rows marked "Blocked", press "Unblock", close the window and press "Apply". It is these rows that matter: most of the time a site breaks because of somebody else's domain that it loads.

Good to know:

- Blocking works **while the VPN is on**. While it is stopped, restarting or switching profiles, everything opens.
- It holds for the whole network at once: the router's DNS answers every device the same. Rules for single devices are what AdGuard Home, for example, can do.
- Domains are blocked by the router's DNS. Switch off "Private DNS" on Android and "Secure DNS" in the browser: with a DNS of its own a device gets around the blocking, and with DNS interception on, an Android phone may even lose the internet. In compatibility mode (no DNS interception) it is easiest to get around. This is no parental control.
- If AdGuard Home runs on the router, block domains there: the devices ask it. In the guest networks of 3006 firmware only the blocking of addresses works.
- Addresses are blocked over IPv4 only. The addresses of blocked domains are not blocked: thousands of sites run on one address, and a list of ads would take ordinary ones with it.
- Ads inside YouTube videos and social feeds stay: they come from the same addresses as the content.
- Big lists are limited by the router's memory: up to 20,000 domains with 256 MB, up to 100,000 with 512 MB, up to 250,000 with 1 GB and more. On firmware with strict memory accounting (gnuton 388.11, for example) it is up to 20,000 with 512 MB and up to 100,000 with 1 GB and more, with an old dnsmasq (before 2.86) up to 5,000 on any router. The section says so when not all domains fit; for addresses the log does. "Custom domains" always count. With lists of that size "Apply" may take up to a minute.

### Server mode — inbound connections (v1.3.0)

The router can act not only as a client but also as an **AmneziaWG server**: a device (phone, laptop, another router) connects to your home from anywhere — gets access to the home network (NAS, cameras, RDP) and, optionally, reaches the internet through your home. All with AmneziaWG obfuscation, so it gets through where plain WireGuard is DPI-blocked. Target clients — the official **AmneziaWG** apps (Android/iOS/Windows/macOS). The 3.0 params (header protection included) are written into peer configs and QR codes — those need an AmneziaWG 3.0 capable client.

A dedicated **VPN > AmneziaWG Server** page (the client part is untouched; both roles can stay enabled at the same time):

- **Setup** — **Generate** the server key pair, port (default `51821`, so it doesn't collide with the firmware's built-in WG server), tunnel subnet (default `10.9.0.0/24`), MTU. Obfuscation parameters (`Jc/Jmin/Jmax/S1/S2/H1-H4`, a "Generate random" button) + advanced `I1-I5` signature packets for AWG 2.x (also with a "Generate" button — a unique random signature that camouflages the flow; embedded into every peer config).
- **Peers** — a device table: name, auto-assigned IP, on/off, **routing policy** (`Direct` / `VPN: all traffic` / any geo policy), **tunnel scope** (all traffic or home network only). Curve25519 key pairs and PSKs are generated **right in the browser**. Clicking **Apply** saves peer private keys and PSKs on the router in `/jffs/addons/custom_settings.txt`, so QR codes can be shown and configs downloaded again. The trust model assumes the router administrator has access to these keys.
- **Config hand-out** — per peer: a **QR code** (own generator, no external CDNs; scanned by the AmneziaWG app), `.conf` download, copy to clipboard.
- **Per-peer policy (double hop)** — a peer can get the same policy as a LAN device: with `VPN: all traffic` the peer's traffic exits through the **client** tunnel (phone → home → external VPN). Runs on top of the same policy engine. The rules live and die with the client tunnel's firewall: while the client tunnel is down, peer traffic goes straight to the WAN (fail-open; a yellow banner warns about it).
- **DNS for peers** — the router's dnsmasq by default (home device names and domain Geo work), or custom servers.
- **NAT to LAN** (on by default) — peers appear to LAN machines as the router itself, which cures the Windows firewall's silence toward a "foreign subnet".
- **Warnings** — banners for a private/CGNAT WAN address (the server won't take inbound connections — you need a public IP or a port forward), for a port collision with the firmware's built-in WG server, and about Xray/XRAYUI coexistence (see below).

**Coexistence with Xray / XRAYUI** (verified on a live router running both):

- **XRAYUI in "redirect all" mode + peers on "Direct" is a valid working setup.** XRAYUI picks up the peer subnet by itself (adds the same TPROXY rules for it as for the LAN), so peer traffic automatically flows **through Xray** (DPI bypass), and non-proxied destinations go straight to the WAN. The page shows a yellow info banner.
- **The double hop while Xray runs — via the «bypass Xray» checkbox**: Xray grabs traffic ahead of AmneziaWG's rules (ip-rule 19 vs 99), so a peer with a VPN policy **without** that checkbox falls through to Xray instead of the client tunnel — the page flags this with a red banner. Options: turn on «bypass Xray» for the peer (double hop on top of a running Xray, see below), or leave the peer on "Direct" (it flows through Xray), or stop Xray with the button in the banner. (For LAN devices this priority is automatic — the `AWG_PRIO` chain, 1.3.12; for peers it is deliberately left to the «bypass Xray» toggle.)
- **Coverage guard**: if Xray is running but its capture rules do not include the peer subnet (usually XRAYUI started before this server did) — peer traffic bypasses Xray straight to the WAN, with no DPI bypass. The addon notices (log + yellow banner) and names the fix: restart XRAYUI (it picks up existing interfaces at start) or add the subnet to its settings.
- **«Bypass Xray» option (per-peer, off by default)**: if you want the actual double hop through the client tunnel rather than proxying via Xray — a peer with a VPN policy gets a «bypass Xray» checkbox. It inserts a rule ahead of Xray's capture, steering that peer's traffic into awg0 (the client tunnel must be up). Other peers keep going through Xray. Xray keeps running and is not reconfigured.

CLI: `/opt/etc/init.d/S99amneziawg server {start|stop|status|restart|diag}`. Autostart after reboot is a **separate toggle, off by default** (a server that opens a WAN port must never come up on its own).

## Building from source

### Prerequisites

- Docker Desktop
- Go (a recent stable; the `armv7-2.6` package additionally needs the Go 1.23 toolchain — see below)
- GNU tar (`brew install gnu-tar` on macOS)

### Building amneziawg-go (the userspace daemon)

> **The daemon is built from our fork [`william-aqn/amneziawg-go`](https://github.com/william-aqn/amneziawg-go), not from upstream.** The reason is two router-critical fixes not yet accepted upstream (while the PRs are pending, the build comes from the fork):
> - **[PR #152](https://github.com/amnezia-vpn/amneziawg-go/pull/152)** — a bounded buffer pool (`PreallocatedBuffersPerPool`) adjustable via the `WG_PREALLOCATED_BUFFERS_PER_POOL` environment variable: the cure for `runtime: out of memory` under load. The build default is 1024 and the cap deliberately applies on **all** routers: it is flow control — without it a slow egress leg balloons the daemon's heap into an OOM even on 2GB boxes (field case, 1.3.13→1.3.14). The addon never raises it; since 1.5.22 it lowers it on memory-constrained boxes (512–1024, scaled from GOMEMLIMIT); `0` (unbounded) is for manual experiments only;
> - **[PR #153](https://github.com/amnezia-vpn/amneziawg-go/pull/153)** — a `sendmmsg`/`recvmmsg` → per-packet `sendmsg`/`recvmsg` fallback on `ENOSYS`: without it, on Linux kernels < 3.0 (RT-AC68U / 2.6.36) the daemon cannot send a single packet and the tunnel passes no traffic.
>
> The fork's former third patch — S4-padded keepalive classification (our [PR #161](https://github.com/amnezia-vpn/amneziawg-go/pull/161): with `S4 > 0` every keepalive counted as data and re-handshaked an idle tunnel roughly every 15 seconds) — **was fixed by upstream itself** in `v3.0.20260805` (an `isKeepalive` flag), so the 3.1 branch no longer carries our version.
>
> The fork branch **`router-build-v31`** = the `v3.1.20260828` tag (AmneziaWG 3.1; never `.12`/`.13` — a typo in `SendHandshakeCookie` there panics the daemon when `RandomTrailers` is on) + three patches as separate commits. The build takes its snapshot tag `router-build-v31-<addon version that first shipped it>` (the branch is rewritten on every upstream bump; the tag keeps each release's build reproducible) and checks that it really sits on `AWG_GO_TAG`; **every** package is built from it, but since 1.5.9 the legacy `armv7-2.6` package has **its own pins** (`AWG_GO_*_LEGACY`) so the Go downgrade lives only in its build step. The `router-build-v3` (tag `v3.0.3`, AmneziaWG 3.0) and `router-build` (tag `v0.2.19`, AmneziaWG 2.0) branches are parked fallbacks. **Once the PRs are merged upstream**, the build returns to `amnezia-vpn/amneziawg-go` — in `.github/workflows/release.yml` point `AWG_GO_REPO` at upstream and set both `AWG_GO_TAG` and `AWG_GO_REF` to the upstream release tag that contains the fixes (the base check requires the ref to sit exactly on `AWG_GO_TAG`); same for the `AWG_GO_*_LEGACY` pins, and drop the fork-patch asserts.

```shell
git clone --depth 1 --branch router-build-v31-1.5.25 https://github.com/william-aqn/amneziawg-go.git
cd amneziawg-go

# ARM64 (aarch64-3.10) — GT-AX11000, RT-AX86U, RT-AX88U
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -ldflags="-s -w" -o ../output/amneziawg-go

# ARM32 (armv7-3.2) — RT-AX56U, RT-AX58U, newer HND routers
CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 go build -ldflags="-s -w" -o ../output/amneziawg-go-arm
```

**ARM32 `armv7-2.6` (RT-AC68U, RT-AC66U and other 2.6.36-kernel routers) is built differently.** Go ≥ 1.24 supports only Linux kernels ≥ 3.2 — a regular build dies silently right after start on such a router. So the daemon for this package is built with the **Go 1.23** toolchain (supports kernels since 2.6.32), with dependencies rolled back to 1.23-compatible versions:

```shell
go get golang.org/x/sys@v0.35.0 golang.org/x/net@v0.43.0 golang.org/x/crypto@v0.41.0
go mod edit -go=1.23.0 -toolchain=none
GOTOOLCHAIN=go1.23.12 CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=5 \
  go build -ldflags="-s -w" -o ../output/amneziawg-go-arm5
```

The canonical commands (including the version patch so `--version` reports `v3.1.20260828-awg3-awg31-legacy26-poolcfg-smfix`, and the hard asserts that every patch is present) live in `.github/workflows/release.yml`, step "Build amneziawg-go-arm5 (legacy Go 1.23…)".

### Building the awg CLI (static musl)

The `awg` tool is statically linked with musl (so it runs on the router's old glibc). The canonical commands for all variants are in `.github/workflows/release.yml` (the "Build awg…" steps); CI builds `awg`/`awg-arm`/`awg-arm5` and publishes the `.ipk`s. Locally for ARM64:

```shell
docker run --rm --platform linux/arm64 -v "$PWD/output:/out" alpine:3.19 sh -c \
  'apk add --no-cache build-base linux-headers git && \
   git clone --depth 1 --branch v3.0.20260730 https://github.com/amnezia-vpn/amneziawg-tools.git /t && \
   cd /t/src && make LDFLAGS=-static PLATFORM_CFLAGS= && cp awg /out/awg'
```

> ARM32: `armv7` — same with `--platform linux/arm/v7`; the old `armv5` (RT-AC68U) **must** be soft-float (`dockcross/linux-armv5-musl`), otherwise SIGILL on VFP-less cores. Exact commands are in `release.yml`.

### Building the .ipk packages

```shell
./build-ipk.sh
```

Output:
- `output/amneziawg_*_aarch64-3.10.ipk` -- ARM64 routers (GT-AX11000, RT-AX86U, RT-AX88U)
- `output/amneziawg_*_armv7-2.6.ipk` -- old ARM32 routers (RT-AC68U, RT-AC66U)
- `output/amneziawg_*_armv7-3.2.ipk` -- newer ARM32 HND routers (RT-AX56U, RT-AX58U)

## CLI management

```shell
# Start/stop/restart
/opt/etc/init.d/S99amneziawg start
/opt/etc/init.d/S99amneziawg stop
/opt/etc/init.d/S99amneziawg restart

# Update to the latest version
/opt/etc/init.d/S99amneziawg update

# Install a specific version (e.g. rollback or a fix)
/opt/etc/init.d/S99amneziawg update 1.1.50

# Install a local .ipk (copy it to /tmp first: WinSCP with protocol SCP, or scp -O)
/opt/etc/init.d/S99amneziawg install_ipk /tmp/amneziawg_1.5.26-1_aarch64-3.10.ipk

# Tunnel status (the client awg0 and/or the server awgs0)
awg show

# Server (inbound connections): start/stop/status/diagnostics
/opt/etc/init.d/S99amneziawg server start
/opt/etc/init.d/S99amneziawg server stop
/opt/etc/init.d/S99amneziawg server diag

# Refresh geo lists
/jffs/addons/amneziawg/amneziawg.sh update_geo

# Diagnostics — a full report (version, platform, binaries + live probes, the daemon's
# exit code, coreutils self-test, network/TUN, routing, rule counters, lock and watchdog
# state, per-policy geo ipsets, dnsmasq, the firmware VPN client, system logs, the
# generated config with keys redacted) for filing an issue
/jffs/addons/amneziawg/amneziawg.sh diag
```

> `S99amneziawg start` is the boot path (the system calls the same thing at router startup): it honors the **"Autostart"** checkbox from the web UI and will not bring the tunnel up while the checkbox is off. Manual start bypassing the checkbox: `/jffs/addons/amneziawg/amneziawg.sh start`.

> In the web UI the same report is available via the **"Get diagnostic data"** button in the Log block — it can be **downloaded** as a `.txt` file or **copied** to the clipboard with the 📋 mini-button (wrapped in a code block, ready to paste into Telegram).

## Uninstall

```shell
/jffs/addons/amneziawg/amneziawg.sh uninstall
opkg remove amneziawg
```

## Architecture

**Client** (outbound tunnel):

```
Internet <-- awg0 (tunnel) <-- iptables mangle chain AWG <-- br0 (LAN devices)
                                          |
                            each geo policy's ipset: awg_dst, awg_dst2, …
                            (GeoIP/Antifilter CIDRs + DNS resolutions; a policy
                             with exclusions also owns its awg_dst<id>_x)
                                          |
                                  fwmark 0x100 -> routing table 300 -> awg0
```

Blocking stands apart from the policies: domains are `local=/…/` lines in dnsmasq's configuration, addresses are the ipset `awg_blk` (with `awg_blk_x` for what must not be blocked) and the chain `AWG_BLK` at the top of `FORWARD`.

**Server** (inbound connections; its own interface and daemon, the client part is untouched):

```
Phone/laptop (peer) --> WAN UDP:51821 --> awgs0 (server) --> br0 (home network)
                                             |               └ NAT to LAN (option)
                                             ├--> straight to WAN (policy "Direct")
                                             └--> into the client tunnel awg0 (double hop,
                                                  a "VPN" policy — the same policy engine)
```

| Component | Purpose |
|-----------|---------|
| **amneziawg-go** | Userspace WireGuard daemon with AmneziaWG extensions (the client tunnel `awg0`) |
| **awgs-go** | The same daemon under its own process name — the server tunnel `awgs0` (a hardlink, so the two roles' lifecycles never touch each other) |
| **awg** | CLI tool for managing the tunnels |
| **amneziawg.sh** | Client backend: lifecycle, firewall, routing, geo lists, DNS interception; the shared helper library for both roles |
| **amneziawg_server.sh** | Server backend: peers, inbound firewall, peer DNS, per-peer policy (reuses `amneziawg.sh` helpers) |
| **amneziawg_page.asp** | Client web UI (**VPN > AmneziaWG**) |
| **amneziawg_server_page.asp** | Server web UI (**VPN > AmneziaWG Server**) |
| **awg_qr.js** | QR code and Curve25519 key generation right in the browser (no external CDNs; keys are saved on the router on Apply for repeated config export) |
| **amneziawg_widget.js** | The global header widget: an ● AWG status indicator on every firmware page + a mini start/stop panel (served as `/www/user/awg_widget.js`, loaded via `menuTree.js`) |

## FAQ

**Q: Telegram doesn't work through the VPN?**

A: Add `telegram` to the GeoIP Service Lists. Telegram connects directly by IP -- domain lists are not enough.

**Q: Sites don't open on an iPhone with a geo policy?**

A: iPhones use encrypted DNS (DoH), which bypasses the router's dnsmasq. Set DNS manually: Settings > Wi-Fi > (i) > DNS > Manual > router IP only.

**Q: The tunnel works for ping, but sites don't open?**

A: Restart the tunnel with a pause: `/jffs/addons/amneziawg/amneziawg.sh stop; sleep 5; /jffs/addons/amneziawg/amneziawg.sh start`

**Q: How do I add my own service by IP?**

A: Add CIDR ranges to the "Own IPs / subnets" field (GeoCustom), e.g. `149.154.160.0/20,91.108.4.0/22` for Telegram.

**Q: Is ARM32 (RT-AC68U) supported?**

A: Yes, there is a dedicated ARM32 `.ipk` (`armv7-2.6`). Since **1.2.32** the daemon in this package is built with a special legacy toolchain (Go 1.23) — regular Go ≥ 1.24 builds don't support these routers' 2.6.36 kernel and died silently with `ERROR: amneziawg-go failed to create interface`. To check you have the right build: `/opt/amneziawg/amneziawg-go --version` must report `v3.1.20260828-awg3-awg31-legacy26-poolcfg-smfix (…)` (the daemon is built from [the fork](https://github.com/william-aqn/amneziawg-go) with router fixes — see "Building amneziawg-go"; the `-smfix` suffix = the `sendmmsg` fix, without which a 2.6.36 tunnel passes no traffic).

**Q: The tunnel stops by itself a minute or two after starting (or "runs 2 minutes → drop → reconnect")?**

A: Update to **1.2.32+**. Previously the health check and the watchdog probed the tunnel with ping (and TCP) against the hosts from `awg_watchdog_hosts` — and if those hosts answer neither ICMP nor TCP:443 (Cloudflare WARP, provider-internal gateways like `100.64.0.1`), a perfectly working tunnel was falsely declared dead and rolled back. Now the **WireGuard handshake itself** counts as proof of life (our own probe packets force it to refresh), so "silent" hosts no longer cause rollbacks. Still, leave the "probe hosts" field empty (defaults `8.8.8.8 1.1.1.1`) or point it at genuinely pingable addresses — the check completes faster with them.

**Q: How do I temporarily disable the tunnel so it doesn't come back after a reboot (without uninstalling)?**

A: Since **1.2.52** — properly: stop the tunnel with the "Stop" button and untick **"Autostart"** in the settings (Apply). After a reboot the tunnel stays stopped with the whole config intact; when needed again — "Start", and re-tick if you like. Handy while debugging co-resident tools (zapret2, Xray, etc.).

**Q: Can it run alongside zapret2 or Xray (XRAYUI)?**

A: Yes, with caveats. The addon auto-detects co-resident DPI bypasses/proxies (zapret2/bol-van, Xray/XRAYUI, v2ray, sing-box, **b4**, plus NFQUEUE/TPROXY rules in iptables or nftables) and in that case **does not enable DNS interception** (the :53 DNAT) to avoid clashing with them -- otherwise the network can end up without internet. This is governed by **"Compatibility mode"** (the former "Don't intercept DNS" checkbox): on a fresh install it is ON by default so even an undetected tool can't take the network down; upgraded installs keep their previous behavior until you switch it yourself.

Important: this only removes the DNS-level clash. With the default policy **"VPN -- all traffic"** the routing still steals traffic from the co-resident proxy, so for coexistence pick **"Direct"** or **"VPN -- Geo only"**, not "all traffic". Geo-by-IP keeps working either way. That's about the **default** policy — individual devices can still be assigned to AmneziaWG, and since 1.3.12 they get priority into the tunnel even while Xray is active (see the next item).

**The reverse case — XRAYUI and AmneziaWG's traffic.** If XRAYUI runs in transparent-proxy "redirect all traffic" mode (TPROXY), it captures LAN traffic in mangle PREROUTING ahead of AmneziaWG's rules (ip-rule 19 vs 98). This used to mean a device you assigned to `VPN: all traffic` or `VPN: Geo only` actually went out through Xray, not the tunnel. **Since 1.3.12 this is auto-resolved:** while Xray is capturing, the addon stands up its own `AWG_PRIO` chain at the very top of PREROUTING (before XRAYUI) and gives AmneziaWG-assigned devices priority into the tunnel (except an exclude-mode "Direct by lists" geo policy, which stays with Xray); the rest of the LAN keeps using Xray. Xray's own rules are untouched. The page shows a yellow informational banner explaining this. **One case the priority chain can't fix:** if XRAYUI also captures the router's own egress, including AmneziaWG's handshake, the tunnel comes up but passes no traffic (the health check rolls it back after ~60 s) — then exclude the endpoint and the `awg0` interface from XRAYUI's capture, or stop Xray (button in the banner), or run only one VPN at a time.

**Q: What do I need for server mode (connecting to my home)?**

A: A public (white) IP on the WAN — or a forward of the addon's UDP port (51821 by default) on the upstream router. Behind CGNAT / a private address, inbound connections physically can't reach you — the server page warns with a red banner. The address for peer configs is filled in automatically (the firmware's DDNS, otherwise the current WAN IP); the client on the device is the official **AmneziaWG** app (it scans the QR from the page). Server autostart after reboot is a separate checkbox, off by default.

**Q: I connected to the router's server — the handshake is there, but a "VPN"-policied peer has no internet?**

A: Check the banners on the server page. Common causes: the client tunnel is not running (a peer's "VPN" policy is the double hop through it; while it's down, traffic goes direct — fail-open), or Xray/XRAYUI runs in "redirect all" mode — then Xray grabs a VPN-policy peer's traffic ahead of the addon's rules. To still get the double hop on top of a running Xray, turn on that peer's **«bypass Xray»** checkbox (the client tunnel must be up); or leave the peer on "Direct" — its traffic flows through Xray anyway (and the page will tell you if Xray hasn't picked up the peer subnet — fixed by restarting XRAYUI).

**Q: Is the addon compatible with QoS (Adaptive QoS / Cake / traditional)?**

A: Yes. Verified live on a GT-AX6000 with Adaptive QoS (Trend Micro): to QoS the whole tunnel is a single encrypted UDP flow from the router, classified and shaped as one unit (the bwdpi mark appears right on the tunnel's conntrack entry), and tunnel throughput didn't change with QoS on (22.7 → 22.2 MB/s — within noise). Toggling QoS restarts the firewall — the addon's rules are re-applied automatically (the firewall-start hook), the tunnel doesn't drop.

Honest limitations:
- **per-app and per-device QoS priorities don't apply to traffic inside the tunnel** — QoS can't see that it's YouTube from the TV in there; that's a property of any router VPN, not of the addon (for speed limits see below). Prioritizing/limiting the tunnel as a whole works; direct devices classify as usual;
- on weaker routers mind the combined CPU load: the QoS DPI engine + amneziawg-go's userspace crypto;
- **Bandwidth Limiter**: since 1.5.35 a speed limit no longer gets in the way of the policies, the device goes where its policy says (before that it went past the VPN unless it had «VPN: all traffic»). Past the VPN both limits hold, inside the VPN only the one for downloads: the firmware limits uploads on the WAN interface, where a tunnel is just one encrypted stream. Its own VPN clients behave the same way. If a device uploads a lot (torrents, backups), limit the upload in the program itself or set the device to «Direct»;
- with the other QoS types a packet-mark conflict is unlikely (Adaptive on HND platforms marks at the kernel/conntrack level and doesn't sit in iptables ahead of our chain). If geo devices still don't go through the tunnel ten minutes after enabling QoS (by then the addon has put back the rules the firmware erased, since 1.5.34), grab the diagnostics (it shows the AWG chain and counters) and write to the chat.

**Q: `ipset` prints `Warning: Kernel support protocol versions 6-6 while userspace supports protocol versions 6-7`?**

A: A harmless warning, not an error. The `ipset` tool (both the firmware's `/usr/sbin/ipset` and Entware's `/opt/sbin/ipset`) is built from newer sources and speaks protocol versions 6 and 7, while the ipset module in the router's old kernel (4.1.27 / 4.1.51) implements only version 6. The ranges overlap at version 6, so the tool automatically uses it -- everything works as intended. Nothing to do; geo routing via ipset (`awg_dst` and the geo ipsets) fully works on version 6.

**Q: The journal says `Go runtime: GOMEMLIMIT=… GOGC=50 + buffer pool capped at …` -- is the router out of memory, did the lists fail to load?**

A: No. It is the daemon's normal garbage-collector profile on routers with less than 768 MB of RAM (or with strict `vm.overcommit`): it keeps the daemon from crashing under heavy load and affects nothing else. The address lists live in kernel ipsets, not in the daemon's memory. Whether they loaded is shown by the journal line `Firewall configured: N IPs, M domains` and by the diagnostics (`geo ipsets`).

**Q: The status says «Connected», the handshake is there, but sites do not open through the VPN?**

A: Press «Diagnostics». Since 1.5.30 the report tests the tunnel live (the `live probes` section: ping, HTTPS, a download and an upload through the tunnel from the router itself) and ends with a `VERDICT` line:
- nothing comes back through the tunnel -- the router's setup is not the cause; look at the server or the provider (and try the same config in the provider's own client);
- small requests pass, full-size packets do not -- lower the profile MTU (1280, for example) and restart the tunnel;
- everything passes from the router -- the cause is on the device's side: its policy, its own DoH/DoT past the router, IPv6, a DPI-bypass tool or a firewall on the device itself. The per-device counters of marked packets are in the same report, in the routing section.

**Q: Sites open through the VPN, but Russian ones do not, although they go direct?**

A: Look at the option «DNS via tunnel» in the config. With it the router asks the DNS of your VPN for the addresses of all sites, those that go past the VPN included, and for every device at home. The DNS of some VPNs does not answer for Russian names or names other addresses, and that may depend on the country you have chosen. If your lists send such an address into the VPN, the Russian site goes there too, but only from devices with a geo policy. Untick it, press "Apply", then "Stop" and "Start", and reconnect the device to the Wi-Fi.
- Russian sites open now -- that was it. If sites that go through the VPN stop opening instead, the DNS of your Internet provider fakes their addresses: set another DNS in the WAN settings;
- you can keep the option if another DNS server is asked for the Russian names: add the line `server=/ru/su/xn--p1ai/77.88.8.8` to `/jffs/configs/dnsmasq.conf.add` and run `service restart_dnsmasq` over SSH;
- since 1.5.35 "Diagnostics" checks this by itself (section `live probes`, lines `sites past the tunnel`), and the traffic analysis shows for which names DNS gave no answer.

**Q: The site opens through the VPN, yet the service still sees my provider's address. Is that WebRTC?**

A: Possibly. With a geo policy only the listed addresses go through the VPN. On a page's request the browser asks a STUN server which address it is seen from (this is part of WebRTC, the technology for calls). The STUN server is not on the lists, so the question goes directly, and the page learns your provider's address. Since 1.5.31 the **"WebRTC leak protection"** setting in the "Routing policy" section closes this (off by default):

| Value | What the site learns from a STUN server | Calls |
|-------|------------------------------------------|-------|
| **WebRTC through the VPN** | the VPN server's address | work, but through the VPN: higher delay |
| **Block WebRTC** | nothing | in the browser they stop working or go on over TCP past the VPN (Google Meet, Teams, Webex), in messengers they partly stop working |

Press "Apply" and reload the service's page. Good to know:

- The protection covers devices with a geo policy. With "VPN: all traffic" there is no such leak if IPv6 is off on the router: all of the device's IPv4 goes through the tunnel.
- With "WebRTC through the VPN", sites you open directly see the VPN address too. If that makes them notice the VPN, choose blocking.
- With a policy in the "Lists go direct, everything else via VPN" mode WebRTC takes the tunnel anyway. Only STUN servers that are on its lists (a country list may hold some) are asked directly. Blocking covers those too. Mind this in the advice below: with such a policy it is the other way round, its lists go directly and its pointwise exclusions go through the VPN.
- The policy's pointwise exclusions, connections inside your network, Tailscale and Syncthing are left alone.
- Other programs and devices that need your real address for direct connections (Moonlight, an IP phone, a game console, a call server of your own) may stop connecting directly. Add their STUN server (`stun.moonlight-stream.org` for Moonlight) to the pointwise exclusions or give the device the "Direct" policy. Any website can learn your address through an excluded server too, so do not exclude shared ones such as `stun.l.google.com`.
- WebRTC over IPv6 is refused for the whole network, because IPv6 does not enter the tunnel. Browsers fall back to IPv4.
- Finish running calls before you switch the protection on, change its mode or the policies, or restart the VPN: a call may break off, and one that goes through the VPN may go on directly.
- If a second VPN client on the router (the built-in WireGuard one, for example) has the same tunnel address as the addon and carries the rest of a geo device's traffic, choose blocking: with "WebRTC through the VPN", UDP connections through the second tunnel keep breaking. Two configurations of one provider (WARP, Proton) may have the same address.

**The protection covers WebRTC only.** A site can also learn your provider's address from an ordinary request to any host that goes past the VPN. In that case add the service's domains to the geo policy ("Traffic analysis" in the device rules shows them) or give the device "VPN: all traffic" -- with IPv6 off on the router that is the only complete protection. Not covered either: WebRTC over TCP on any port except 3478 and 5349 (usually 443 and 80), and the IPv6 address a browser tells a page by itself once you have allowed that page the microphone or the camera (Chrome on Android even without that).

**How to tell whether WebRTC is the cause.** Open the service in Firefox with WebRTC switched off: `about:config` → `media.peerconnection.enabled` → `false`. If the service works now, WebRTC was the cause and the setting will help. If not, the service learns the address some other way.

**How to check the protection.** Add the test site, for example [browserleaks.com](https://browserleaks.com/webrtc), to the geo policy, so that it opens through the VPN, and press "Apply". The WebRTC address must then equal the page's ordinary address, i.e. the VPN's, or be absent with blocking. If you open the test directly, your provider's address is the ordinary one, and the site may call the difference a leak although the protection works. ipleak.net does not suit this check: its STUN server is the same domain, so once the site is in the geo policy it goes through the VPN without the protection as well. Most tests, browserleaks.com included, ask Google's STUN server. If `google` is on your lists, that server goes through the VPN without the protection as well: check in the "Block WebRTC" mode then, there must be no WebRTC address. If it is not, a test without the protection may show no address at all, because from Russia that server is often unreachable directly. A leak is still possible: a service may have a STUN server of its own.

## Authors

- **DCRM** -- maintainer and fork author, [github.com/william-aqn](https://github.com/william-aqn)
- **r0otx** -- author of the original project, [github.com/r0otx](https://github.com/r0otx)

## Acknowledgements

- [AmneziaWG](https://github.com/amnezia-vpn) -- the protocol and implementations
- [Loyalsoldier/geoip](https://github.com/Loyalsoldier/geoip) -- GeoIP CIDR service lists
- [v2fly/domain-list-community](https://github.com/v2fly/domain-list-community) -- domain lists
- [antifilter.download](https://antifilter.download/) -- RKN block lists (IPs/subnets and domains)
- [Asuswrt-Merlin](https://www.asuswrt-merlin.net/) -- the router firmware
- [DanielLavrushin/asuswrt-merlin-xrayui](https://github.com/DanielLavrushin/asuswrt-merlin-xrayui) -- routing architecture reference

## Disclaimer

This project is a technical tool for network security and privacy. Using a VPN is not prohibited in the Russian Federation (as of March 2026). The author bears no responsibility for using this software in ways that violate the laws of the Russian Federation or any other jurisdiction. Users are solely responsible for complying with applicable law.

## License

MIT License

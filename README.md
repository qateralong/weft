# Weft

Open-source peer-to-peer virtual LAN for Linux, Windows and macOS, in the spirit of Hamachi and Radmin VPN.

## Features

- Networks with a name and a password, invite links, join approval, kick and ban.
- LAN games work: broadcast and multicast are forwarded across the network.
- Direct encrypted connections with NAT traversal (IPv4 and IPv6), relay fallback.
- Peer names like `nick.weft`, ping and connection type for every member.
- Use the public server, host one on your own computer, or deploy one to a VPS over SSH from the app.
- Server web panel: networks, devices, traffic.
- Native desktop app without a browser engine, in English, Russian, Spanish and Arabic.

## Install

Download a package from [Releases](https://github.com/qateralong/weft/releases/latest):

| System | Package |
|---|---|
| Windows x64 | `weft-*-x64-setup.exe` |
| macOS (Apple silicon and Intel) | `weft-*-universal.pkg` |
| Debian, Ubuntu | `weft_*_amd64.deb`, `weft_*_arm64.deb` |
| Fedora, openSUSE | `weft-*.x86_64.rpm`, `weft-*.aarch64.rpm` |
| Arch | `weft-*-x86_64.pkg.tar.zst`, `weft-*-aarch64.pkg.tar.zst` |

On Windows, run the setup EXE. It starts the Weft service and opens the app when it finishes.
An existing MSI installation is replaced during setup, with Weft settings kept.

On Linux install it with the system's package manager, from the folder you downloaded it to:

```sh
sudo pacman -U weft-*-x86_64.pkg.tar.zst       # Arch
sudo apt install ./weft_*_amd64.deb            # Debian, Ubuntu
sudo dnf install ./weft-*.x86_64.rpm           # Fedora
```

Newer versions install over older ones the same way, or from the app itself.

Server only: `weft-loom` packages, static `loom-*-musl` binaries or `ghcr.io/qateralong/loom` ([compose.yaml](packaging/docker/compose.yaml)).

## Using Weft with Tailscale

Loom defaults to `10.245.0.0/16`, outside the `100.64.0.0/10` range used by Tailscale.
Upgrade the Loom server (or the Weft app if it hosts the server) and the Weft clients. If an
existing Loom config explicitly sets a CGNAT pool, choose a private subnet that does not overlap
your LAN or routes advertised by Tailscale.

On startup, Loom moves devices outside the configured pool into it. Networks and memberships
are preserved. Update any saved peer IP addresses on clients and in games after the move.
The time to migrate depends on the number of registered devices. If the pool is too small, Loom
reports the error and rolls back the address changes.

## Components

| Name | Role |
|---|---|
| `weft-gui` | Desktop app |
| `weft` | CLI |
| `weftd` | Daemon: TUN, encryption, peer connections, built-in server |
| `loom` | Server: networks, membership, addresses, hole punching, relay, web panel |

Protocol: Noise IK over a single UDP socket; control channel over TLS.

## License

[AGPL-3.0](LICENSE)

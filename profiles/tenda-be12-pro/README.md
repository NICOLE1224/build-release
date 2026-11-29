# Tenda BE12 Pro profile

This directory is the complete customization layer applied after cloning an
official X-WRT release tag and installing its matching feeds.

- `config.seed` is the canonical `scripts/diffconfig.sh` output. It selects
  only the Tenda BE12 Pro device and the desired packages.
- `sources.env` pins custom-package commits and build-time geodata hashes,
  and names the branch MosDNS follows.
- `patches/` contains reviewable changes to official or pinned package trees.
- `prepare.sh` clones and patches custom packages.
- `configure.sh` expands the seed with `make defconfig`, validates package
  policy, and rejects configuration drift.
- `write-provenance.sh` records the exact source and feed commits used by a
  build.
- `router/` holds scripts that are installed on the router by hand. The build
  does not include them.

The seed disables the unused `audio-support` feature gate. This keeps
`ALL_KMODS` from selecting audio modules which pull in USB support. USB core
and common modules remain prohibited by the profile checks.

The Squeezelite Kconfig patch puts its codec options in an independent menu.
Guarding them with the parent package creates a recursive dependency through
the newer FFmpeg package. The codec options still default to disabled.

The MosDNS runtime updater intentionally follows MetaCubeX's `latest` release.
Build-time geodata is instead pinned by commit and SHA-256 so rebuilding the
same source produces the same package input.

MosDNS (`luci-app-mosdns` and `mosdns`) is intentionally not pinned. It
follows the head of `MOSDNS_BRANCH` in `sources.env`. CI resolves the branch
head once, rebuilds the current release when it differs from the commit in the
published manifest, and passes the commit to `prepare.sh` as
`MOSDNS_RESOLVED_REVISION`; a local run resolves it itself. The commit is
recorded in the build manifest. If upstream changes stop
`patches/mosdns-geodata.patch` from applying, preparation fails.

Sing-box is intentionally not pinned to a version. During preparation,
`prepare.sh` reads GitHub's official `releases/latest` API and requires the
response to be neither a draft nor a prerelease. It downloads that release's
source archive, calculates the package hash, and records the release ID,
publication time, resolved version, URL, and hash in the build manifest.

`prepare.sh` removes X-WRT's hostapd patch
`820-ap-remove-a-sta-from-other-radios-before-adding-it-to-the-driver.patch`.
It works around an ath11k firmware crash by removing a station from the other
radios before adding it to the driver. In an AP MLD every link is a separate
radio, so the patch deauthenticates the partner links of each MLO client during
association and no MLO client completes the 4-way handshake. The BE12 Pro uses
mt7996 and does not need the workaround. The removal is pinned by SHA-256; a
changed or missing patch fails preparation so that the removal is reviewed.

## MT7987 WED test patches

This test branch adds MT7987 WED v3.1 and RRO support from the unmerged
OpenWrt pull request #26802 (head `597f2085`). Without it, X-WRT handles the
MT7987 WED like the MT7988 one and fails to attach it because there is no WO
microcontroller.

- `patches/kernel/980-...` is the pull request's kernel patch, unchanged.
  `prepare.sh` copies it into `target/linux/mediatek/patches-6.18`. X-WRT's
  natflow patch 995 still applies after it, with fuzz.
- `patches/mt76/110-...` to `114-...` are the pull request's mt76 patches,
  rebased onto ptpt52/mt76 `20261107`, the version X-WRT uses. Only 110 needed
  a change: in `mt76_wed_offload_enable()` it keeps ptpt52's non-blocking
  `-EBUSY` return and applies only the token range change. `prepare.sh`
  copies the patches into `package/kernel/mt76/patches`. It fails if X-WRT
  moves to another mt76 version, so that the patches are adapted again.
- `patches/mt76/115-...` is a local fix that is not part of the pull request.
  An mtk_eth FE reset, such as one from the ADMA hang monitor, also resets
  WDMA. If mt76 restarts WED before that reset finishes, WDMA is left
  unprogrammed and Wi-Fi RX stops. The patch makes mt76 wait for the FE reset
  and schedules a full Wi-Fi recovery when it misses it.

The patches also change shared WED and mt76 reset code used by other
platforms. Treat this firmware as a test build. The workflow on this branch
uploads it as an Actions artifact and does not publish a release.

On this firmware, 2.4 GHz unicast TX can stop inside the MT7992 firmware
until the firmware is reloaded (openwrt/mt76#1195).
`router/mt76-stall-watchdog/` is a stopgap service for the router. It detects
the stall and runs a full Wi-Fi recovery. It does not fix the cause; see its
README.

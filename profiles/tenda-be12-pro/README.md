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

Since 26.10_b202612011010, X-WRT carries its own port of the MT7987 WED v3.1
and RRO support from OpenWrt pull request #26802: the kernel patch
`980-net-ethernet-mtk_wed-add-MT7987-WED-v3.1-support.patch` and mt76
patches 110-114 in `package/kernel/mt76/patches-mediatek-6.18`, on
ptpt52/mt76 `20261227`. This test branch adds local fixes on top of that port.

- `patches/mt76/115-...` is not part of the port. An mtk_eth FE reset, such as
  one from the ADMA hang monitor, also resets WDMA. If mt76 restarts WED
  before that reset finishes, WDMA is left unprogrammed and Wi-Fi RX stops.
  The patch makes mt76 wait for the FE reset and requests a full Wi-Fi
  recovery when it misses it.
- `patches/mt76/116-...` is a test-only change. It stops mt76 from sending the
  per-station VoW setup (`VOW_DRR_CTRL_STA_PAUSE` and `VOW_DRR_CTRL_STA_ALL`)
  after each connect or port-secure station record, as the MediaTek SDK
  driver does. It also leaves `vow_atf_en` off at init. That one flag controls
  both WATF and ATF, so both are off; the SDK keeps ATF on. With mt76
  `20261227` and MT7992 firmware `20260720`, 2.4 GHz unicast TX can stop for
  minutes to an hour soon after boot, and new stations cannot finish the 4-way
  handshake. Twice this started right after the firmware rejected a VOW
  command. Reverting `a4bc3dd9`, and the MCU message and PS sync changes
  between `20261107` and `20261227`, did not help.
- `prepare.sh` copies `patches/mt76` into
  `package/kernel/mt76/patches-mediatek-6.18`, the directory X-WRT's mt76
  package uses for mediatek on Linux 6.18. It fails if X-WRT no longer carries
  the port or moves to another mt76 version, so that the fixes are adapted
  again.

Patch 115 changes mt76 reset code that mt7915 shares. Treat this firmware as a
test build. The workflow on this branch uploads it as an Actions artifact and
does not publish a release.

On this firmware, 2.4 GHz unicast TX can stop inside the MT7992 firmware
until the firmware is reloaded (openwrt/mt76#1195).
`router/mt76-stall-watchdog/` is a stopgap service for the router. It detects
the stall and runs a full Wi-Fi recovery. It does not fix the cause; see its
README.

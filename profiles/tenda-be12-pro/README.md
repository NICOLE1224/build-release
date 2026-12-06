# Tenda BE12 Pro profile

This directory is the complete customization layer applied after cloning an
official X-WRT release tag and installing its matching feeds. On this test
branch the source is a pinned commit instead; see
[Issue #503 r7 source](#issue-503-r7-source-test-branch).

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

## Issue #503 r7 source (test branch)

This test branch does not build an official tag. It builds the X-WRT master
commit of the maintainer's issue #503 r7 test firmware
(`XWRT_SOURCE_COMMIT` in `sources.env`, from x-wrt/build-release release
`v26.10_b202612040033-issue503-r7`) with the version number that firmware
reports, so the Wi-Fi stack matches r7:

- mt76 `20261229`, which already contains the MT7987 WED v3.1 port, and X-WRT's
  kernel patch `980-net-ethernet-mtk_wed-add-MT7987-WED-v3.1-support.patch`.
  The earlier local WED fix 115 is not applied.
- `patches/x-wrt/issue503-r7.patch` is the r7 patch from that release,
  unchanged and pinned by SHA-256. It adds the debugfs `tx_stall` node to
  mt7996e, including the TXCMD queue bitmaps and the head and tail FIDs of
  non-empty TXCMD queues (`txcmdq` lines), and the `mt7992-tx-diag` sampler,
  which records continuously and writes a report with
  `mt7992-tx-diag --report`. It also adds mt76 patch 101: when the firmware
  rejects the VoW unpause while a station associates, the driver still sets
  the station's group and quanta instead of returning early. That part
  changes driver behaviour. `prepare.sh` applies the patch only to
  `XWRT_SOURCE_COMMIT` and fails on any other commit.

Our own packages and patches above are kept. The feeds still follow the heads
named in the source's `feeds.conf.default`, so they can differ from the feeds
r7 was built with.

Treat this firmware as a test build. The workflow on this branch uploads it as
an Actions artifact and does not publish a release.

The `scheduled-follow-test` workflow on the default branch checks this branch
four times a day. It starts a build when the newest X-WRT tag or the branch
head differs from the last successful build; Sing-box and MosDNS updates alone
do not start one. The tag only ends the run name: a new X-WRT tag rebuilds the
same pinned source, which is the cue to review `XWRT_SOURCE_COMMIT`. When the
seed drifts under `make defconfig`, the build fails before compiling until
`config.seed` is updated here.

On this firmware, 2.4 GHz unicast TX can stop inside the MT7992 firmware
until the firmware is reloaded (openwrt/mt76#1195).
`router/mt76-stall-watchdog/` is a stopgap service for the router. It detects
the stall and runs a full Wi-Fi recovery. It does not fix the cause; see its
README.

# mt76-stall-watchdog

Router-side stopgap for the BE12 Pro 2.4 GHz TX stall on the `test/mt7987-wed`
firmware (openwrt/mt76#1195). Band0 unicast TX stops inside the MT7992 WM
firmware: frames stay in the PLE AC queues, the band0 MIB `Tx attempts`
counter freezes, and only a firmware reload brings the band back. This
service detects the stall and runs a full recovery, so an outage lasts about
a minute instead of hours. It does not fix the cause.

It is not part of the firmware build: `prepare.sh` does not install it.

## What it does

Every `INTERVAL` (10 s) it reads `mt76/tx_stats`, `mt76/hw-queues` and
`iw station dump` of the band0 interfaces. A stall needs band0 `Tx attempts`
unchanged for `FLAT_S` (30 s) plus one of:

- **A**: a band0 STA that is still sending has a non-empty PLE queue whose
  head fid has not moved for `FROZEN_SAMPLES` (3) samples. Still sending
  means its `rx packets` grew in each of the last `AWAKE_STREAK` (2)
  intervals. A dozing STA also keeps frames in PLE, and mt76 never reports
  the PS state of an mt7996 station to mac80211 (no `PS_STA` flag), so the
  uplink is what separates a stuck STA from a dozing one. Silent STAs with
  frozen queues never trigger on their own.
- **C**: at least `STORM_STAS` (3) distinct band0 STAs failed a 4-way or group
  key handshake within `STORM_WINDOW_S` (120 s). This covers the case where
  hostapd has already dropped the stuck STAs. Failures within
  `RECOVERY_GRACE_S` (60 s) after the watchdog's own recovery are ignored.

The queue key includes the wcid, so the two links of an MLD do not overwrite
each other. Band membership is still decided by MAC address, so the 5 GHz
link of an MLD client of a 2.4 GHz BSS would be counted too; the device runs
no MLO.

On a trigger it saves a snapshot to `/tmp/mt76-stall/<time>-<rule>/` (the
last 10 are kept), logs one line with tag `mt76-stall`, and writes `0,8` to
`mt76/sys_recovery`. Recoveries are limited to one per `COOLDOWN_S` (180 s)
and `MAX_PER_HOUR` (4). A stall past the limit only logs and snapshots.

`REKEY_DELAY_S` (30 s) after a recovery it deauthenticates every STA on every
AP interface of the phy (`AP_IFACES`, all bands) that was associated before
the recovery, through `ubus call hostapd.<iface> del_client`, and logs one
line listing them. A STA counts as associated before the recovery when its
`connected time` is at least the time since the recovery. Set
`REKEY_AFTER_RECOVERY=0` to turn this off.

Why: the full recovery reloads the firmware, and mac80211 puts the same
pairwise keys back, but the hardware TX PN starts over at 0 (`mt7996` never
fills the `pn` field of `sta_rec_sec_uni`). A client that stays associated
then drops our unicast data as replays, while it still ACKs the frames and
keeps sending uplink. It stays offline until it reassociates or our PN passes
the highest one it saw. On 2026-11-29 after the 21:24 recovery, every 5 GHz
phone that had been associated for hours stayed unreachable. The ones that
reassociated, on their own or after a deauth, worked again. A fresh PTK
restarts the PN on both sides. The PN cause is inferred from this behaviour
and the source; it was not measured on the air.

It also keeps `mt76/vow_atf` at 0 (`ENFORCE_VOW_ATF_OFF=1`). This is the
runtime half of the VoW/WATF experiment: driver init and every full recovery
set it back to 1. It does not stop the per-STA `mt7996_mcu_sta_init_vow()`
calls; that needs a driver patch.

## Caveats

- `0,8` reloads the whole MT7992 firmware, so 5 GHz also drops for about
  13 s. It goes through the debugfs WDT path (`recovery.state |= WDT_MASK`),
  which logs "indicated firmware crash" and counts as a WA reset.
- The rekey step disconnects every client that survived the recovery for a
  few seconds. Clients that reassociated before `REKEY_DELAY_S` are left
  alone. It does not cover firmware restarts the watchdog did not start
  (MCU timeout, FE reset); after one of those, deauthenticate stale clients
  by hand.
- A recovery can take longer than usual: at 21:48 on 2026-11-29 the WED
  logged `rx reset failed` and band0 TX resumed only about 100 s after `0,8`.
- Rule A can misfire if a STA keeps sending uplink frames for 20 s while its
  buffered downlink stays parked and band0 has no A-MPDU traffic. The rate
  limits bound the cost, and the snapshots show what fired.
- With the TV active, the stall came back every 6 to 10 minutes on
  2026-11-29, so the hourly limit was reached after 4 recoveries. A recovery
  bounds an outage; it does not prevent the next one.
- `tx_stats` takes `mt76.mutex` and reads the MIB registers; once every 10 s
  is negligible. One cycle took about 30 ms on the device.

## Install

```sh
R=root@192.168.6.1
ssh $R 'cat > /usr/sbin/mt76-stall-watchdog && chmod 755 /usr/sbin/mt76-stall-watchdog' < mt76-stall-watchdog
ssh $R 'cat > /etc/init.d/mt76-stall-watchdog && chmod 755 /etc/init.d/mt76-stall-watchdog' < mt76-stall-watchdog.init
ssh $R '/etc/init.d/mt76-stall-watchdog enable && /etc/init.d/mt76-stall-watchdog start'
```

Overrides go in `/etc/mt76-stall-watchdog.conf` as shell assignments, for
example `DRY_RUN=1` (detect, snapshot and log, but never recover).

To keep it across sysupgrade, add these lines to `/etc/sysupgrade.conf`:

```
/usr/sbin/mt76-stall-watchdog
/etc/init.d/mt76-stall-watchdog
/etc/rc.d/S99mt76-stall-watchdog
/etc/mt76-stall-watchdog.conf
```

Remove: `/etc/init.d/mt76-stall-watchdog stop; /etc/init.d/mt76-stall-watchdog disable`,
then delete the files above.

## Test

`sh test.sh` runs offline checks with fixtures and stubs. It passes under
dash and under the router's busybox ash.

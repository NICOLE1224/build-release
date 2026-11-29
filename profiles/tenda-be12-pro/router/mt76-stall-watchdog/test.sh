#!/bin/sh
# Offline tests for mt76-stall-watchdog. Run: sh test.sh
# Uses fixtures in a temporary directory next to this script; touches nothing else.

HERE=$(cd "$(dirname "$0")" && pwd)
T=$HERE/.t
rm -rf "$T"
mkdir -p "$T/dbg/mt76" "$T/dbg/netdev:phy0.0-ap1/stations/aa:aa:aa:aa:aa:03"
trap 'rm -rf "$T"' EXIT

cat > "$T/conf" <<EOF
RUN=$T/run
SNAP_DIR=$T/snap
BAND0_IFACES="phy0.0-ap0 phy0.0-ap1"
DRY_RUN=1
EOF

MT76_WD_LIB=1 MT76_WD_CONF=$T/conf MT76_WD_DBG=$T/dbg . "$HERE/mt76-stall-watchdog"
mkdir -p "$RUN"

fail=0
check() {	# name expected actual
	if [ "$2" = "$3" ]; then
		echo "ok   $1"
	else
		echo "FAIL $1: expected '$2', got '$3'"
		fail=1
	fi
}

# --- stubs -------------------------------------------------------------
LOGS=$T/logs
logger() { shift 5; echo "$*" >> "$LOGS"; }	# drop "-t tag -p prio --"
UPTIME=10000
uptime_s() { echo "$UPTIME"; }
LOGREAD_FILE=$T/logread
: > "$LOGREAD_FILE"
logread() { cat "$LOGREAD_FILE"; }
iw() {	# iw dev <if> station dump
	case $2 in
	phy0.0-ap1) cat "$T/iw-ap1" ;;
	*) : ;;
	esac
}

cat > "$MT/tx_stats" <<'EOF'
Tx attempts:   187682 (MPDUs)
Tx success:   162912 (MPDUs)
Tx attempts:  9137284 (MPDUs)
EOF
check "band0 attempts parse" 187682 "$(band0_attempts)"

cat > "$T/iw-ap1" <<'EOF'
Station aa:aa:aa:aa:aa:01 (on phy0.0-ap1)
	inactive time:	500 ms
	rx packets:	100
Station aa:aa:aa:aa:aa:02 (on phy0.0-ap1)
	inactive time:	60000 ms
Station aa:aa:aa:aa:aa:03 (on phy0.0-ap1)
	inactive time:	200 ms
Station aa:aa:aa:aa:aa:04 (on phy0.0-ap1)
	inactive time:	90000 ms
EOF
read_stations > "$STAS"
check "stations parsed" 4 "$(wc -l < "$STAS" | tr -d ' ')"

hwq() {	# head fid for STA 01
	cat > "$MT/hw-queues" <<EOF
PLE page info:
	free pages 0x0ffc, free for all 0x0000, head/tail 0x0306/0x0c8e
PLE non-empty queue info:
	BCN Q0: tail/head fid 0x0005/0x0000, packets 2
	STA aa:aa:aa:aa:aa:01 wcid 12 AC01: tail/head fid 0x0abc/$1, packets 22
	STA aa:aa:aa:aa:aa:02 wcid 13 AC02: tail/head fid 0x0111/0x0222, packets 3
	STA aa:aa:aa:aa:aa:03 wcid 14 AC00: tail/head fid 0x0333/0x0444, packets 1
	STA aa:aa:aa:aa:aa:04 wcid 15 AC02: tail/head fid 0x0555/0x0666, packets 5
	STA aa:aa:aa:aa:aa:04 wcid 15 AC03: tail/head fid 0x0777/0x0888, packets 0
	STA bb:bb:bb:bb:bb:01 wcid 20 AC02: tail/head fid 0x0999/0x0aaa, packets 9
PSE non-empty queue info:
EOF
}
: > "$QSTATE"
for i in 1 2 3; do
	hwq 0x0def
	sample_queues > "$QSTATE.new" && mv "$QSTATE.new" "$QSTATE"
done
check "frozen count after 3 samples" 3 \
	"$(awk '$1 == "aa:aa:aa:aa:aa:01" { print $4 }' "$QSTATE")"
check "5 GHz STA ignored" 0 "$(grep -c bb:bb "$QSTATE")"
check "empty queue ignored" 0 "$(grep -c 'AC03' "$QSTATE")"

# rule A: STA 01 awake and frozen; STA 03 is awake but flagged PS_STA
echo "AUTH ASSOC PS_STA AUTHORIZED" > "$T/dbg/netdev:phy0.0-ap1/stations/aa:aa:aa:aa:aa:03/flags"
att=187682 flat_s=30
evaluate
check "rule A fires" A "$reason"
case $detail in *aa:aa:aa:aa:aa:03*) r=listed ;; *) r=excluded ;; esac
check "PS_STA station excluded from awake list" excluded "$r"

# head moves: STA 01 no longer frozen
hwq 0x0df0
sample_queues > "$QSTATE.new" && mv "$QSTATE.new" "$QSTATE"
check "count resets when head moves" 1 \
	"$(awk '$1 == "aa:aa:aa:aa:aa:01" { print $4 }' "$QSTATE")"
evaluate
check "no rule A after head moved (02,03,04 frozen, flat 30s)" "" "$reason"

# rule B: three frozen STAs, none awake and usable, flat long
flat_s=120
evaluate
check "rule B fires at flat 120s" B "$reason"

# rule C: handshake storm of 3 distinct band0 STAs within the window
: > "$QSTATE"
flat_s=30
now=$(date +%s)
old=$((now - 600))
cat > "$LOGREAD_FILE" <<EOF
Sun Nov 29 12:57:11 2026 [$now.100] daemon.info hostapd: phy0.0-ap1: STA cc:00:00:00:00:01 WPA: group key handshake failed (RSN) after 4 tries
Sun Nov 29 12:57:11 2026 [$now.200] daemon.info hostapd: phy0.0-ap1: STA cc:00:00:00:00:02 WPA: group key handshake failed (RSN) after 4 tries
Sun Nov 29 12:57:12 2026 [$now.300] daemon.info hostapd: phy0.0-ap1: STA cc:00:00:00:00:02 IEEE 802.11: deauthenticated due to local deauth request
Sun Nov 29 12:57:12 2026 [$now.400] daemon.info hostapd: phy0.1-ap0: STA cc:00:00:00:00:09 IEEE 802.11: deauthenticated due to local deauth request
Sun Nov 29 12:47:12 2026 [$old.400] daemon.info hostapd: phy0.0-ap1: STA cc:00:00:00:00:08 IEEE 802.11: deauthenticated due to local deauth request
EOF
check "storm counts distinct recent band0 STAs" 2 "$(storm_count)"
echo "Sun Nov 29 12:57:13 2026 [$now.500] daemon.info hostapd: phy0.0-ap0: STA cc:00:00:00:00:03 IEEE 802.11: deauthenticated due to local deauth request" >> "$LOGREAD_FILE"
evaluate
check "rule C fires with 3 STAs" C "$reason"

# recover: DRY_RUN snapshot, cooldown, hourly limit
: > "$LOGS"
last_rec="" suppressed=0
recover
check "dry run returns success" 0 $?
check "snapshot written" 1 "$(ls -1d "$SNAP_DIR"/*-C/ 2>/dev/null | wc -l | tr -d ' ')"
check "dry run logged" 1 "$(grep -c '^DRY_RUN stall (C)' "$LOGS")"
UPTIME=10060
recover
check "cooldown blocks" 1 $?
check "cooldown logged once" 1 "$(grep -c cooldown "$LOGS")"
recover
check "cooldown not logged again" 1 "$(grep -c cooldown "$LOGS")"

DRY_RUN=0
echo 0 > "$MT/vow_atf"
for u in 7000 7200 7400 7600; do echo $u; done > "$HIST"
UPTIME=10400 suppressed=0
: > "$MT/sys_recovery"
recover
check "hourly limit blocks" 1 $?
check "no recovery written when limited" "" "$(cat "$MT/sys_recovery")"
: > "$HIST"
UPTIME=11000 suppressed=0
recover
check "real recovery writes 0,8" "0,8" "$(cat "$MT/sys_recovery")"
check "recovery recorded" 11000 "$(cat "$HIST")"

# vow_atf enforcement
echo 1 > "$MT/vow_atf"
enforce_vow_atf
check "vow_atf forced to 0" 0 "$(cat "$MT/vow_atf")"

exit $fail

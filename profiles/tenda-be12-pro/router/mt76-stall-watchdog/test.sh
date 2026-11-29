#!/bin/sh
# Offline tests for mt76-stall-watchdog. Run: sh test.sh
# Uses fixtures in a temporary directory next to this script; touches nothing else.

HERE=$(cd "$(dirname "$0")" && pwd)
T=$HERE/.t
rm -rf "$T"
mkdir -p "$T/dbg/mt76"
trap 'rm -rf "$T"' EXIT

cat > "$T/conf" <<EOF
RUN=$T/run
SNAP_DIR=$T/snap
BAND0_IFACES="phy0.0-ap0 phy0.0-ap1"
AP_IFACES="phy0.0-ap1 phy0.1-ap0"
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
	phy0.1-ap0) cat "$T/iw-5g" 2>/dev/null ;;
	*) : ;;
	esac
}
UBUS_CALLS=$T/ubus
UBUS_RC=0
ubus() { echo "$*" >> "$UBUS_CALLS"; return "$UBUS_RC"; }

cat > "$MT/tx_stats" <<'EOF'
Tx attempts:   187682 (MPDUs)
Tx success:   162912 (MPDUs)
Tx attempts:  9137284 (MPDUs)
EOF
check "band0 attempts parse" 187682 "$(band0_attempts)"

# STA 01 keeps sending (rx grows), 02 and 04 are silent, 03 sends one frame
stations() {	# rx packets of 01 and 03
	cat > "$T/iw-ap1" <<EOF
Station aa:aa:aa:aa:aa:01 (on phy0.0-ap1)
	inactive time:	500 ms
	rx bytes:	9000
	rx packets:	$1
	tx packets:	50
Station aa:aa:aa:aa:aa:02 (on phy0.0-ap1)
	inactive time:	60000 ms
	rx packets:	7
Station aa:aa:aa:aa:aa:03 (on phy0.0-ap1)
	inactive time:	0 ms
	rx packets:	$2
Station aa:aa:aa:aa:aa:04 (on phy0.0-ap1)
	inactive time:	90000 ms
	rx packets:	8
EOF
}
hwq() {	# head fid of STA 01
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
	STA aa:aa:aa:aa:aa:04 wcid 40 AC02: tail/head fid 0x0123/$2, packets 4
	STA bb:bb:bb:bb:bb:01 wcid 20 AC02: tail/head fid 0x0999/0x0aaa, packets 9
PSE non-empty queue info:
EOF
}
cycle() {	# rx01 rx03 head01 head04link2
	stations "$1" "$2"
	hwq "$3" "$4"
	read_stations > "$STAS"
	update_rx > "$RXSTATE.new" && mv "$RXSTATE.new" "$RXSTATE"
	sample_queues > "$QSTATE.new" && mv "$QSTATE.new" "$QSTATE"
}
: > "$QSTATE"
: > "$RXSTATE"
cycle 100 50 0x0def 0x0010
cycle 110 51 0x0def 0x0011
cycle 125 51 0x0def 0x0012
check "stations parsed" 4 "$(wc -l < "$STAS" | tr -d ' ')"
check "rx streak of a sending STA" 2 \
	"$(awk '$1 == "aa:aa:aa:aa:aa:01" { print $3 }' "$RXSTATE")"
check "rx streak of a one-frame STA" 0 \
	"$(awk '$1 == "aa:aa:aa:aa:aa:03" { print $3 }' "$RXSTATE")"
check "frozen count after 3 samples" 3 \
	"$(awk '$1 == "aa:aa:aa:aa:aa:01" { print $5 }' "$QSTATE")"
check "5 GHz STA ignored" 0 "$(grep -c bb:bb "$QSTATE")"
check "empty queue ignored" 0 "$(grep -c 'AC03' "$QSTATE")"
check "same MAC on two wcids kept apart" 1 \
	"$(awk '$1 == "aa:aa:aa:aa:aa:04" && $2 == 40 { print $5 }' "$QSTATE")"

# rule A: STA 01 sends and is frozen; 02/03/04 are frozen but not sending
att=187682 flat_s=30 last_rec_epoch=""
evaluate
check "rule A fires" A "$reason"
case $detail in *aa:aa:aa:aa:aa:0[234]*) r=listed ;; *) r=excluded ;; esac
check "STAs without an uplink streak are not awake" excluded "$r"

# head of STA 01 moves: no rule fires, although three STAs stay frozen
cycle 140 52 0x0df0 0x0013
check "count resets when head moves" 1 \
	"$(awk '$1 == "aa:aa:aa:aa:aa:01" { print $5 }' "$QSTATE")"
flat_s=300
evaluate
check "silent frozen STAs alone never trigger" "" "$reason"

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
last_rec_epoch=$((now - 30))
check "storm ignores the grace after our own recovery" 0 "$(storm_count)"
last_rec_epoch=""

# recover: DRY_RUN snapshot, cooldown, hourly limit
: > "$LOGS"
last_rec="" suppressed=0
recover
check "dry run returns success" 0 $?
check "snapshot written" 1 "$(ls -1d "$SNAP_DIR"/*-C/ 2>/dev/null | wc -l | tr -d ' ')"
check "dry run logged" 1 "$(grep -c '^DRY_RUN stall (C)' "$LOGS")"
check "recovery epoch recorded" 1 "$([ -n "$last_rec_epoch" ] && echo 1)"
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

# rekey after recovery: deauth every STA associated before the recovery
cat > "$T/iw-ap1" <<'EOF2'
Station aa:aa:aa:aa:aa:01 (on phy0.0-ap1)
	rx packets:	100
	connected time:	3600 seconds
Station aa:aa:aa:aa:aa:02 (on phy0.0-ap1)
	rx packets:	5
	connected time:	10 seconds
EOF2
cat > "$T/iw-5g" <<'EOF2'
Station bb:bb:bb:bb:bb:01 (on phy0.1-ap0)
	connected time:	29 seconds
Station bb:bb:bb:bb:bb:02 (on phy0.1-ap0)
	connected time:	28 seconds
EOF2
UPTIME=20000 last_rec=19970
check "old STAs across all APs" "aa:aa:aa:aa:aa:01 bb:bb:bb:bb:bb:01" \
	"$(for i in $(ap_ifaces); do old_stations "$i" 29; done | tr '\n' ' ' | sed 's/ $//')"

: > "$LOGS"; : > "$UBUS_CALLS"
DRY_RUN=1 REKEY_AFTER_RECOVERY=1
rekey_stations
check "rekey dry run calls no ubus" 0 "$(wc -l < "$UBUS_CALLS" | tr -d ' ')"
check "rekey dry run logged" 1 \
	"$(grep -c '^DRY_RUN would deauthenticate 2 STAs.*phy0.0-ap1/aa:aa:aa:aa:aa:01 phy0.1-ap0/bb:bb:bb:bb:bb:01$' "$LOGS")"

: > "$LOGS"; : > "$UBUS_CALLS"
DRY_RUN=0
rekey_stations
check "rekey deauths old STAs only" 2 "$(wc -l < "$UBUS_CALLS" | tr -d ' ')"
check "rekey ubus call" 1 "$(grep -cF 'hostapd.phy0.0-ap1 del_client {"addr":"aa:aa:aa:aa:aa:01","reason":2,"deauth":true,"ban_time":0}' "$UBUS_CALLS")"
check "rekey skips STAs that reassociated" 0 "$(grep -cE 'aa:02|bb:02' "$UBUS_CALLS")"
check "rekey logged" 1 "$(grep -c '^deauthenticated 2 STAs associated before the recovery (failed 0)' "$LOGS")"

: > "$LOGS"; : > "$UBUS_CALLS"
UBUS_RC=1
rekey_stations
check "rekey counts ubus failures" 1 "$(grep -c '^deauthenticated 0 STAs .*(failed 2)' "$LOGS")"
UBUS_RC=0

: > "$LOGS"; : > "$UBUS_CALLS"
REKEY_AFTER_RECOVERY=0
rekey_stations
check "rekey disabled" 0 "$(cat "$UBUS_CALLS" "$LOGS" | wc -l | tr -d ' ')"
REKEY_AFTER_RECOVERY=1

: > "$LOGS"; : > "$UBUS_CALLS"
UPTIME=30000
rekey_stations
check "nothing to rekey logs nothing" 0 "$(cat "$UBUS_CALLS" "$LOGS" | wc -l | tr -d ' ')"

exit $fail

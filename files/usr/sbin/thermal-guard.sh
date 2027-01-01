#!/bin/sh
# Lightweight thermal guard for CMCC RAX3000Q/QY (2.4 GHz ath11k only).
# Uses kernel ath11k_thermal cooling devices (cur_state = TX duty-cycle OFF percent 0..100).
# cur_state=0 disables firmware mitigation completely (full performance).
# Runs an ash loop sleeping most of the time; < 1 MB RAM.

. /lib/functions.sh

TAG="thermal-guard"

find_cooling_devices() {
	local c
	for c in /sys/class/thermal/cooling_device*; do
		[ -r "$c/type" ] || continue
		if [ "$(cat "$c/type" 2>/dev/null)" = "ath11k_thermal" ]; then
			echo "$c"
		fi
	done
}

set_all_cur_state() {
	local val="$1" c cur max
	for c in $(find_cooling_devices); do
		cur="$(cat "$c/cur_state" 2>/dev/null)"
		[ "$cur" = "$val" ] && continue
		echo "$val" > "$c/cur_state" 2>/dev/null || logger -t "$TAG" -p daemon.warn "failed writing $val to $c/cur_state"
	done
}

reset_coolers() {
	set_all_cur_state 0
}

# Print "soc_c wifi_c" in integer degrees Celsius. wifi_c = -1 if unavailable.
read_temps() {
	local z t tmax=-1000 tz_type soc_c=-1000
	for z in /sys/class/thermal/thermal_zone*; do
		[ -r "$z/temp" ] || continue
		tz_type="$(cat "$z/type" 2>/dev/null)"
		case "$tz_type" in
			*wifi*|*ath11k*) continue ;;
		esac
		t="$(cat "$z/temp" 2>/dev/null)"
		case "$t" in ''|*[!0-9]*) continue ;; esac
		# sanity range 0..150 C in millidegrees
		[ "$t" -gt 0 ] && [ "$t" -lt 150000 ] || continue
		[ "$t" -gt "$tmax" ] && tmax="$t"
	done
	[ "$tmax" -gt 0 ] && soc_c=$(( tmax / 1000 ))

	local h w w_c=-1
	for h in /sys/class/hwmon/hwmon*; do
		[ -r "$h/name" ] || continue
		if [ "$(cat "$h/name" 2>/dev/null)" = "ath11k_hwmon" ] && [ -r "$h/temp1_input" ]; then
			w="$(cat "$h/temp1_input" 2>/dev/null)"
			case "$w" in ''|*[!0-9-]*) continue ;; esac
			if [ "$w" -gt 0 ] && [ "$w" -lt 150000 ]; then
				w_c=$(( w / 1000 ))
			fi
			break
		fi
	done

	echo "$soc_c $w_c"
}

# Evaluate target duty-cycle-off percent for a threshold offset (0 for step-up, -hyst for hold)
eval_pct() {
	local soff="$1" soc="$2" wifi="$3"
	local st1 st2 st3 wt1 wt2 wt3 l1 l2 l3
	config_get st1 main soc_t1 92
	config_get st2 main soc_t2 96
	config_get st3 main soc_t3 100
	config_get wt1 main wifi_t1 88
	config_get wt2 main wifi_t2 93
	config_get wt3 main wifi_t3 97
	config_get l1 main l1_pct 15
	config_get l2 main l2_pct 35
	config_get l3 main l3_pct 60

	st1=$(( st1 + soff )); st2=$(( st2 + soff )); st3=$(( st3 + soff ))
	wt1=$(( wt1 + soff )); wt2=$(( wt2 + soff )); wt3=$(( wt3 + soff ))

	local hit=0
	if [ "$soc" -ge "$st3" ] || { [ "$wifi" -ge 0 ] && [ "$wifi" -ge "$wt3" ]; }; then
		hit="$l3"
	elif [ "$soc" -ge "$st2" ] || { [ "$wifi" -ge 0 ] && [ "$wifi" -ge "$wt2" ]; }; then
		hit="$l2"
	elif [ "$soc" -ge "$st1" ] || { [ "$wifi" -ge 0 ] && [ "$wifi" -ge "$wt1" ]; }; then
		hit="$l1"
	fi
	echo "$hit"
}

apply_target() {
	local new="$1" c cur max wrote=0
	for c in $(find_cooling_devices); do
		max="$(cat "$c/max_state" 2>/dev/null || echo 100)"
		cur="$(cat "$c/cur_state" 2>/dev/null || echo 0)"
		local v="$new"
		[ "$v" -gt "$max" ] && v="$max"
		[ "$v" -lt 0 ] && v=0
		if [ "$cur" != "$v" ]; then
			if echo "$v" > "$c/cur_state" 2>/dev/null; then
				wrote=1
			fi
		fi
	done
	[ "$wrote" = "1" ] && logger -t "$TAG" -p daemon.info "thermal mitigation state -> ${new}% duty-cycle off"
	return 0
}

run_loop() {
	local interval hyst soc wifi target_up target_hold cur cur_pct max
	while true; do
		config_load thermal_guard
		config_get interval main interval 30
		config_get hyst main hysteresis 5
		[ "$interval" -ge 5 ] 2>/dev/null || interval=5
		[ "$hyst" -ge 0 ] 2>/dev/null || hyst=5

		if [ -n "$(find_cooling_devices)" ]; then
			temps="$(read_temps)"
			soc="${temps%% *}"
			wifi="${temps##* }"
			if [ "$soc" -ge 0 ] 2>/dev/null; then
				target_up="$(eval_pct 0 "$soc" "$wifi")"
				target_hold="$(eval_pct $(( -hyst )) "$soc" "$wifi")"

				# Determine current effective level percent from first cooling device
				cur_pct=0
				for c in $(find_cooling_devices); do
					cur_pct="$(cat "$c/cur_state" 2>/dev/null || echo 0)"
					break
				done
				case "$cur_pct" in ''|*[!0-9]*) cur_pct=0 ;; esac

				local new="$cur_pct"
				if [ "$target_up" -gt "$cur_pct" ]; then
					new="$target_up"
				elif [ "$target_hold" -lt "$cur_pct" ]; then
					new="$target_hold"
				fi

				# Clamp to max_state
				for c in $(find_cooling_devices); do
					max="$(cat "$c/max_state" 2>/dev/null || echo 100)"
					[ "$new" -gt "$max" ] && new="$max"
					break
				done
				apply_target "$new"
			fi
		fi

		sleep "$interval" &
		wait $! 2>/dev/null || true
	done
}

trap 'reset_coolers; exit 0' TERM INT

case "${1:-run}" in
	reset)
		reset_coolers
		;;
	run)
		run_loop
		;;
	*)
		echo "Usage: $0 {run|reset}" >&2
		exit 1
		;;
esac

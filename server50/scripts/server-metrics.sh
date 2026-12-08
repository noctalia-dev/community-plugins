#!/bin/sh
# server-metrics.sh - one-line JSON snapshot for the Noctalia server widget.
# Read-only: touches nothing except a small CPU-usage cache in $XDG_RUNTIME_DIR.
set -u

CACHE="${XDG_RUNTIME_DIR:-/tmp}/server-metrics-cpu"

# --- CPU usage: delta between two /proc/stat reads -------------------------
set -- $(awk '/^cpu /{t=0; for(i=2;i<=NF;i++) t+=$i; print $5+$6, t}' /proc/stat)
idle=${1:-0}
total=${2:-0}
cpu_pct=null
if [ -r "$CACHE" ]; then
  read -r pidle ptotal < "$CACHE" 2>/dev/null || true
  if [ -n "${pidle:-}" ] && [ -n "${ptotal:-}" ]; then
    dt=$((total - ptotal))
    di=$((idle - pidle))
    if [ "$dt" -gt 0 ]; then
      cpu_pct=$(( (1000 * (dt - di) / dt + 5) / 10 ))
    fi
  fi
fi
printf '%s %s\n' "$idle" "$total" > "$CACHE" 2>/dev/null || true

# --- CPU temperature: prefer coretemp (package), then Dell SMM, then acpitz --
pick_temp() {
  max=""
  for f in /sys/class/hwmon/hwmon*/temp*_input; do
    [ -r "$f" ] || continue
    d=$(cat "${f%/*}/name" 2>/dev/null) || continue
    [ "$d" = "$1" ] || continue
    raw=$(cat "$f" 2>/dev/null) || continue
    v=$((raw / 1000))
    [ "$v" -gt 0 ] || continue
    if [ -z "$max" ] || [ "$v" -gt "$max" ]; then max=$v; fi
  done
  printf '%s' "$max"
}
cpu_temp=null
for drv in coretemp dell_smm acpitz; do
  t=$(pick_temp "$drv")
  if [ -n "$t" ]; then cpu_temp=$t; break; fi
done

# --- Memory ----------------------------------------------------------------
mem=$(awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} END{printf "%d %d", t, a}' /proc/meminfo)
mem_total_kb=${mem% *}
mem_avail_kb=${mem#* }
ram_used_mb=$(( (mem_total_kb - mem_avail_kb) / 1024 ))
ram_total_mb=$(( mem_total_kb / 1024 ))
ram_pct=$(( 100 * (mem_total_kb - mem_avail_kb) / mem_total_kb ))

swap=$(awk '/^SwapTotal:/{t=$2} /^SwapFree:/{f=$2} END{printf "%d %d", t, f}' /proc/meminfo)
swap_total_kb=${swap% *}
swap_free_kb=${swap#* }
swap_used_mb=$(( (swap_total_kb - swap_free_kb) / 1024 ))

# --- Load / uptime ---------------------------------------------------------
load=$(awk '{printf "%s,%s,%s", $1, $2, $3}' /proc/loadavg)
uptime_s=$(awk '{printf "%d", $1}' /proc/uptime)

# --- Disk ------------------------------------------------------------------
disk_pct() { df -P -k "$1" 2>/dev/null | awk 'NR==2{gsub("%","",$5); printf "%d", $5}'; }
disk_used_gb() { df -P -k "$1" 2>/dev/null | awk 'NR==2{printf "%d", $3/1048576}'; }
root_pct=$(disk_pct /); root_used=$(disk_used_gb /)
DISK_PATH="${DISK_PATH:-/srv}"
srv_pct=$(disk_pct "$DISK_PATH"); srv_used=$(disk_used_gb "$DISK_PATH")
[ -n "$root_pct" ] || root_pct=null
[ -n "$srv_pct" ] || srv_pct=null
[ -n "$root_used" ] || root_used=null
[ -n "$srv_used" ] || srv_used=null

# --- Battery ---------------------------------------------------------------
bat_pct=null
bat_status=""
for b in /sys/class/power_supply/BAT*; do
  [ -r "$b/capacity" ] || continue
  bat_pct=$(cat "$b/capacity" 2>/dev/null)
  bat_status=$(cat "$b/status" 2>/dev/null)
  break
done
[ -n "$bat_pct" ] || bat_pct=null

# --- Containers (needs docker group; silently null otherwise) --------------
c_running=null
c_total=null
if command -v docker >/dev/null 2>&1 && docker ps -q >/dev/null 2>&1; then
  c_running=$(docker ps -q 2>/dev/null | wc -l | tr -d ' ')
  c_total=$(docker ps -aq 2>/dev/null | wc -l | tr -d ' ')
fi

# --- Emit ------------------------------------------------------------------
exec jq -cn \
  --argjson ts "$(date +%s%3N)" \
  --arg host "$(uname -n)" \
  --argjson uptime "$uptime_s" \
  --argjson load "[$load]" \
  --argjson cpu_pct "$cpu_pct" \
  --argjson cpu_temp "$cpu_temp" \
  --argjson ram_used "$ram_used_mb" \
  --argjson ram_total "$ram_total_mb" \
  --argjson ram_pct "$ram_pct" \
  --argjson swap_used "$swap_used_mb" \
  --argjson root_pct "$root_pct" \
  --argjson root_used "$root_used" \
  --argjson srv_pct "$srv_pct" \
  --argjson srv_used "$srv_used" \
  --argjson bat_pct "$bat_pct" \
  --arg bat_status "$bat_status" \
  --argjson c_running "$c_running" \
  --argjson c_total "$c_total" \
  '{
    ts: $ts,
    host: $host,
    uptime_s: $uptime,
    load: $load,
    cpu: { pct: $cpu_pct, temp_c: $cpu_temp },
    ram: { used_mb: $ram_used, total_mb: $ram_total, pct: $ram_pct },
    swap_used_mb: $swap_used,
    disk: { root_pct: $root_pct, root_used_gb: $root_used, srv_pct: $srv_pct, srv_used_gb: $srv_used },
    battery: { pct: $bat_pct, status: $bat_status },
    containers: { running: $c_running, total: $c_total }
  }'

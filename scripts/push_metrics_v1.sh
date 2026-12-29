#!/data/data/com.termux/files/usr/bin/bash
export PATH="/data/data/com.termux/files/usr/bin:$PATH"

# Load credentials from same folder or $HOME/.grafana.env
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
[ -f "$SCRIPT_DIR/.grafana.env" ] && source "$SCRIPT_DIR/.grafana.env"
[ -f "$HOME/.grafana.env" ] && source "$HOME/.grafana.env"

URL="${URL:-https://prometheus-prod-43-prod-ap-south-1.grafana.net/api/v1/push/influx/write?precision=ns}"
GC_USER="${GC_USER:-<INSTANCE_ID>}"
GC_TOKEN="${GC_TOKEN:-<API_TOKEN>}"
HOST="${HOST:-headunit}"
INSTANCE="${INSTANCE:-car}"
BUF="${BUF:-$HOME/.metrics_buffer}"
LOG_FILE="${LOG_FILE:-$HOME/.push_metrics.log}"
MAX_LOG_LINES="${MAX_LOG_LINES:-2000}"
LOG_MAX_BYTES="${LOG_MAX_BYTES:-1048576}"
LOG_ROTATIONS="${LOG_ROTATIONS:-5}"
DISK_PATH="${DISK_PATH:-/data}"
MAX_LINES="${MAX_LINES:-50000}"
DRY_RUN="${DRY_RUN:-0}"

# Optional: Set OBD_HOST="192.168.0.10" OBD_PORT="35000" in .grafana.env if using Wi-Fi ELM327
OBD_HOST="${OBD_HOST:-}"
OBD_PORT="${OBD_PORT:-35000}"

# Local node_exporter metrics endpoint (override with PROM_EXPORTER_URL in .grafana.env)
PROM_EXPORTER_URL="${PROM_EXPORTER_URL:-http://localhost:9100/metrics}"
METRIC_SOURCE="${METRIC_SOURCE:-push_metrics_v1}"

# Escape special characters for use as an InfluxDB tag value.
source_tag="$METRIC_SOURCE"
source_tag=${source_tag//\\/\\\\}
source_tag=${source_tag//,/\,}
source_tag=${source_tag// /\\ }
source_tag=${source_tag//=/\\=}

instance_tag="$INSTANCE"
instance_tag=${instance_tag//\\/\\\\}
instance_tag=${instance_tag//,/\,}
instance_tag=${instance_tag// /\\ }
instance_tag=${instance_tag//=/\\=}

rotate_log() {
  [ -f "$LOG_FILE" ] || return 0
  [ "$LOG_ROTATIONS" -gt 0 ] 2>/dev/null || return 0
  [ "$LOG_MAX_BYTES" -gt 0 ] 2>/dev/null || return 0

  local log_bytes
  log_bytes=$(wc -c < "$LOG_FILE" 2>/dev/null | tr -d ' ')
  [ "$log_bytes" -ge "$LOG_MAX_BYTES" ] 2>/dev/null || return 0

  local i=$((LOG_ROTATIONS - 1))
  rm -f "${LOG_FILE}.${LOG_ROTATIONS}"
  while [ "$i" -ge 1 ]; do
    [ -f "${LOG_FILE}.${i}" ] && mv -f "${LOG_FILE}.${i}" "${LOG_FILE}.$((i + 1))"
    i=$((i - 1))
  done
  mv -f "$LOG_FILE" "$LOG_FILE.1"
  : > "$LOG_FILE"
}

log() {
  rotate_log
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" | tee -a "$LOG_FILE"

  if [ "$MAX_LOG_LINES" -gt 0 ] 2>/dev/null && [ -f "$LOG_FILE" ]; then
    tail -n "$MAX_LOG_LINES" "$LOG_FILE" > "${LOG_FILE}.tmp" && mv "${LOG_FILE}.tmp" "$LOG_FILE"
  fi
}

add_field() {
  local key="$1"
  local val="$2"
  local suffix="${3:-}"
  if [ -n "$val" ]; then
    fields="${fields:+$fields,}${key}=${val}${suffix}"
  fi
}

ts=$(date +%s%N)
fields=""
payload_lines=""

# --- 1. Linux Kernel: Memory, Swap, Uptime, Load ---
mem_total=$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null)
mem_avail=$(awk '/^MemAvailable:/{print $2}' /proc/meminfo 2>/dev/null)
if [ -z "$mem_avail" ]; then
  mem_avail=$(awk '/^(MemFree|Buffers|Cached):/{sum+=$2} END{print sum}' /proc/meminfo 2>/dev/null)
fi
swap_total=$(awk '/^SwapTotal:/{print $2}' /proc/meminfo 2>/dev/null)
swap_free=$(awk '/^SwapFree:/{print $2}' /proc/meminfo 2>/dev/null)
uptime_s=$(cut -d' ' -f1 /proc/uptime 2>/dev/null)
load1=$(cut -d' ' -f1 /proc/loadavg 2>/dev/null)
load5=$(cut -d' ' -f2 /proc/loadavg 2>/dev/null)
procs_run=$(awk '/^procs_running/{print $2}' /proc/stat 2>/dev/null)

add_field "mem_total_kb" "$mem_total" "i"
add_field "mem_avail_kb" "$mem_avail" "i"
add_field "swap_total_kb" "$swap_total" "i"
add_field "swap_free_kb" "$swap_free" "i"
add_field "uptime_s" "$uptime_s"
add_field "load1" "$load1"
add_field "load5" "$load5"
add_field "procs_running" "$procs_run" "i"

# --- 2. Storage & CPU Frequency / Thermal ---
disk_pct=$(df -P "$DISK_PATH" 2>/dev/null | awk 'NR==2{gsub("%","",$5); print $5}')
disk_avail_kb=$(df -P "$DISK_PATH" 2>/dev/null | awk 'NR==2{print $4}')
add_field "disk_used_pct" "$disk_pct"
add_field "disk_avail_kb" "$disk_avail_kb" "i"

cpu_khz=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null)
if [ -n "$cpu_khz" ] && [ "$cpu_khz" -gt 0 ] 2>/dev/null; then
  add_field "cpu_mhz" "$((cpu_khz / 1000))" "i"
fi

temp=$(cat /sys/class/thermal/thermal_zone*/temp 2>/dev/null | sort -n | tail -1)
if [ -n "$temp" ]; then
  temp_c=$(awk -v t="$temp" 'BEGIN{ if (t > 1000) t = t/1000; printf "%.2f", t }')
  add_field "temp_c" "$temp_c"
fi

# --- 3. Network Interface Traffic (Wi-Fi + Cellular) ---
net_rx=$(awk '/(wlan0|rmnet|ccmni|eth0)/{rx+=$2} END{print rx+0}' /proc/net/dev 2>/dev/null)
net_tx=$(awk '/(wlan0|rmnet|ccmni|eth0)/{tx+=$10} END{print tx+0}' /proc/net/dev 2>/dev/null)
add_field "net_rx_bytes" "$net_rx" "i"
add_field "net_tx_bytes" "$net_tx" "i"

# --- 4. GPS Location, Speed & Altitude (via Termux:API) ---
if command -v termux-location >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  gps_json=$(timeout 4 termux-location -p gps -r last 2>/dev/null)
  if [ -n "$gps_json" ]; then
    lat=$(echo "$gps_json" | jq -r '.latitude // empty' 2>/dev/null)
    lon=$(echo "$gps_json" | jq -r '.longitude // empty' 2>/dev/null)
    spd=$(echo "$gps_json" | jq -r '.speed // empty' 2>/dev/null)
    alt=$(echo "$gps_json" | jq -r '.altitude // empty' 2>/dev/null)
    acc=$(echo "$gps_json" | jq -r '.accuracy // empty' 2>/dev/null)
    if [ -n "$lat" ] && [ -n "$lon" ]; then
      spd_kmh=$(awk -v s="${spd:-0}" 'BEGIN{printf "%.1f", s * 3.6}')
      add_field "lat" "$lat"
      add_field "lon" "$lon"
      add_field "speed_kmh" "$spd_kmh"
      add_field "alt_m" "${alt:-0}"
      add_field "gps_acc_m" "$acc"
    fi
  fi
fi

# --- 5. Wi-Fi RSSI & Link Speed (via Termux:API) ---
if command -v termux-wifi-connectioninfo >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  wifi_json=$(timeout 3 termux-wifi-connectioninfo 2>/dev/null)
  rssi=$(echo "$wifi_json" | jq -r '.rssi // empty' 2>/dev/null)
  link_mbps=$(echo "$wifi_json" | jq -r '.link_speed_mbps // empty' 2>/dev/null)
  if [ -n "$rssi" ] && [ "$rssi" -gt -120 ] 2>/dev/null; then
    add_field "wifi_rssi_dbm" "$rssi" "i"
    add_field "wifi_link_mbps" "$link_mbps" "i"
  fi
fi

# --- 6. Head Unit MCU / CAN Bus System Properties ---
mcu_temp=$(getprop sys.mcu.temp 2>/dev/null)
[ -z "$mcu_temp" ] && mcu_temp=$(getprop persist.mcu.temp 2>/dev/null)
add_field "mcu_temp_c" "$mcu_temp"

acc_on=$(getprop sys.car.acc 2>/dev/null)
[ -z "$acc_on" ] && acc_on=$(getprop persist.sys.acc 2>/dev/null)
if [ "$acc_on" = "1" ] || [ "$acc_on" = "true" ]; then
  add_field "car_acc" "1" "i"
elif [ "$acc_on" = "0" ] || [ "$acc_on" = "false" ]; then
  add_field "car_acc" "0" "i"
fi

rev_gear=$(getprop sys.car.reverse 2>/dev/null)
if [ "$rev_gear" = "1" ] || [ "$rev_gear" = "true" ]; then
  add_field "car_reverse" "1" "i"
elif [ "$rev_gear" = "0" ] || [ "$rev_gear" = "false" ]; then
  add_field "car_reverse" "0" "i"
fi

# --- 7. Optional Wi-Fi ELM327 OBD-II Telemetry (Battery Voltage, Coolant) ---
if [ -n "$OBD_HOST" ] && command -v nc >/dev/null 2>&1; then
  obd_volt=$(printf "ATRV\r" | nc -w 2 "$OBD_HOST" "$OBD_PORT" 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | head -1)
  add_field "obd_battery_v" "$obd_volt"

  cool_hex=$(printf "0105\r" | nc -w 2 "$OBD_HOST" "$OBD_PORT" 2>/dev/null | grep -oE '41 05 [0-9A-Fa-f]{2}' | awk '{print $3}' | head -1)
  if [ -n "$cool_hex" ]; then
    cool_c=$((16#$cool_hex - 40))
    add_field "obd_coolant_c" "$cool_c" "i"
  fi
fi

# Build primary headunit measurement line if fields were collected
if [ -n "$fields" ]; then
  payload_lines="headunit,host=${HOST},source=${source_tag},instance=${instance_tag} ${fields} ${ts}"
fi

# --- 8. Scrape ALL Metrics from Local Prometheus Exporter ---
if [ -n "$PROM_EXPORTER_URL" ]; then
  prom_data=$(curl -sf -m 5 "$PROM_EXPORTER_URL" 2>/dev/null)
  if [ -n "$prom_data" ]; then
    prom_lines=$(echo "$prom_data" | awk -v host="$HOST" -v source="$source_tag" -v instance="$instance_tag" -v ts="$ts" '
      /^#/ || NF < 2 { next }
      {
        # Split line into metric_with_labels and value (handles spaces inside quoted labels)
        line = $0
        sub(/^[ \t]+/, "", line)
        sub(/[ \t]+$/, "", line)

        val = ""
        raw_name = ""

        # If line has labels {...}
        if (match(line, /\{[^}]*\}/)) {
          raw_name = substr(line, 1, RSTART - 1)
          label_str = substr(line, RSTART + 1, RLENGTH - 2)
          rest = substr(line, RSTART + RLENGTH)
          sub(/^[ \t]+/, "", rest)
          split(rest, parts, /[ \t]+/)
          val = parts[1]

          # Convert Prometheus labels (k="v",...) to Influx tags (k=v,...)
          tags = ""
          while (match(label_str, /[a-zA-Z_][a-zA-Z0-9_]*="[^"]*"/)) {
            pair = substr(label_str, RSTART, RLENGTH)
            eq_pos = index(pair, "=")
            k = substr(pair, 1, eq_pos - 1)
            v = substr(pair, eq_pos + 2, length(pair) - eq_pos - 2)
            # Escape Influx tag special chars: backslash, comma, space, equals
            gsub(/\\/, "\\\\", v)
            gsub(/,/, "\\,", v)
            gsub(/ /, "\\ ", v)
            gsub(/=/, "\\=", v)
            if (length(v) > 0 && k != "host" && k != "source" && k != "instance") {
              tags = tags "," k "=" v
            }
            label_str = substr(label_str, RSTART + RLENGTH)
          }
        } else {
          split(line, parts, /[ \t]+/)
          raw_name = parts[1]
          val = parts[2]
          tags = ""
        }

        # Skip non-numeric values (NaN, +Inf, -Inf)
        if (val !~ /^-?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?$/) next
        if (raw_name == "") next

        printf "%s,host=%s,source=%s,instance=%s%s value=%s %s\n", raw_name, host, source, instance, tags, val, ts
      }
    ')
    if [ -n "$prom_lines" ]; then
      payload_lines="${payload_lines:+${payload_lines}
}${prom_lines}"
    fi
  fi
fi

# Abort cleanly if zero metrics were collected
if [ -z "$payload_lines" ]; then
  log "ERROR: No metrics collected"
  exit 1
fi

if [ "$DRY_RUN" = "1" ]; then
  log "DRY_RUN: $(echo "$payload_lines" | wc -l | tr -d ' ') line(s) generated"
  echo "$payload_lines" | head -n 30
  exit 0
fi

printf "%s\n" "$payload_lines" >> "$BUF"
tail -n "$MAX_LINES" "$BUF" > "$BUF.tmp" && mv "$BUF.tmp" "$BUF"
buffered_count=$(wc -l < "$BUF" | tr -d ' ')

resp_file=$(mktemp)
err_file=$(mktemp)
http_code=$(curl -sS -o "$resp_file" -w "%{http_code}" -m 20 \
  -u "${GC_USER}:${GC_TOKEN}" \
  --data-binary @"$BUF" \
  "$URL" 2>"$err_file")
curl_exit=$?
resp_body=$(tr '\n' ' ' < "$resp_file")
curl_err=$(tr '\n' ' ' < "$err_file")
rm -f "$resp_file" "$err_file"

if [ "$curl_exit" -eq 0 ] && [ "$http_code" -ge 200 ] && [ "$http_code" -lt 300 ]; then
  : > "$BUF"
  log "OK: Pushed $buffered_count line(s) (HTTP $http_code)"
else
  log "ERROR: Push failed (curl_exit=$curl_exit, http_code=$http_code, err=$curl_err, resp=$resp_body)"
  exit 1
fi

#!/data/data/com.termux/files/usr/bin/bash

export PATH="${PREFIX:-/data/data/com.termux/files/usr}/bin:$PATH"

NODE_EXPORTER="$HOME/node_exporter/node_exporter"
LOG_FILE="$HOME/node_exporter/node_exporter.log"
PID_FILE="$HOME/node_exporter/node_exporter.pid"

if command -v termux-wake-lock >/dev/null 2>&1; then
  termux-wake-lock
else
  printf 'termux-wake-lock is not available; node_exporter will start without an acquired wake lock\n' >&2
fi

if [ ! -x "$NODE_EXPORTER" ]; then
  printf 'node_exporter not found or not executable: %s\n' "$NODE_EXPORTER" >&2
  exit 1
fi

# Avoid starting a second copy if the boot script runs more than once.
if [ -r "$PID_FILE" ]; then
  pid="$(cat "$PID_FILE" 2>/dev/null)"
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    exit 0
  fi
  rm -f "$PID_FILE"
fi

nohup "$NODE_EXPORTER" >> "$LOG_FILE" 2>&1 &
pid=$!
printf '%s\n' "$pid" > "$PID_FILE"

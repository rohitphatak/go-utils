#!/data/data/com.termux/files/usr/bin/bash

export PATH="${PREFIX:-/data/data/com.termux/files/usr}/bin:$PATH"

OUTPUT_DIR="${LOGCAT_OUTPUT_DIR:-$HOME/logcat_exports}"
LOGCAT_FORMAT="${LOGCAT_FORMAT:-threadtime}"
LOGCAT_FILTER="${LOGCAT_FILTER:-}"
OUTPUT_FILE="${1:-}"

if ! command -v logcat >/dev/null 2>&1; then
  printf 'logcat is not available in PATH.\n' >&2
  printf 'On Termux, use the Android logcat implementation provided by toybox, or run this script through an environment that exposes logcat.\n' >&2
  exit 1
fi

mkdir -p "$OUTPUT_DIR" || exit 1

if [ -z "$OUTPUT_FILE" ]; then
  timestamp="$(date '+%Y%m%d-%H%M%S')"
  OUTPUT_FILE="$OUTPUT_DIR/logcat-$timestamp.txt"
fi

# Create it through the shell so relative output paths and parent directories
# are handled consistently.
if [ "$(dirname "$OUTPUT_FILE")" != "." ]; then
  mkdir -p "$(dirname "$OUTPUT_FILE")" || exit 1
fi

logcat_args=(-d -v "$LOGCAT_FORMAT")
if [ -n "$LOGCAT_FILTER" ]; then
  # Filters are passed as one argument so values containing colons remain intact.
  logcat_args+=("$LOGCAT_FILTER")
fi

if logcat "${logcat_args[@]}" > "$OUTPUT_FILE" 2> "${OUTPUT_FILE}.error"; then
  rm -f "${OUTPUT_FILE}.error"
  printf 'Logcat exported to %s\n' "$OUTPUT_FILE"
else
  status=$?
  printf 'Failed to export logcat to %s (exit status %s).\n' "$OUTPUT_FILE" "$status" >&2
  [ -s "${OUTPUT_FILE}.error" ] && sed 's/^/logcat: /' "${OUTPUT_FILE}.error" >&2
  exit "$status"
fi

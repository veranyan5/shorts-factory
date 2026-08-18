#!/bin/bash
#
# Uploads what is approved, a little at a time, without anyone watching.
#
# The problem this solves is not that uploading is slow. It is that the
# channel's own limit rolls over 24 hours and tightens on bursts, so a queue
# wants to be spread across the day — and a Mac cannot be relied on to hold a
# process for that long. Closing the lid sleeps it, and this machine sleeps
# after a minute of idle anyway.
#
# So instead of one long run that must survive, this installs many short runs
# that need not. Each one uploads at most a couple of videos and exits. The
# queue lives on disk, every upload is recorded the moment it succeeds, and a
# run that finds nothing to do costs a second — so a missed run is nothing to
# recover from.
#
# It does not wake a sleeping Mac by itself. launchd runs a missed job when
# the machine next wakes, which for an overnight sleep means the whole queue
# arrives at once in the morning — the burst this is meant to avoid. To have
# it actually run through the night, schedule the wakes too (needs sudo):
#
#   sudo pmset repeat wakeorpoweron MTWRFSU 09:00:00
#
# One macOS obstacle it cannot remove for you. A background job gets no
# access to Desktop, Documents or Downloads, and this project lives on the
# Desktop — so the run is refused before it starts, silently, with
# "Operation not permitted". Granting it is a manual step in System Settings,
# and the install below checks whether it has been done rather than leaving
# it to be discovered in an empty log. A compiled binary is scheduled rather
# than `dart run` partly for this: the permission is then granted to this
# project's own binary instead of to the whole Dart SDK.
#
# Usage:
#   tool/schedule_publishing.sh install [every-minutes] [per-run] [privacy]
#
# privacy is private (default), unlisted or public. "public" also drops the
# scheduled slots from config.yaml, because YouTube accepts a publish time
# only on a private video: asking for both is a contradiction, and the
# hourly cadence already spreads them.
#   tool/schedule_publishing.sh status
#   tool/schedule_publishing.sh uninstall

set -euo pipefail

LABEL="com.shortsfactory.publish"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="gui/$(id -u)/$LABEL"

case "${1:-}" in
  install)
    EVERY="${2:-60}"
    PER_RUN="${3:-2}"
    PRIVACY="${4:-private}"

    case "$PRIVACY" in
      private|unlisted|public) ;;
      *) echo "privacy must be private, unlisted or public." >&2; exit 64 ;;
    esac

    if ! command -v dart >/dev/null; then
      echo "dart is not on PATH — run this from a shell where it is." >&2
      exit 1
    fi

    # Compiled rather than `dart run`: launchd starts jobs with a near-empty
    # PATH and no pub cache to speak of, a scheduled job should not be
    # compiling anything, and the disk-access grant below then applies to one
    # binary instead of to the Dart SDK.
    echo "==> Compiling"
    BIN="$ROOT/bin/shorts-factory"
    (cd "$ROOT" && dart compile exe bin/shorts_factory.dart -o "$BIN" >/dev/null)

    # Public and a scheduled publish time cannot both be honoured, so asking
    # for public means going live on upload.
    NOW_ARG=""
    if [ "$PRIVACY" = "public" ]; then
      NOW_ARG="
    <string>--now</string>"
    fi

    mkdir -p "$HOME/Library/LaunchAgents" "$ROOT/logs"
    cat > "$PLIST" <<PLIST_END
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$BIN</string>
    <string>--publish</string>
    <string>--max-uploads</string>
    <string>$PER_RUN</string>
    <string>--privacy</string>
    <string>$PRIVACY</string>$NOW_ARG
  </array>
  <key>WorkingDirectory</key><string>$ROOT</string>
  <key>StartInterval</key><integer>$((EVERY * 60))</integer>
  <key>RunAtLoad</key><false/>
  <key>StandardOutPath</key><string>$ROOT/logs/scheduled-publish.log</string>
  <key>StandardErrorPath</key><string>$ROOT/logs/scheduled-publish.log</string>
</dict>
</plist>
PLIST_END

    launchctl bootout "$TARGET" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$PLIST"

    echo "Installed. Every $EVERY minutes it uploads up to $PER_RUN video(s)"
    if [ "$PRIVACY" = "public" ]; then
      echo "as PUBLIC, live the moment each one finishes."
    else
      echo "as $PRIVACY."
    fi
    echo
    echo "  log      : $ROOT/logs/scheduled-publish.log"
    echo "  status   : $0 status"
    echo "  stop     : $0 uninstall"
    echo

    # Run it once now and read the log, because the failure this catches is
    # silent: the job starts, is refused access to the project, and writes
    # nothing anyone would connect to a permission.
    echo "==> Checking it can actually read the project"
    : > "$ROOT/logs/scheduled-publish.log"
    launchctl kickstart -k "$TARGET" >/dev/null 2>&1 || true
    sleep 6

    if grep -qi "operation not permitted" "$ROOT/logs/scheduled-publish.log"; then
      echo
      echo "  BLOCKED by macOS privacy protection."
      echo
      echo "  This project is on the Desktop, and background jobs get no"
      echo "  access to it until you say so. One time, in:"
      echo
      echo "    System Settings > Privacy & Security > Full Disk Access"
      echo
      echo "  add this file with the + button, and switch it on:"
      echo
      echo "    $BIN"
      echo
      echo "  In the file picker press Cmd-Shift-G and paste that path."
      echo "  Then run: $0 status"
    else
      echo "  Fine — it read the project and ran."
    fi

    echo
    echo "It runs only while the Mac is awake. To have it run overnight too:"
    echo "  sudo pmset repeat wakeorpoweron MTWRFSU 09:00:00"
    ;;

  status)
    if launchctl print "$TARGET" >/dev/null 2>&1; then
      echo "Installed and loaded:"
      launchctl print "$TARGET" | grep -E "state|last exit code|run interval" || true
      echo
      echo "Last run:"
      tail -8 "$ROOT/logs/scheduled-publish.log" 2>/dev/null || true
      if grep -qi "operation not permitted" \
          "$ROOT/logs/scheduled-publish.log" 2>/dev/null; then
        echo
        echo "Still blocked — grant Full Disk Access to:"
        echo "  $ROOT/bin/shorts-factory"
      fi
    else
      echo "Not installed."
    fi
    ;;

  uninstall)
    launchctl bootout "$TARGET" 2>/dev/null || true
    rm -f "$PLIST"
    echo "Removed. Scheduled wakes, if any, stay — clear them with:"
    echo "  sudo pmset repeat cancel"
    ;;

  *)
    sed -n '3,26p' "$0"
    exit 64
    ;;
esac

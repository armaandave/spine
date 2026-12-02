#!/usr/bin/env bash
# The daily Trending job on HomeMac: launchd runs scripts/trending/run.py at 6:00 each morning
# (com.armaan.spine-trending), from the main checkout, which shipping keeps on myapp-main. A Mac
# asleep at 6:00 runs it when it wakes. scripts/trending/README.md says what it does.
#
# Usage: scripts/trending/install.sh             install or update the job
#        scripts/trending/install.sh token       save the login `claude setup-token` printed
#                                                (paste it, then press Return)
#        scripts/trending/install.sh uninstall   remove the job
set -euo pipefail

label=com.armaan.spine-trending
plist="$HOME/Library/LaunchAgents/$label.plist"
domain="gui/$(id -u)"
main_root=$(cd "$(git -C "$(dirname "$0")" rev-parse --path-format=absolute --git-common-dir)/.." && pwd)
log="$HOME/.local/state/spine-trending/launchd.log"
token_file="$HOME/.config/spine-trending/claude-token"

case "${1:-}" in
  token)
    mkdir -p "$(dirname "$token_file")"
    chmod 700 "$(dirname "$token_file")"
    read -rs -p "Paste the token from claude setup-token: " token
    echo
    # A token copied from a wrapped terminal line picks up spaces; a token has none.
    token=${token//[[:space:]]/}
    [ -n "$token" ] || { echo "No token given; nothing saved." >&2; exit 1; }
    (umask 077 && printf '%s\n' "$token" > "$token_file")
    echo "Saved. The job's Claude runs use it from now on."
    exit 0
    ;;
  uninstall)
    launchctl bootout "$domain/$label" 2>/dev/null || true
    rm -f "$plist"
    echo "Removed the daily Trending job. Its answers stay in ~/.local/state/spine-trending."
    exit 0
    ;;
  "") ;;
  *) sed -n '2,9p' "$0"; exit 2 ;;
esac

mkdir -p "$(dirname "$plist")" "$(dirname "$log")"
cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$label</string>
	<key>ProgramArguments</key>
	<array>
		<string>/usr/bin/python3</string>
		<string>-I</string>
		<string>$main_root/scripts/trending/run.py</string>
	</array>
	<key>WorkingDirectory</key>
	<string>$main_root</string>
	<key>EnvironmentVariables</key>
	<dict>
		<key>PATH</key>
		<string>$HOME/.local/bin:/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
	</dict>
	<key>StartCalendarInterval</key>
	<dict>
		<key>Hour</key>
		<integer>6</integer>
		<key>Minute</key>
		<integer>0</integer>
	</dict>
	<key>Nice</key>
	<integer>10</integer>
	<key>StandardOutPath</key>
	<string>$log</string>
	<key>StandardErrorPath</key>
	<string>$log</string>
</dict>
</plist>
EOF
launchctl bootout "$domain/$label" 2>/dev/null || true
launchctl bootstrap "$domain" "$plist"
echo "Installed: $main_root/scripts/trending/run.py runs every day at 6:00 (log: $log)."
[ -f "$token_file" ] || echo "No saved login yet: run claude setup-token, then scripts/trending/install.sh token."

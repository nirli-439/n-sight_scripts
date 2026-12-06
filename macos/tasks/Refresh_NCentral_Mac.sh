#!/bin/bash
# =============================================================================
# Refresh_NCentral_Mac.sh - N-central Mac refresh: agent + Take Control + Apple MDM
# =============================================================================
# For "Take Control does not start / N-central shows the Mac offline" (from Nir's
# ncentral-mac-refresh.sh, 2026-12-06):
#   1. restart the N-central agent + Take Control (MSP Anywhere) launch daemons,
#      and the Take Control per-user agents for the signed-in user
#   2. show the server address the agent uses
#   3. Take Control: show status - or with --clean-take-control wipe it so N-central
#      reinstalls it (first untick "Install Take Control" in the device's Remote
#      Control Settings, run this, then tick it again)
#   4. Apple MDM status + re-show the enrollment prompt (Mac in Apple Business Manager)
#   5. last agent log lines, then check the agent and Take Control are running
#
# Run: sudo bash Refresh_NCentral_Mac.sh [--clean-take-control]
#      Menu item "Refresh N-central + Take Control" (macos/tools/Onboarding_Menu_mac.sh)
#      Also fine as an N-central Script / Automation (runs as root).
# Exit 0 = agent + Take Control running (or Take Control wiped on purpose),
#      1001 = something not running yet (wait ~10 min, check N-central), 1002 = not root.
# =============================================================================

set -o pipefail
readonly EXIT_WARNING=1001 EXIT_CRITICAL=1002
CLEAN_TAKE_CONTROL=${CLEAN_TAKE_CONTROL:-0}
[[ "${1:-}" != --clean-take-control ]] || CLEAN_TAKE_CONTROL=1
[[ $EUID -eq 0 ]] || { echo "CRITICAL: run with sudo"; exit "$EXIT_CRITICAL"; }

AGENT_RE='[Nn]agent|n-able|N-able|N-central|n-central'
TC_RE='MSPAnywhere|[Tt]ake[ ]?[Cc]ontrol'
console_user=$(stat -f%Su /dev/console 2>/dev/null)
console_uid=$(id -u "$console_user" 2>/dev/null)

restart_plist() {   # restart_plist DOMAIN PLIST
    local label; label=$(/usr/libexec/PlistBuddy -c 'Print :Label' "$2" 2>/dev/null)
    echo "Restarting $(basename "$2")${label:+ ($label)} in $1"
    launchctl bootout "$1" "$2" 2>/dev/null || launchctl unload "$2" 2>/dev/null
    sleep 2
    launchctl enable "$1/$label" 2>/dev/null
    launchctl bootstrap "$1" "$2" 2>/dev/null || launchctl load -w "$2" 2>/dev/null
    [[ -z "$label" ]] || launchctl kickstart -k "$1/$label" 2>/dev/null
}

echo "=== 1. Restart N-central agent + Take Control ==="
found=0
for plist in /Library/LaunchDaemons/*.plist; do
    name=$(basename "$plist")
    [[ "$name" =~ $AGENT_RE || "$name" =~ $TC_RE ]] || continue
    if [[ $CLEAN_TAKE_CONTROL == 1 && "$name" =~ $TC_RE ]]; then continue; fi   # wiped below
    restart_plist system "$plist"; found=1
done
# Take Control's screen/helper part runs as the signed-in user (LaunchAgents).
if [[ -n "$console_uid" && "$console_user" != root && "$console_user" != loginwindow && $CLEAN_TAKE_CONTROL != 1 ]]; then
    for plist in /Library/LaunchAgents/*.plist; do
        [[ "$(basename "$plist")" =~ $TC_RE ]] || continue
        restart_plist "gui/$console_uid" "$plist"; found=1
    done
fi
[[ $found == 1 ]] || echo "No N-central / Take Control launch daemons found - is the agent installed?"

echo
echo "=== 2. Server address the agent is using ==="
grep -ihE "server|host|url" /Applications/Mac_agent.app/Contents/Daemon/etc/agent.conf \
    "/Library/N-central Agent/etc/agent.conf" "/Library/N-central Agent/"*.conf 2>/dev/null | sort -u \
    || echo "agent.conf not found - agent may not be installed"

echo
echo "=== 3. Take Control ==="
if [[ $CLEAN_TAKE_CONTROL == 1 ]]; then
    echo "Removing Take Control so N-central reinstalls it"
    for plist in /Library/LaunchDaemons/MSPAnywhere*N-central*.plist; do
        [[ -e "$plist" ]] && { launchctl bootout system "$plist" 2>/dev/null || launchctl unload "$plist" 2>/dev/null; }
    done
    if [[ -n "$console_uid" ]]; then
        for plist in /Library/LaunchAgents/MSPAnywhere*N-central*.plist; do
            [[ -e "$plist" ]] && launchctl bootout "gui/$console_uid" "$plist" 2>/dev/null
        done
    fi
    pkill -f 'Take Control Agent N-able N-central' 2>/dev/null
    # Folder names really end with a space.
    rm -rf "/Library/Take Control Agent N-able N-central " "/Applications/Take Control Agent N-able N-central .app"
    echo "Now tick 'Install Take Control' again in the device's Remote Control Settings in N-central."
else
    ls -d /Applications/Take\ Control* "/Library/Take Control"* 2>/dev/null || echo "Take Control not installed yet"
fi

echo
echo "=== 4. Apple MDM status ==="
profiles status -type enrollment
# If the Mac is in Apple Business Manager, this re-shows the enrollment prompt:
profiles status -type enrollment 2>/dev/null | grep -q 'MDM enrollment: Yes' || profiles renew -type enrollment 2>/dev/null

echo
echo "=== 5. Last agent log lines ==="
tail -n 20 /var/log/N-able/N-agent/*.log 2>/dev/null || tail -n 20 /var/log/nagent.log 2>/dev/null \
    || tail -n 20 "/Library/Logs/N-central Agent/"*.log 2>/dev/null || echo "no agent log found"

echo
echo "=== Result ==="
sleep 10
rc=0
if pgrep -fiq 'nagent|Mac_agent'; then echo "OK   N-central agent running"; else echo "--   N-central agent NOT running"; rc=$EXIT_WARNING; fi
if [[ $CLEAN_TAKE_CONTROL == 1 ]]; then
    echo "--   Take Control removed on purpose - N-central reinstalls it after you tick it again"
elif pgrep -fiq 'MSPAnywhere|Take Control'; then
    echo "OK   Take Control running"
    echo "     Still no remote screen? Screen & System Audio Recording + Accessibility must be ON for Take Control."
else
    echo "--   Take Control NOT running - run again with 'wipe Take Control' so N-central reinstalls it"; rc=$EXIT_WARNING
fi
echo "Wait about 10 minutes, then check the device in N-central."
exit "$rc"

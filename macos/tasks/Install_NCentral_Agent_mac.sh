#!/bin/bash
# Install_NCentral_Agent_mac.sh - N-able N-central agent, silent, macOS 12+ (Intel + Apple Silicon).
#
# Based on N-central's "silent_download_and_install" script for customer 1863 (Helfy).
# Downloads the agent package from our N-central server (N-able's public copy as backup),
# checks it is signed by N-able, hands it the registration settings and waits until the
# agent daemon runs.
#
# REGISTRATION TOKEN: baked in below (same choice as linux/tasks/Install_NCentral_Agent_linux.sh).
#   Renew in N-central > Administration > Defaults > Agent and Probe Settings,
#   replace REGISTRATION_TOKEN and push. Override without editing:
#   sudo NCENTRAL_TOKEN=... bash Install_NCentral_Agent_mac.sh
#
# EXIT: 0 = installed / already running, 1001 = installed but not running yet, 1002 = failed
# RUN:  sudo bash Install_NCentral_Agent_mac.sh      (menu item "N-central agent")
#
# Computer name must be the IA-xxx asset key BEFORE this runs (N-central names the device from it).

SERVER_URL="ncod151.n-able.com"
CUSTOMER_ID="1863"
CUSTOMER_NAME="110fe1106a5950f5d8172124fb7c8f7481971fcf40fbde9a981c5bc7a33f49fd"   # customer GUID from N-central's script
REGISTRATION_TOKEN="${NCENTRAL_TOKEN:-ac28c54b-b97e-1e5b-643c-c36363cac2ed}"
BACKUP_URL="https://sis.n-able.com/GenericFiles/NcentralMacAgent/1.15.0.0/Install_N-central_Agent_v1.15.0.542.pkg"
NABLE_SIGNER="Developer ID Installer: N-able Technologies Inc. (YT3GCGK3Z7)"

# MDM enrollment helper (shows the "enroll this Mac" popup). The agent should install it itself, but
# agent 1.15.0.542 rejects the "HTTP/2 200" answer of its own download server, so no popup ever shows.
# Same file and version the agent asks for (IA-277, 2026-12-28).
# ponytail: pinned version; when N-able moves on, take the new URL from "MDMHelper::GetUrl" in nagent.log
HELPER_URL="https://sis.n-able.com/GenericFiles/DeviceManagementHelper/1.5.1/securityposture_8_setup.pkg"
HELPER_SHA256="22146fb645bd9a66b2feaea4eb51a2d793014537b6eb527a6891a1648c217671"
HELPER_BIN="/Library/DeviceManagementHelper/Controller"

AGENT_BIN="/Library/N-central Agent/nagent"
LABEL="com.n-central.agent"
PLIST="/Library/LaunchDaemons/com.n-central.agent.plist"
PARAMS_FILE="/tmp/ncentral_silent_install.params"   # fixed path the N-able package reads (and deletes)
LOG="/Library/Logs/N-central Agent/nagent.install.log"

fail() { echo "CRITICAL: $*"; exit 1002; }
agent_running() { launchctl print "system/$LABEL" 2>/dev/null | grep -q "state = running"; }
wait_running() {   # wait_running SECONDS
    local i
    for ((i = 0; i < $1; i += 5)); do agent_running && return 0; sleep 5; done
    agent_running
}

signed() { pkgutil --check-signature "$1" 2>/dev/null | grep -qF "$NABLE_SIGNER"; }
install_mdm_helper() {   # never fails the agent install: without it only the MDM popup is missing
    [ -f "$HELPER_BIN" ] && return 0
    local pkg; pkg="$(mktemp -d /tmp/ncentral_helper.XXXXXX)/helper.pkg" || return 0
    if curl -fsSL --retry 3 --retry-delay 5 --connect-timeout 30 --max-time 300 -o "$pkg" "$HELPER_URL" \
        && [ "$(shasum -a 256 "$pkg" | cut -d' ' -f1)" = "$HELPER_SHA256" ] && signed "$pkg" \
        && installer -pkg "$pkg" -target / >/dev/null && [ -f "$HELPER_BIN" ]; then
        echo "OK: MDM enrollment helper installed"
    else
        echo "WARNING: MDM enrollment helper not installed - N-central cannot show the enrollment popup"
    fi
    rm -rf "${pkg%/*}"
}

[ "$(id -u)" -eq 0 ] || fail "run as root (sudo bash $0)"
[[ "$REGISTRATION_TOKEN" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] \
    || fail "registration token is not a valid GUID"
# Before the agent: it reads its enrollment settings once and does not retry until they change.
install_mdm_helper

# Already installed?
if [ -f "$AGENT_BIN" ]; then
    if agent_running; then echo "OK: N-central agent already installed and running"; exit 0; fi
    echo "Agent installed but not running - restarting it"
    launchctl bootstrap system "$PLIST" 2>/dev/null
    launchctl kickstart -k "system/$LABEL" 2>/dev/null
    wait_running 30 && { echo "OK: N-central agent restarted and running"; exit 0; }
    fail "agent is installed but will not start - uninstall with '/Library/N-central Agent/uninstall.tool' and run again"
fi

WORK="$(mktemp -d /tmp/ncentral_agent.XXXXXX)" || fail "cannot create a temp folder"
trap 'rm -rf "$WORK"; rm -f "$PARAMS_FILE"' EXIT
PKG="$WORK/Install_N-central_Agent.pkg"

# Download: our server first (current version), N-able's public copy as backup. Each must be N-able signed.
got=''
for src in "https://$SERVER_URL/download/latest/macosx/N-central/Install_N-central_Agent.pkg" "$BACKUP_URL"; do
    echo "Downloading $src"
    rm -f "$PKG"
    if curl -fsSL --retry 5 --retry-delay 5 --connect-timeout 30 --max-time 900 -o "$PKG" "$src" && signed "$PKG"; then
        got=1; break
    fi
    echo "  failed or not signed by N-able - trying the next source"
done
[ -n "$got" ] || fail "no N-able signed agent package could be downloaded"

# Registration settings for the package. Fixed /tmp path, so remove whatever is there first
# and create it new (noclobber) - never follow a planted file or symlink.
rm -rf "$PARAMS_FILE"
( umask 077; set -C; cat > "$PARAMS_FILE" <<PARAMS
NC_IVPRM_TOKEN="$REGISTRATION_TOKEN"
NC_IVPRM_PROXY=""
NC_IVPRM_SERVER="$SERVER_URL"
NC_IVPRM_PORT="443"
NC_IVPRM_PROTOCOL="https"
NC_IVPRM_ID="$CUSTOMER_ID"
NC_IVPRM_NAME="$CUSTOMER_NAME"
PARAMS
) || fail "cannot write $PARAMS_FILE"

echo "Installing N-central agent..."
installer -pkg "$PKG" -target / || fail "installer failed - see $LOG"

wait_running 120 && { echo "OK: N-central agent installed and running"; exit 0; }
echo "WARNING: installed but the agent is not running yet - see $LOG and 'sudo launchctl print system/$LABEL'"
exit 1001

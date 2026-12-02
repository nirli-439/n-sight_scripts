#!/bin/bash
# =============================================================================
# Install_NCentral_Agent_linux.sh - Silent N-able N-central agent (nagent) install, Ubuntu x86_64
# =============================================================================
#
# SYNOPSIS:
#     Downloads nagent-ubuntuXX_64.tar.gz from Helfy's N-central server and runs
#     its install.sh with the customer/registration settings, then waits for
#     nagent.service to become active.
#
# REGISTRATION TOKEN (never stored in this public repo):
#     - Onboarding menu: asked at run time and passed on stdin (--token-stdin)
#     - Manual:  sudo NCENTRAL_TOKEN=xxxxxxxx-xxxx-... bash Install_NCentral_Agent_linux.sh
#     Token lives in 1Password; renew it in N-central > Administration > Defaults >
#     Agent and Probe Settings (current one expires 2026-12-21).
#
# EXIT CODES:
#     0    = Success (installed now, or already running)
#     1001 = Warning (installed but nagent not active yet)
#     1002 = Critical (no/invalid token, unsupported OS, download or install failure)
#
# EXECUTION:
#     Linux (local):  sudo NCENTRAL_TOKEN=... bash Install_NCentral_Agent_linux.sh
#     Linux (menu):   option "N-central agent" in linux/tools/Onboarding_Menu_linux.sh
#
# NOTES:
#     Platform: Ubuntu 20.04 / 22.04 / 24.04 (newer falls back to the 24.04 agent), x86_64 only
#     Log: /var/log/n-central/install_nagent.log
# =============================================================================

SERVER_URL="ncod151.n-able.com"
CUSTOMER_ID="1863"
CUSTOMER_NAME="110fe1106a5950f5d8172124fb7c8f7481971fcf40fbde9a981c5bc7a33f49fd"   # customer GUID from N-central's installer

fail() { echo "CRITICAL: $*"; exit 1002; }

[ "$(id -u)" -eq 0 ] || fail "run as root (sudo bash $0)"

#Already installed?
if systemctl is-active --quiet nagent 2>/dev/null; then
    echo "OK: N-central agent already installed and running"
    exit 0
fi

#Registration token: stdin (menu) or NCENTRAL_TOKEN (manual)
TOKEN="${NCENTRAL_TOKEN:-}"
if [ "${1:-}" = "--token-stdin" ]; then
    IFS= read -r TOKEN || true
fi
TOKEN="$(printf '%s' "$TOKEN" | tr -d '[:space:]')"
[ -n "$TOKEN" ] || fail "no registration token (set NCENTRAL_TOKEN or use --token-stdin)"
[[ "$TOKEN" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] \
    || fail "registration token does not look like xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"

#Pick the package for this Ubuntu version
[ "$(uname -m)" = "x86_64" ] || fail "only x86_64 is supported (this machine is $(uname -m))"
. /etc/os-release 2>/dev/null
case "${VERSION_ID:-}" in
    20.*) PKG="ubuntu20_64" ;;
    22.*) PKG="ubuntu22_64" ;;
    24.*) PKG="ubuntu24_64" ;;
    *)    PKG="ubuntu24_64"; echo "Ubuntu ${VERSION_ID:-unknown} not listed by N-able - using the 24.04 agent" ;;
esac

#Download
SOURCE="https://$SERVER_URL/download/current/$PKG/N-central/nagent-$PKG.tar.gz"
WORK="$(mktemp -d /tmp/ncentral_agent.XXXXXX)" || fail "mktemp failed"
trap 'rm -rf "$WORK"' EXIT

echo "Downloading $SOURCE"
curl --proto '=https' -fsSL --retry 3 --connect-timeout 30 -o "$WORK/nagent.tar.gz" "$SOURCE" || fail "download failed"
tar -xzf "$WORK/nagent.tar.gz" -C "$WORK" || fail "could not extract the agent package"
[ -f "$WORK/nagent-$PKG/install.sh" ] || fail "install.sh not found in the agent package"

#Install silently (install.sh must run from its own folder)
echo "Installing N-central agent ($PKG)..."
( cd "$WORK/nagent-$PKG" && bash ./install.sh \
    -c "$CUSTOMER_NAME" -i "$CUSTOMER_ID" -s "$SERVER_URL" -p https -a 443 -t "$TOKEN" ) \
    || fail "install.sh failed - see /var/log/n-central/install_nagent.log"

#Verify the service (up to 2 minutes)
for _ in $(seq 1 24); do
    if systemctl is-active --quiet nagent; then
        echo "OK: N-central agent installed and running"
        exit 0
    fi
    sleep 5
done
echo "WARNING: installed but nagent not active yet - see /var/log/n-central/install_nagent.log and: systemctl status nagent"
exit 1001

#!/bin/bash
# Enable_IT_SSH_mac.sh - turn on Remote Login and authorize the IT public SSH key
# for the admin who runs the onboarding (normally "user"). Creates no account.
#
#   sudo bash Enable_IT_SSH_mac.sh [username]     (default: the user who ran sudo)
#
# Exit codes: 0 = OK, 1002 = failed. Safe to run again.
set -o pipefail

# PUBLIC half only. The private key stays on the IT admin's Mac (~/.ssh/helfy_mac_admin).
readonly IT_SSH_PUBKEY='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBMSXy7wESZFVX3quRBk5IKN4p3IQxsg7LLQ/L4G6Lhs helfy-mac-admin'

die() { echo "CRITICAL: $*"; exit 1002; }

main() {
    local target="${1:-${SUDO_USER:-}}"
    [[ $EUID == 0 ]] || die 'Run with sudo.'
    [[ -n "$target" && "$target" != root ]] || die 'No target user. Pass the admin username.'
    dseditgroup -o checkmember -m "$target" admin >/dev/null 2>&1 || die "$target is not an admin on this Mac."

    # Written as the user, so a symlink in the home folder can never redirect a root write.
    sudo -u "$target" -H /bin/bash -c 'cd ~ && umask 077 && mkdir -p .ssh && chmod 700 .ssh &&
        { grep -qxF "$1" .ssh/authorized_keys 2>/dev/null || printf "%s\n" "$1" >> .ssh/authorized_keys; } &&
        chmod 600 .ssh/authorized_keys' _ "$IT_SSH_PUBKEY" || die "Could not add the IT SSH key for $target."

    # systemsetup needs Full Disk Access for Terminal; launchctl is the fallback.
    if ! nc -z -G 2 127.0.0.1 22 >/dev/null 2>&1; then
        systemsetup -setremotelogin on >/dev/null 2>&1
        launchctl enable system/com.openssh.sshd >/dev/null 2>&1
        launchctl bootstrap system /System/Library/LaunchDaemons/ssh.plist >/dev/null 2>&1
        sleep 2
    fi
    # When Remote Login is limited to chosen users, this user must be on that list.
    if dseditgroup -o read com.apple.access_ssh >/dev/null 2>&1; then
        dseditgroup -o edit -a "$target" -t user com.apple.access_ssh >/dev/null 2>&1 || die "Could not allow $target in Remote Login."
    fi
    nc -z -G 2 127.0.0.1 22 >/dev/null 2>&1 || die 'Remote Login is off - turn it on in System Settings > General > Sharing.'
    echo "OK: IT SSH key works for $target, Remote Login is on"
}

main "$@"

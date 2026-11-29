#!/bin/bash
# Onboarding_Menu_mac.sh - interactive macOS technician menu (counterpart of
# windows/tools/Onboarding_Menu_windows.ps1). Bash 3.2; no Homebrew/TUI dependency.
#
# Normal start (one line, as the signed-in user, NOT sudo):
#   curl -fsSL https://raw.githubusercontent.com/nirli-439/n-sight_scripts/main/macos/onboard.sh | bash
# onboard.sh downloads the whole repo at one commit and sets ONBOARD_SRC; this
# menu then copies tasks from there. Run standalone, it fetches each task from
# raw.githubusercontent (cache-busted) instead.
#
# Options: --auto (no menu, run the default selection)  --name IA-123
#
# Flow: choose -> ALL questions asked up front (computer name, agent ZIP, ADMIN,
# REMOVE) -> one sudo prompt (kept alive) -> every task staged + syntax-checked ->
# tasks run one at a time with a timeout, Mac kept awake -> apps opened as the
# technician -> final checks + one summary dialog. Log: ~/Library/Logs/Helfy/.
set -o pipefail
BASE_URL="${NSIGHT_SCRIPTS_REPO_BASE:-https://raw.githubusercontent.com/nirli-439/n-sight_scripts/main}"
BASE_URL="${BASE_URL%/}"

# Order follows the Windows USB rules: computer name BEFORE the agent (N-sight
# registers the name), Bitdefender AFTER the agent, tweaks last, removal never by default.
NAMES=('Create admin mac' 'Computer name (IA-xxx)' 'N-sight agent' 'Bitdefender' 'Google Chrome' 'Chrome default browser' 'Google Drive' 'Slack' 'Twingate' 'Homebrew' 'Claude Desktop' 'ChatGPT Desktop' 'Gemini Desktop' 'Figma Desktop' 'Claude Code (CLI)' 'Git setup' '1Password' 'NirTab' 'Mac settings' 'Power on charger' 'Screen lock 15 min' 'Pin apps to Dock' 'Remove N-sight agent')
PATHS=('tools/Create_Admin_User_mac.sh' 'tasks/Rename_Hostname_mac.sh' 'tasks/Install_NSight_Agent_mac.sh' 'tasks/Install_BitdefenderAgent_mac.sh' 'tasks/Install_Chrome_mac.sh' '' 'tasks/Install_GoogleDrive_mac.sh' 'tasks/Install_Slack_mac.sh' '' '' '' '' '' '' '' '' '' 'tasks/Install_NirTab_mac.sh' 'tasks/Configure_Mac_Defaults_mac.sh' 'tasks/Remediate_Power_mac.sh' 'tasks/Remediate_ScreenLock_Timeout_mac.sh' '' 'tasks/Remove_NSight_Agent_mac.sh')
SELECTED=(1 1 1 1 1 1 1 1 1 1 1 1 1 1 0 0 0 1 1 1 1 0 0)
# Seconds before a hung task is killed and the queue moves on (0 = interactive, no limit).
TIMEOUTS=(0 120 900 1200 900 150 900 900 900 2400 1200 1200 1200 1200 900 900 1200 600 300 60 60 60 300)
# GUI apps opened after the whole queue (empty = agent/CLI/settings task).
APPS=('' '' '' '' '/Applications/Google Chrome.app' '' '/Applications/Google Drive.app' '/Applications/Slack.app' '/Applications/Twingate.app' '' '/Applications/Claude.app' '/Applications/ChatGPT.app' '/Applications/Gemini.app' '/Applications/Figma.app' '' '' '/Applications/1Password.app' '/Applications/NirTab.app' '' '' '' '' '')
I_ADMIN=0 I_NAME=1 I_AGENT=2 I_BREW=9 I_NIRTAB=17 I_REMOVE=22
RESULTS=()
for ((_i=0; _i<${#NAMES[@]}; _i++)); do
    if [[ ${SELECTED[$_i]} == 1 ]]; then RESULTS[$_i]='Ready'; else RESULTS[$_i]='Optional'; fi
done
unset _i
NEW_NAME='' AGENT_PKG='' AUTO=0 KEEPALIVE_PID='' CAFFEINATE_PID='' CURRENT_PID=''

launch_app() {
    [[ -d "$1" && ! -L "$1" ]] || return 1
    # Absolute app path opens the installed copy as this technician, never as root.
    open -a "$1"
}

toggle() { SELECTED[$1]=$((1 - SELECTED[$1])); }

popup() {
    # Arguments, not interpolated AppleScript: app names/messages cannot inject code.
    /usr/bin/osascript -e 'on run argv' \
        -e 'display dialog (item 2 of argv) with title (item 1 of argv) buttons {"OK"} default button "OK" with icon note giving up after 120' \
        -e 'end run' -- "$1" "$2" >/dev/null 2>&1 || true
}

# ---- "Allow" permissions: pop up a dialog, open the exact Settings page, close by itself
# as soon as macOS reports the permission granted (polled every 3 s). Never blocks forever.
SYS_TCC='/Library/Application Support/com.apple.TCC/TCC.db'
MDM_TCC='/Library/Application Support/com.apple.TCC/MDMOverrides.plist'
PERMS_SUMMARY=''

open_pane() {   # open_pane Privacy_AllFiles | Privacy_ScreenCapture | Privacy_Accessibility | Extensions
    local major; major=$(sw_vers -productVersion 2>/dev/null | cut -d. -f1)
    if [[ "$1" == Extensions ]]; then
        if [[ ${major:-0} -ge 13 ]]; then open 'x-apple.systempreferences:com.apple.LoginItems-Settings.extension'
        else open 'x-apple.systempreferences:com.apple.preference.security?General'; fi
    elif [[ ${major:-0} -ge 13 ]]; then open "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?$1"
    else open "x-apple.systempreferences:com.apple.preference.security?$1"; fi
} >/dev/null 2>&1

# ask_allow TITLE MESSAGE PANE CHECK_FUNCTION -> 0 granted, 1 skipped / timed out (15 min)
ask_allow() {
    local title=$1 msg=$2 pane=$3 check=$4 pid btn f="$WORK/dialog.out" end=$((SECONDS + 900))
    "$check" && return 0
    echo ">>> $title: $msg" | tee -a "$LOG_FILE"
    open_pane "$pane"
    while [[ $SECONDS -lt $end ]]; do
        : >"$f"
        /usr/bin/osascript -e 'on run argv' \
            -e 'display dialog (item 2 of argv) with title (item 1 of argv) buttons {"Skip", "Open Settings", "Done"} default button "Done" with icon caution giving up after 900' \
            -e 'end run' -- "Helfy setup - $title" "$msg

This window closes by itself when it is allowed." >"$f" 2>/dev/null &
        pid=$!
        while kill -0 "$pid" 2>/dev/null; do
            if "$check"; then kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; echo "    allowed: $title" | tee -a "$LOG_FILE"; return 0; fi
            sleep 3
        done
        wait "$pid" 2>/dev/null; btn=$(cat "$f" 2>/dev/null)
        "$check" && { echo "    allowed: $title" | tee -a "$LOG_FILE"; return 0; }
        case "$btn" in
            *Skip*|*'gave up:true'*) break ;;
            *Open*) open_pane "$pane" ;;
            '') sleep 3 ;;   # no GUI (e.g. SSH): keep polling quietly until the deadline
        esac
    done
    echo "    NOT allowed: $title" | tee -a "$LOG_FILE"
    return 1
}

# Is SERVICE allowed for any client matching the regex (TCC database or MDM PPPC profile)?
# Returns 2 when it cannot be read (Terminal without Full Disk Access) - then we don't nag.
tcc_allowed() {   # tcc_allowed kTCCServiceX REGEX [mdm]
    local rows
    rows=$(/usr/bin/sudo -n /usr/bin/sqlite3 "$SYS_TCC" "select client from access where service='$1' and auth_value=2;" 2>/dev/null) || return 2
    printf '%s\n' "$rows" | grep -Eiq "$2" && return 0
    [[ "${3:-}" == mdm ]] || return 1
    /usr/bin/sudo -n /usr/bin/plutil -p "$MDM_TCC" 2>/dev/null \
        | awk '/^  "[^"]+" => \{/{c=$1} /^    "kTCCService[A-Za-z]+" => /{print c, $1}' \
        | grep -F "\"$1\"" | grep -Eiq "$2"
}

RC_RE='msp ?anywhere|mspa|takecontrol|take ?control|swi|n-able|nable|beanywhere'
BD_RE='bitdefender'
AGENT_RE='rmmagent|n-able|nable'
remote_app_installed() {
    ls -d /Applications/*.app /Library/MSP\ Anywhere* /Library/Application\ Support/MSP\ Anywhere* 2>/dev/null \
        | grep -Eiq 'msp anywhere|take ?control'
}
no_ext_waiting() { ! systemextensionsctl list 2>/dev/null | grep -q 'waiting for user'; }
bd_fda()  { tcc_allowed kTCCServiceSystemPolicyAllFiles "$BD_RE" mdm; [[ $? != 1 ]]; }
agent_fda() { tcc_allowed kTCCServiceSystemPolicyAllFiles "$AGENT_RE" mdm; [[ $? != 1 ]]; }
rc_screen() { tcc_allowed kTCCServiceScreenCapture "$RC_RE"; [[ $? != 1 ]]; }
rc_access() { tcc_allowed kTCCServiceAccessibility "$RC_RE" mdm; [[ $? != 1 ]]; }

# After the installers: everything macOS still wants a human "Allow" for, one popup each.
request_permissions() {
    [[ -z "${HELFY_NO_PERMS:-}" ]] || return 0
    local waiting r
    echo; echo 'Checking permissions macOS still wants approved...' | tee -a "$LOG_FILE"
    waiting=$(systemextensionsctl list 2>/dev/null | awk -F'\t' '/waiting for user/{print $NF}' | sed 's/ (.*//' | sort -u | tr '\n' ',' | sed 's/,$//; s/,/, /g')
    if [[ -n "$waiting" ]]; then
        ask_allow 'Allow system extensions' "Turn ON / Allow: $waiting
(System Settings > General > Login Items & Extensions; admin password may be asked)" Extensions no_ext_waiting \
            && r=OK || r='NOT approved'; PERMS_SUMMARY+="System extensions: $r"$'\n'
    fi
    if [[ -d /Library/Bitdefender ]] && ! bd_fda; then
        ask_allow 'Bitdefender: Full Disk Access' 'Turn ON every Bitdefender entry in Full Disk Access.' Privacy_AllFiles bd_fda \
            && r=OK || r='NOT allowed'; PERMS_SUMMARY+="Bitdefender Full Disk Access: $r"$'\n'
    fi
    if [[ -d /usr/local/rmmagent ]] && ! agent_fda; then
        ask_allow 'N-sight agent: Full Disk Access' 'Turn ON the N-sight / rmmagent entries in Full Disk Access.' Privacy_AllFiles agent_fda \
            && r=OK || r='NOT allowed'; PERMS_SUMMARY+="N-sight Full Disk Access: $r"$'\n'
    fi
    if remote_app_installed; then
        if ! rc_access; then
            ask_allow 'Remote support: Accessibility' 'Turn ON MSP Anywhere / Take Control in Accessibility (lets IT control the mouse when you ask for help).' Privacy_Accessibility rc_access \
                && r=OK || r='NOT allowed'; PERMS_SUMMARY+="Remote support Accessibility: $r"$'\n'
        fi
        if ! rc_screen; then
            ask_allow 'Remote support: Screen Recording' 'Turn ON MSP Anywhere / Take Control in Screen & System Audio Recording (Apple requires this one click).' Privacy_ScreenCapture rc_screen \
                && r=OK || r='NOT allowed'; PERMS_SUMMARY+="Remote support Screen Recording: $r"$'\n'
        fi
    fi
    [[ -n "$PERMS_SUMMARY" ]] || echo '    nothing to approve' | tee -a "$LOG_FILE"
    return 0
}

confirm_remove() {
    local answer
    printf '\nWARNING: Removing N-sight disconnects monitoring. Take Control is preserved.\nType REMOVE to confirm: '
    IFS= read -r answer || return 1
    [[ "$answer" == REMOVE ]]
}

CURL_RETRY=(--retry 5 --retry-delay 3 --retry-connrefused)
curl --help all 2>/dev/null | grep -q -- --retry-all-errors && CURL_RETRY+=(--retry-all-errors)

fetch() {
    # Cache-buster: raw.githubusercontent CDN lags minutes behind a push ("still old" runs).
    local sep='?'; [[ "$1" == *\?* ]] && sep='&'
    curl --proto '=https' --tlsv1.2 -fSL "${CURL_RETRY[@]}" --connect-timeout 30 --max-time 600 \
        "$1${sep}t=$(date +%s)" -o "$2" && [[ -s "$2" ]]
}

# Copy a repo file from the onboard.sh snapshot, else download it.
stage_file() {
    if [[ -n "${ONBOARD_SRC:-}" ]]; then
        [[ -f "$ONBOARD_SRC/macos/$1" ]] && cp "$ONBOARD_SRC/macos/$1" "$2"
    else
        fetch "$BASE_URL/macos/$1" "$2"
    fi
}

# ---------------------------------------------------------------- user-level tasks
resolve_brew() {
    local brew
    for brew in /opt/homebrew/bin/brew /usr/local/bin/brew; do
        if [[ -x "$brew" ]]; then printf '%s\n' "$brew"; return 0; fi
    done
    return 1
}

install_homebrew() {
    local brew
    if brew=$(resolve_brew); then "$brew" --version; return $?; fi
    fetch https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh "$WORK/brew.sh" || return 1
    # Run as the technician, never root. NONINTERACTIVE uses the cached sudo ticket
    # (kept alive by the menu) and installs the Command Line Tools without dialogs.
    NONINTERACTIVE=1 /bin/bash "$WORK/brew.sh" || return 1
    brew=$(resolve_brew) || return 1
    "$brew" --version || return 1
    sudo /bin/bash "$WORK/homebrew-path.sh"
}

install_twingate() {
    if [[ -d /Applications/Twingate.app ]]; then
        /usr/bin/codesign --verify --deep /Applications/Twingate.app
        return $?
    fi
    # Pinned vendor package + published Homebrew cask hash; independent of Homebrew.
    fetch https://binaries.twingate.com/client/macos/2026.279.29231/Twingate.pkg "$WORK/Twingate.pkg" || return 1
    printf '%s  %s\n' ba97a0208ac7277a0de630b58960bf7b321e044b574f576c0c84d8d9831108d4 "$WORK/Twingate.pkg" | shasum -a 256 -c - || return 1
    /usr/sbin/pkgutil --check-signature "$WORK/Twingate.pkg" || return 1
    sudo /usr/sbin/installer -pkg "$WORK/Twingate.pkg" -target / || return 1
    [[ -d /Applications/Twingate.app ]] && /usr/bin/codesign --verify --deep /Applications/Twingate.app
}

install_desktop() {
    local cask="$1" app brew
    case "$cask" in
        claude) app=Claude ;;
        chatgpt) app=ChatGPT ;;
        google-gemini) app=Gemini ;;
        figma) app=Figma ;;
        1password) app=1Password ;;
        *) echo 'Unsupported desktop app'; return 1 ;;
    esac
    # Already installed (e.g. by the user) and valid: nothing to do.
    if [[ -d "/Applications/$app.app" ]] && /usr/bin/codesign --verify --deep --strict "/Applications/$app.app" 2>/dev/null; then
        echo "$app already installed"; return 0
    fi
    # Official vendor packages via reviewed Homebrew casks; never sudo brew.
    install_homebrew || return 1
    brew=$(resolve_brew) || return 1
    if ! "$brew" list --cask "$cask" >/dev/null 2>&1; then
        HOMEBREW_NO_AUTO_UPDATE=1 "$brew" install --cask --adopt --appdir=/Applications "$cask" \
            || "$brew" install --cask --adopt --appdir=/Applications "$cask" || return 1
    fi
    [[ -d "/Applications/$app.app" ]] || return 1
    /usr/bin/codesign --verify --deep --strict "/Applications/$app.app" || return 1
    /usr/sbin/spctl --assess --type execute "/Applications/$app.app"
}

install_claude_code() {
    local bin="$HOME/.local/bin/claude"
    if [[ -x "$bin" ]]; then "$bin" --version; return $?; fi
    # Anthropic's official native installer, run as the technician (no sudo).
    fetch https://claude.ai/install.sh "$WORK/claude-install.sh" || return 1
    /bin/bash -n "$WORK/claude-install.sh" || return 1
    /bin/bash "$WORK/claude-install.sh" || return 1
    [[ -x "$bin" ]] && "$bin" --version
}

setup_git() {
    local brew git name email host login helper
    install_homebrew || return 1
    brew=$(resolve_brew) || return 1
    "$brew" list --formula git >/dev/null 2>&1 || "$brew" install git || return 1
    git="$("$brew" --prefix git)/bin/git"
    [[ -x "$git" ]] || return 1
    name=$("$git" config --global user.name 2>/dev/null || true)
    email=$("$git" config --global user.email 2>/dev/null || true)
    host=$(hostname) || return 1
    login=$(id -un) || return 1
    [[ -n "$host" && "$host" != *[!a-zA-Z0-9.-]* && -n "$login" && "$login" != *[!a-zA-Z0-9_.-]* ]] || {
        echo 'Machine hostname/username cannot form a local Git identity.'; return 1;
    }
    # Local machine identity, not an invented company or verified GitHub email.
    if [[ -z "$name" ]]; then
        name="$host"
        "$git" config --global user.name "$name" || return 1
    fi
    if [[ -z "$email" ]]; then
        [[ "$host" == *.* ]] || host="$host.local"
        email="$login@$host"
        "$git" config --global user.email "$email" || return 1
    fi
    helper=$("$git" config --global --get-all credential.helper 2>/dev/null || true)
    [[ -n "$helper" ]] || "$git" config --global credential.helper osxkeychain || return 1
    [[ "$("$git" config --global user.name)" == "$name" && "$("$git" config --global user.email)" == "$email" ]] || return 1
    "$git" --version
    printf 'Git identity: %s <%s>\n' "$name" "$email"
    echo 'Git identity verified. Existing credentials/signing settings preserved; GitHub login is separate.'
}

ls_handlers() { /usr/bin/defaults read com.apple.LaunchServices/com.apple.launchservices.secure LSHandlers 2>/dev/null; }
chrome_is_default() {
    ls_handlers | tr -d ' \n' | grep -qi 'LSHandlerRoleAll="com.google.chrome";LSHandlerURLScheme=https;'
}

set_chrome_default() {
    local app='/Applications/Google Chrome.app' i
    [[ -d "$app" ]] || { echo 'Chrome is not installed.'; return 1; }
    if chrome_is_default; then echo 'Chrome is already the default browser.'; return 0; fi
    # macOS always asks the user to confirm; this only triggers that dialog.
    echo '>>> macOS asks "Do you want to change your default web browser?" - click "Use Google Chrome".'
    /usr/bin/osascript -l JavaScript -e 'ObjC.import("CoreServices");' \
        -e '$.LSSetDefaultHandlerForURLScheme($("http"), $("com.google.chrome"));' \
        -e '$.LSSetDefaultHandlerForURLScheme($("https"), $("com.google.chrome"));' >/dev/null 2>&1 \
        || "$app/Contents/MacOS/Google Chrome" --make-default-browser --no-first-run >/dev/null 2>&1 &
    for ((i=0; i<60; i++)); do
        sleep 2
        if chrome_is_default; then echo 'Chrome is now the default browser.'; return 0; fi
    done
    echo 'Not confirmed - open Chrome > Settings > Default browser > Make default.'
    return 233
}

pin_dock() {
    # As the technician (the Dock owner), never root: root-written Dock plists broke Docks before.
    local plist="$HOME/Library/Preferences/com.apple.dock.plist" current app enc added=0
    local list=('/Applications/Google Chrome.app' '/Applications/Slack.app' '/Applications/Claude.app' '/Applications/ChatGPT.app' '/Applications/Gemini.app' '/Applications/Figma.app')
    [[ -f "$plist" ]] && cp -p "$plist" "$plist.helfy-backup-$(date +%Y%m%d%H%M%S)"
    current=$(/usr/bin/defaults read com.apple.dock persistent-apps 2>/dev/null || true)
    for app in "${list[@]}"; do
        [[ -d "$app" ]] || continue
        enc=${app// /%20}
        if [[ "$current" == *"file://$enc/"* ]]; then echo "Already in Dock: ${app##*/}"; continue; fi
        /usr/bin/defaults write com.apple.dock persistent-apps -array-add \
            "<dict><key>tile-data</key><dict><key>file-data</key><dict><key>_CFURLString</key><string>file://$enc/</string><key>_CFURLStringType</key><integer>15</integer></dict></dict></dict>" || return 1
        echo "Pinned: ${app##*/}"; added=$((added + 1))
    done
    [[ $added == 0 ]] || /usr/bin/killall Dock 2>/dev/null || true
    return 0
}

# ---------------------------------------------------------------- runner
kill_tree() {
    local child
    for child in $(pgrep -P "$1" 2>/dev/null); do kill_tree "$child"; done
    /usr/bin/sudo -n kill -TERM "$1" 2>/dev/null || kill -TERM "$1" 2>/dev/null || true
}

# run_timed SECONDS CMD... : output to screen + log, stdin closed (a prompt fails
# instead of hanging), killed with its whole process tree after SECONDS.
run_timed() {
    local secs="$1" mark="$WORK/timed-out" pid watcher='' rc
    shift
    rm -f "$mark"
    "$@" </dev/null > >(tee -a "$LOG_FILE") 2>&1 &
    pid=$!
    CURRENT_PID=$pid
    if [[ $secs -gt 0 ]]; then
        ( sleep "$secs"; : > "$mark"; kill_tree "$pid" ) &
        watcher=$!
    fi
    wait "$pid" && rc=0 || rc=$?
    CURRENT_PID=''
    if [[ -n "$watcher" ]]; then
        pkill -P "$watcher" 2>/dev/null || true
        kill "$watcher" 2>/dev/null || true
        wait "$watcher" 2>/dev/null || true
    fi
    if [[ -f "$mark" ]]; then rm -f "$mark"; return 124; fi
    return "$rc"
}

run_task() {
    local index="$1" rc t="${TIMEOUTS[$1]:-900}" task="$WORK/task-$1.sh"
    case "$index" in
        "$I_ADMIN") sudo /bin/bash "$task"; rc=$? ;;   # interactive: prompts stay in Terminal, not logged
        "$I_NAME")  run_timed "$t" sudo /bin/bash "$task" "$NEW_NAME"; rc=$? ;;
        "$I_AGENT") echo "Using package: $AGENT_PKG"; run_timed "$t" sudo /bin/bash "$task" "$AGENT_PKG"; rc=$? ;;
        5)  run_timed "$t" set_chrome_default; rc=$? ;;
        8)  run_timed "$t" install_twingate; rc=$? ;;
        9)  run_timed "$t" install_homebrew; rc=$? ;;
        10) run_timed "$t" install_desktop claude; rc=$? ;;
        11) run_timed "$t" install_desktop chatgpt; rc=$? ;;
        12) run_timed "$t" install_desktop google-gemini; rc=$? ;;
        13) run_timed "$t" install_desktop figma; rc=$? ;;
        14) run_timed "$t" install_claude_code; rc=$? ;;
        15) run_timed "$t" setup_git; rc=$? ;;
        16) run_timed "$t" install_desktop 1password; rc=$? ;;
        21) run_timed "$t" pin_dock; rc=$? ;;
        "$I_REMOVE") run_timed "$t" sudo /bin/bash "$task" --no-popup; rc=$? ;;
        *)  run_timed "$t" sudo /bin/bash "$task"; rc=$? ;;
    esac
    # POSIX shell exit statuses wrap modulo 256: 1001 -> 233; 1002 -> 234.
    case "$rc" in
        0)
            RESULTS[$index]='Done'
            [[ $index != "$I_NIRTAB" ]] || RESULTS[$index]='Installed - open app and approve permissions'
            return 0 ;;
        233) RESULTS[$index]='Warning - check output'; return 2 ;;
        124) RESULTS[$index]="Timed out after ${t}s"; return 1 ;;
        *) RESULTS[$index]="Failed (exit $rc)"; return 1 ;;
    esac
}

final_checks() {
    # Same idea as the Windows USB "Final checks": what is actually on the Mac now.
    local name ok=1 i
    name=$(scutil --get ComputerName 2>/dev/null)
    if [[ "$name" =~ ^IA-[0-9]+$ ]]; then echo "OK   Computer name $name"; else echo "--   Computer name '$name' is not an IA-xxx asset key"; ok=0; fi
    if pgrep -x rmmagentd >/dev/null 2>&1; then echo 'OK   N-sight agent running'; else echo '--   N-sight agent not running'; ok=0; fi
    if pgrep -qf BDLDaemon 2>/dev/null; then echo 'OK   Bitdefender running'; else echo '--   Bitdefender not running'; ok=0; fi
    # Encryption is owned by Bitdefender GravityZone (it turns FileVault on and escrows the key).
    if fdesetup status 2>/dev/null | grep -q 'On'; then echo 'OK   FileVault on (GravityZone)'; else echo '--   FileVault off (GravityZone encryption policy)'; fi
    # Company profiles come from the MDM (macos/profiles/Helfy_*.mobileconfig).
    if profiles status -type enrollment 2>/dev/null | grep -q 'MDM enrollment: Yes'; then
        echo 'OK   Enrolled in MDM'
        local installed p missing=''
        installed=$(/usr/bin/sudo -n /usr/bin/profiles list -all 2>/dev/null)
        for p in activation-lock security-baseline chrome system-extensions; do
            [[ "$installed" == *"co.helfy.profile.$p"* ]] || missing="$missing $p"
        done
        if [[ -z "$missing" ]]; then echo 'OK   Helfy profiles installed (4)'; else echo "--   Helfy profiles missing:$missing (MDM not pushed yet?)"; ok=0; fi
    else
        echo '--   NOT enrolled in MDM - enroll so the Helfy profiles are pushed'; ok=0
    fi
    if system_profiler SPHardwareDataType 2>/dev/null | grep -q 'Activation Lock Status: Enabled'; then
        echo '--   ACTIVATION LOCK ON - sign out of Find My Mac before handing over'; ok=0
    else
        echo 'OK   Activation Lock off'
    fi
    for ((i=0; i<${#NAMES[@]}; i++)); do
        [[ ${SELECTED[$i]:-0} == 1 && -n ${APPS[$i]} ]] || continue
        if [[ -d ${APPS[$i]} ]]; then echo "OK   ${NAMES[$i]}"; else echo "--   ${NAMES[$i]} missing"; ok=0; fi
    done
    [[ $ok == 1 ]]
}

run_selected() {
    local i rc failed=0 count=0 summary='' title='Setup finished' checks=''
    local ready=()
    for ((i=0; i<${#NAMES[@]}; i++)); do
        [[ ${SELECTED[$i]:-0} == 1 ]] || continue
        count=$((count + 1))
        printf '\n===== [%s] %s =====\n' "$count" "${NAMES[$i]}" | tee -a "$LOG_FILE"
        run_task "$i"; rc=$?
        if [[ $rc != 0 ]]; then
            failed=1
        elif [[ -n ${APPS[$i]} ]]; then
            ready+=("$i")
        fi
        printf '%s: %s\n' "${NAMES[$i]}" "${RESULTS[$i]}" | tee -a "$LOG_FILE"
    done
    # Launch only this run's successful GUI selections, after ALL installers.
    for i in ${ready[@]+"${ready[@]}"}; do
        if launch_app "${APPS[$i]}"; then
            RESULTS[$i]='Installed - launch requested'
            [[ $i != "$I_NIRTAB" ]] || RESULTS[$i]='Launch requested - check menu bar/approve permissions'
        else
            RESULTS[$i]='Installed - launch failed; open manually'
            failed=1
        fi
        printf '%s: %s\n' "${NAMES[$i]}" "${RESULTS[$i]}" | tee -a "$LOG_FILE"
    done
    for ((i=0; i<${#NAMES[@]}; i++)); do
        [[ ${SELECTED[$i]:-0} != 1 && ${RESULTS[$i]} != Cancelled* && ${RESULTS[$i]} != Skipped* ]] || summary+="${NAMES[$i]}: ${RESULTS[$i]}"$'\n'
    done
    if [[ $count != 0 ]]; then
        request_permissions
        [[ -z "$PERMS_SUMMARY" ]] || summary+=$'\n'"Permissions:"$'\n'"$PERMS_SUMMARY"
        checks=$(final_checks)
        printf '\nFinal checks:\n%s\n' "$checks" | tee -a "$LOG_FILE"
    fi
    printf '\nFinished %s selected task(s). Log: %s\n' "$count" "$LOG_FILE"
    printf 'Problem or prompts to report? Run:  curl -fsSL is.gd/helfyreport | bash  (zip on Desktop -> AirDrop to Nir)\n'
    [[ $failed == 0 ]] || title='Setup finished with warnings or failures'
    [[ $count != 0 ]] || title='No tasks run'
    popup "$title" "${summary:-No tasks selected.}${checks:+$'\n'Final checks:$'\n'$checks}"$'\n'"Log: $LOG_FILE"
    return "$failed"
}

serial_number() {
    ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | awk -F'"' '/IOPlatformSerialNumber/{print $4; exit}'
}

# Newest N-sight Mac agent in ~/Downloads: .ZIP/.zip/.pkg in any letter case, or the
# folder Safari makes when it auto-unzips (zipped back so the installer gets a file).
find_agent_pkg() {
    local f
    f=$(ls -td "$HOME"/Downloads/[Oo][Ss][Xx]_[Aa][Gg][Ee][Nn][Tt]* 2>/dev/null | head -1 || true)
    [[ -n "$f" ]] || return 0
    if [[ -d "$f" ]]; then
        [[ -n "$(find "$f" -maxdepth 3 -name '*.pkg' 2>/dev/null | head -1)" ]] || return 0
        /usr/bin/ditto -c -k --keepParent "$f" "$f.ZIP" 2>/dev/null || return 0
        f="$f.ZIP"
    fi
    printf '%s\n' "$f"
}

# Company Mac agent (site ISRAEL HELFY OFFICE) in Drive folder "agents-nsight", shared by link.
# To update: in Drive, right-click the ZIP > File information > Manage versions > upload the new
# ZIP (keeps this ID). Override per run: NSIGHT_AGENT_URL=<url>.
AGENT_URL="${NSIGHT_AGENT_URL:-https://drive.usercontent.google.com/download?id=1OhjyAdqQUM4DxE8g-pXkhTxoJGmcYUWL&export=download&confirm=t}"

download_agent_pkg() {
    # Saved to ~/Library/Caches/Helfy, NOT ~/Downloads: macOS blocks Terminal from Downloads until
    # someone clicks "Allow" (privacy), which made the agent look missing after a good download.
    local dir="$HOME/Library/Caches/Helfy" dest tmp err
    dest="$dir/OSX_AGENT_HELFY_RW.ZIP"; tmp="$dest.part"
    mkdir -p "$dir" || { echo "Cannot create $dir" >&2; return 1; }
    echo 'Downloading the N-sight Mac agent from Google Drive (~80 MB)...' >&2
    if ! err=$(curl -fsSL "${CURL_RETRY[@]}" --connect-timeout 30 --max-time 900 -o "$tmp" "$AGENT_URL" 2>&1); then
        rm -f "$tmp"; echo "Agent download failed: ${err:-curl error}" >&2; return 1
    fi
    # Must be a real agent package, not a Drive HTML error/consent page.
    if /usr/bin/unzip -l "$tmp" 2>/dev/null | grep -qi 'install\.pkg'; then
        mv -f "$tmp" "$dest" && printf '%s\n' "$dest"
    else
        rm -f "$tmp"; echo 'Download is not an N-sight agent ZIP (Drive link changed or not shared?).' >&2; return 1
    fi
}

# IA key for this Mac from macos/assets/mac-asset-map.tsv (sha256 of 'helfy-mac:'+serial, so
# the public file holds no serials). Latest map from GitHub first (a Mac added to Jira after the
# run started still resolves), then the onboard.sh snapshot.
lookup_asset_key() {
    local serial hash map="$WORK/mac-asset-map.tsv"
    serial=$(serial_number | tr -cd '[:alnum:]' | tr '[:lower:]' '[:upper:]')
    [[ -n "$serial" ]] || return 0
    hash=$(printf 'helfy-mac:%s' "$serial" | /usr/bin/shasum -a 256 | awk '{print $1}')
    fetch "$BASE_URL/macos/assets/mac-asset-map.tsv" "$map" >/dev/null 2>&1 \
        || { [[ -n "${ONBOARD_SRC:-}" ]] && cp "$ONBOARD_SRC/macos/assets/mac-asset-map.tsv" "$map" 2>/dev/null; } || return 0
    awk -F'\t' -v h="$hash" '$1==h && $2 ~ /^IA-[0-9]+$/ {print $2; exit}' "$map"
}

# Every question BEFORE the queue starts, so the technician can walk away after this.
collect_inputs() {
    local answer current
    if [[ ${SELECTED[$I_NAME]} == 1 ]]; then
        current=$(scutil --get ComputerName 2>/dev/null)
        if [[ -z "$NEW_NAME" ]]; then
            NEW_NAME=$(lookup_asset_key)
            [[ -z "$NEW_NAME" ]] || printf '\nJira Assets: this Mac (serial %s) is %s\n' "$(serial_number)" "$NEW_NAME"
        fi
        if [[ -z "$NEW_NAME" ]]; then
            printf '\nComputer name = Jira Assets key (N-sight syncs on it). This serial is not in the asset map yet.\n'
            printf 'Serial: %s   Current name: %s\n' "$(serial_number)" "$current"
            if [[ "$current" =~ ^IA-[0-9]+$ ]]; then
                read -r -p "Asset key [Enter = keep $current]: " answer || answer=''
            else
                read -r -p 'Asset key, e.g. IA-123 [Enter = skip]: ' answer || answer=''
            fi
            NEW_NAME=$(printf '%s' "$answer" | tr -d '[:space:]' | tr '[:lower:]' '[:upper:]')
            [[ -n "$NEW_NAME" || ! "$current" =~ ^IA-[0-9]+$ ]] || NEW_NAME="$current"
        fi
        if [[ -z "$NEW_NAME" ]]; then
            SELECTED[$I_NAME]=0; RESULTS[$I_NAME]='Skipped - no asset key'
        elif [[ ! "$NEW_NAME" =~ ^IA-[0-9]+$ ]]; then
            echo "'$NEW_NAME' is not IA-<number> - computer name skipped."
            SELECTED[$I_NAME]=0; RESULTS[$I_NAME]='Skipped - invalid asset key'
        fi
    fi
    if [[ ${SELECTED[$I_AGENT]} == 1 ]]; then
        while true; do
            # Dashboard links expire; use the newest RW package the technician downloaded.
            # Company package from Drive first (always the current one); retried on every Enter.
            AGENT_PKG=$(download_agent_pkg | tail -1 || true)
            [[ "$AGENT_PKG" != */OSX_AGENT_HELFY_RW.ZIP ]] || { echo "Agent package: $AGENT_PKG"; break; }
            AGENT_PKG=$(find_agent_pkg)
            [[ -z "$AGENT_PKG" ]] || { echo "Agent package: $AGENT_PKG"; break; }
            printf '\nNo N-sight agent: the Drive download failed (see above) and no OSX_AGENT_*.ZIP in ~/Downloads.\n'
            printf 'Check the internet, or save the agent from the N-sight dashboard to Downloads (if macOS asks\n'
            printf 'whether Terminal may access Downloads, click Allow). Enter = try again, s = skip agent: '
            IFS= read -r answer || answer=s   # no terminal input: skip, never loop forever
            if [[ "$answer" == s || "$answer" == S ]]; then
                SELECTED[$I_AGENT]=0; RESULTS[$I_AGENT]='Skipped - no agent package'; break
            fi
        done
    fi
    if [[ ${SELECTED[$I_ADMIN]} == 1 ]]; then
        printf '\nCreate admin uses a predictable date password and grants passwordless sudo.\n'
        printf 'Only continue for a trusted technician account; rotate the password immediately.\n'
        read -r -p 'Type ADMIN to keep it selected (Enter = skip): ' answer || answer=''
        [[ "$answer" == ADMIN ]] || { SELECTED[$I_ADMIN]=0; RESULTS[$I_ADMIN]='Skipped'; }
    fi
    if [[ ${SELECTED[$I_REMOVE]} == 1 ]] && ! confirm_remove; then
        SELECTED[$I_REMOVE]=0; RESULTS[$I_REMOVE]='Cancelled'
    fi
    return 0
}

prepare_tasks() {
    # Stage the complete queue BEFORE any change; a failed download never becomes
    # an empty script reported as successful.
    local i
    for ((i=0; i<${#NAMES[@]}; i++)); do
        [[ ${SELECTED[$i]:-0} == 1 && -n ${PATHS[$i]} ]] || continue
        stage_file "${PATHS[$i]}" "$WORK/task-$i.sh" || { echo "Download failed: ${PATHS[$i]}"; return 1; }
        /bin/bash -n "$WORK/task-$i.sh" || { echo "Syntax error: ${PATHS[$i]}"; return 1; }
    done
    for i in 9 10 11 12 13 15 16; do
        if [[ ${SELECTED[$i]:-0} == 1 ]]; then
            stage_file tasks/Remediate_Homebrew_Path_mac.sh "$WORK/homebrew-path.sh" || return 1
            break
        fi
    done
}

start_session() {
    # One password prompt; keep the ticket fresh so long installs never stop to ask again.
    sudo -v || return 1
    ( while kill -0 "$$" 2>/dev/null; do sudo -n -v 2>/dev/null; sleep 50; done ) &
    KEEPALIVE_PID=$!
    # No sleep (display, idle, disk, system) while this menu runs.
    /usr/bin/caffeinate -dimsu -w "$$" &
    CAFFEINATE_PID=$!
}

run_queue() {
    collect_inputs
    if ! prepare_tasks; then
        popup 'Not started' 'A task could not be downloaded or failed its syntax check. Nothing was changed.'
        return 1
    fi
    if [[ -z "$KEEPALIVE_PID" ]] && ! start_session; then
        popup 'Not started' 'Administrator authentication failed. Nothing was changed.'
        return 1
    fi
    mdm_enroll
    run_selected
}

# Already-set-up Mac that is assigned to the MDM in Apple Business Manager: ask macOS to
# enroll now (shows "Device Enrollment" notification -> user approves in System Settings).
# New/erased Macs enroll by themselves in Setup Assistant. Never blocks the queue.
mdm_enroll() {
    profiles status -type enrollment 2>/dev/null | grep -q 'MDM enrollment: Yes' && { echo 'MDM: already enrolled'; return 0; }
    echo 'MDM: not enrolled - asking Apple Business Manager for this Mac...' | tee -a "$LOG_FILE"
    if sudo /usr/bin/profiles renew -type enrollment >>"$LOG_FILE" 2>&1; then
        echo '>>> Click the "Device Enrollment" notification (or System Settings > General > Device Management) and approve.'
        popup 'Enroll this Mac' 'Approve "Device Enrollment" in System Settings > General > Device Management. The Helfy profiles arrive after that.'
    else
        echo 'MDM: this Mac is not assigned to the Helfy MDM server in Apple Business Manager - assign it there, then re-run.' | tee -a "$LOG_FILE"
    fi
    return 0
}

type_numbers() {
    local line tok k a b
    read -r -p 'Numbers to toggle (e.g. 14 21 or 2-5): ' line
    for tok in ${line//,/ }; do
        if [[ "$tok" =~ ^([0-9]+)-([0-9]+)$ ]]; then a=${BASH_REMATCH[1]}; b=${BASH_REMATCH[2]}
        elif [[ "$tok" =~ ^[0-9]+$ ]]; then a=$tok; b=$tok
        else continue; fi
        for ((k=a; k<=b; k++)); do
            [[ $k -ge 1 && $k -le ${#NAMES[@]} ]] && toggle $((k - 1))
        done
    done
}

menu() {
    local cursor=0 i mark key rest
    while true; do
        printf '\033[2J\033[HmacOS onboarding - %s%s\n\n' "$(scutil --get ComputerName 2>/dev/null)" "${ONBOARD_REV:+  (rev ${ONBOARD_REV:0:7})}"
        for ((i=0; i<${#NAMES[@]}; i++)); do
            mark=' '; [[ ${SELECTED[$i]:-0} == 1 ]] && mark=x
            [[ $i == "$cursor" ]] && printf '> ' || printf '  '
            printf '[%s] %2s. %-24s %s\n' "$mark" "$((i + 1))" "${NAMES[$i]}" "${RESULTS[$i]}"
        done
        printf '\nUp/Down: move | Space or 1-9: toggle | t: type numbers | a: all (no removal) | n: none\nEnter: run selected in order | q: quit\n'
        IFS= read -rsn1 key || return 0
        case "$key" in
            $'\033')
                rest=''; IFS= read -rsn2 -t 1 rest || true
                case "$rest" in
                    '[A') cursor=$(((cursor + ${#NAMES[@]} - 1) % ${#NAMES[@]})) ;;
                    '[B') cursor=$(((cursor + 1) % ${#NAMES[@]})) ;;
                esac ;;
            ' ') toggle "$cursor" ;;
            [1-9]) toggle "$((key - 1))" ;;
            t|T) printf '\n'; type_numbers ;;
            a|A) for ((i=0; i<${#NAMES[@]}; i++)); do SELECTED[$i]=1; done; SELECTED[$I_REMOVE]=0 ;;
            n|N) for ((i=0; i<${#NAMES[@]}; i++)); do SELECTED[$i]=0; done ;;
            ''|r|R)
                run_queue
                printf '\nPress any key to return to menu...'; IFS= read -rsn1 key || return 0 ;;
            q|Q) return 0 ;;
        esac
    done
}

cleanup() {
    # Background tasks ignore Ctrl-C (no job control): stop the running one explicitly.
    [[ -z "$CURRENT_PID" ]] || kill_tree "$CURRENT_PID"
    [[ -z "$KEEPALIVE_PID" ]] || kill "$KEEPALIVE_PID" 2>/dev/null
    [[ -z "$CAFFEINATE_PID" ]] || kill "$CAFFEINATE_PID" 2>/dev/null
    rm -rf "$WORK"
}

main() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --auto) AUTO=1 ;;
            --name) NEW_NAME=$(printf '%s' "${2:-}" | tr '[:lower:]' '[:upper:]'); shift ;;
            --name=*) NEW_NAME=$(printf '%s' "${1#--name=}" | tr '[:lower:]' '[:upper:]') ;;
            -h|--help) sed -n '2,17p' "$0" 2>/dev/null; return 0 ;;
            *) echo "Unknown option: $1"; return 1 ;;
        esac
        shift
    done
    [[ "$(uname -s)" == Darwin ]] || { echo 'macOS only'; return 1; }
    [[ $EUID != 0 ]] || { echo 'Run with bash, NOT sudo. Installers request sudo when needed.'; return 1; }
    exec </dev/tty >/dev/tty 2>&1 || return 1
    umask 077
    WORK=$(mktemp -d "${TMPDIR:-/tmp}/helfy-onboarding.XXXXXX") || return 1
    trap cleanup EXIT
    trap 'cleanup; exit 130' INT TERM
    mkdir -p "$HOME/Library/Logs/Helfy" || return 1
    LOG_FILE="$HOME/Library/Logs/Helfy/onboarding-$(date +%Y%m%d-%H%M%S).log"
    # Admin credentials/passwords are intentionally NOT captured in this log.
    printf 'Onboarding on %s, macOS %s, source %s\n' "$(scutil --get ComputerName 2>/dev/null)" \
        "$(sw_vers -productVersion 2>/dev/null)" "${ONBOARD_SRC:+snapshot }${ONBOARD_REV:-$BASE_URL}" > "$LOG_FILE"
    if [[ $AUTO == 1 ]]; then
        run_queue
        return $?
    fi
    menu
}

# Runs when executed (file or `curl | bash`), not when sourced by the tests.
if [[ "${BASH_SOURCE[0]:-}" == "$0" || -z "${BASH_SOURCE[0]:-}" ]]; then main "$@"; exit $?; fi

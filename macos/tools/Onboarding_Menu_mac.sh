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
# Flow: choose -> ALL questions asked up front (computer name, employee,
# REMOVE) -> every task staged + syntax-checked -> one sudo prompt (kept alive) ->
# employee user created (macOS asks for its passwords) ->
# tasks run one at a time with a timeout, Mac kept awake -> apps opened as the
# technician -> final checks + one summary dialog. Log: ~/Library/Logs/Helfy/.
set -o pipefail
BASE_URL="${NSIGHT_SCRIPTS_REPO_BASE:-https://raw.githubusercontent.com/nirli-439/n-sight_scripts/main}"
BASE_URL="${BASE_URL%/}"

# Order follows the Windows USB rules: computer name BEFORE the agent (N-central
# registers the name), Bitdefender AFTER the agent, tweaks last, removal never by default.
NAMES=('IT SSH access' 'Computer name (IA-xxx)' 'N-central agent' 'Bitdefender' 'Google Chrome' 'Chrome default browser' 'Google Drive' 'Slack' 'Twingate' 'Homebrew' 'Claude Desktop' 'ChatGPT Desktop' 'Gemini Desktop' 'Figma Desktop' 'Claude Code (CLI)' 'Git setup' '1Password' 'NirTab' 'Mac settings' 'Power on charger' 'Screen lock 15 min' 'Pin apps to Dock' 'Remove old N-sight agent' 'Refresh N-central + TC' 'Employee user')
PATHS=('tasks/Enable_IT_SSH_mac.sh' 'tasks/Rename_Hostname_mac.sh' 'tasks/Install_NCentral_Agent_mac.sh' 'tasks/Install_BitdefenderAgent_mac.sh' 'tasks/Install_Chrome_mac.sh' '' 'tasks/Install_GoogleDrive_mac.sh' 'tasks/Install_Slack_mac.sh' '' '' '' '' '' '' '' '' '' 'tasks/Install_NirTab_mac.sh' 'tasks/Configure_Mac_Defaults_mac.sh' 'tasks/Remediate_Power_mac.sh' 'tasks/Remediate_ScreenLock_Timeout_mac.sh' '' 'tasks/Remove_NSight_Agent_mac.sh' 'tasks/Refresh_NCentral_Mac.sh' '')
SELECTED=(1 1 1 1 1 1 1 1 1 1 1 1 1 1 0 0 0 1 1 1 1 0 0 0 1)
# Seconds before a hung task is killed and the queue moves on (0 = interactive, no limit).
TIMEOUTS=(60 120 900 1200 900 150 900 900 900 2400 1200 1200 1200 1200 900 900 1200 600 300 60 60 60 300 300 60)
# GUI apps opened after the whole queue (empty = agent/CLI/settings task).
APPS=('' '' '' '' '/Applications/Google Chrome.app' '' '/Applications/Google Drive.app' '/Applications/Slack.app' '/Applications/Twingate.app' '' '/Applications/Claude.app' '/Applications/ChatGPT.app' '/Applications/Gemini.app' '/Applications/Figma.app' '' '' '/Applications/1Password.app' '/Applications/NirTab.app' '' '' '' '' '' '' '')
I_NAME=1 I_AGENT=2 I_BREW=9 I_NIRTAB=17 I_REMOVE=22 I_REFRESH=23 I_EMP=24
EMP_USER='' EMP_NAME=''
TC_CLEAN=0   # Refresh: also wipe Take Control so N-central reinstalls it (asked up front)
RESULTS=()
for ((_i=0; _i<${#NAMES[@]}; _i++)); do
    if [[ ${SELECTED[$_i]} == 1 ]]; then RESULTS[$_i]='Ready'; else RESULTS[$_i]='Optional'; fi
done
unset _i
NEW_NAME='' AUTO=0 KEEPALIVE_PID='' CAFFEINATE_PID='' CURRENT_PID=''

launch_app() {
    [[ -d "$1" && ! -L "$1" ]] || return 1
    # Absolute app path opens the installed copy as this technician, never as root.
    open -a "$1"
}

toggle() { SELECTED[$1]=$((1 - SELECTED[$1])); }

popup() {   # popup TITLE MESSAGE [log|report] - extra buttons: "Open log", "Make problem report"
    # Arguments, not interpolated AppleScript: app names/messages cannot inject code.
    local btns='{"OK"}' def='"OK"' wait=120 out
    case "${3:-}" in
        log)    btns='{"Open log", "OK"}'; wait=300 ;;
        report) btns='{"Open log", "Make problem report", "OK"}'; def='"Make problem report"'; wait=300 ;;
    esac
    out=$(/usr/bin/osascript -e 'on run argv' \
        -e "display dialog (item 2 of argv) with title (item 1 of argv) buttons $btns default button $def with icon note giving up after $wait" \
        -e 'end run' -- "$1" "$2" 2>/dev/null) || true
    case "$out" in
        *'Make problem report'*) make_report ;;
        *'Open log'*) /usr/bin/open -a Console "$LOG_FILE" 2>/dev/null ;;
    esac
}

# Live feedback while the queue runs. HELFY_QUIET=1 (tests) silences all of it.
notify() {   # banner in Notification Center, never blocks
    [[ -z "${HELFY_QUIET:-}" ]] || return 0
    /usr/bin/osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title "Helfy setup" subtitle (item 1 of argv)' \
        -e 'end run' -- "$1" "$2" >/dev/null 2>&1 &
}
sound() { [[ -z "${HELFY_QUIET:-}" ]] || return 0; /usr/bin/afplay "/System/Library/Sounds/$1.aiff" >/dev/null 2>&1 & }
progress_title() { [[ -n "${HELFY_QUIET:-}" ]] || printf '\033]0;Helfy setup - %s\007' "$1"; }

# "Make problem report" button: the same zip as  curl -fsSL is.gd/helfyreport | bash
make_report() {
    echo; echo 'Making the problem report (about 1 minute)...'
    notify 'Problem report' 'Collecting - the zip appears on the Desktop, AirDrop it to Nir'
    if stage_file tools/collect_report.sh "$WORK/report.sh" && /bin/bash -n "$WORK/report.sh"; then
        /bin/bash "$WORK/report.sh"
    else
        echo 'Could not get the report script - run:  curl -fsSL is.gd/helfyreport | bash'
    fi
}

# ---- "Allow" permissions: pop up a dialog, open the exact Settings page, close by itself
# as soon as macOS reports the permission granted (polled every 3 s). Never blocks forever.
SYS_TCC='/Library/Application Support/com.apple.TCC/TCC.db'
MDM_TCC='/Library/Application Support/com.apple.TCC/MDMOverrides.plist'
PERMS_SUMMARY=''

open_pane() {   # open_pane Privacy_AllFiles | Privacy_ScreenCapture | Privacy_Accessibility | Extensions
    local major; major=$(sw_vers -productVersion 2>/dev/null | cut -d. -f1)
    if [[ "$1" == Profiles ]]; then
        if [[ ${major:-0} -ge 13 ]]; then open 'x-apple.systempreferences:com.apple.Profiles-Settings.extension'
        else open 'x-apple.systempreferences:com.apple.preferences.configurationprofiles'; fi
    elif [[ "$1" == Extensions ]]; then
        if [[ ${major:-0} -ge 13 ]]; then open 'x-apple.systempreferences:com.apple.LoginItems-Settings.extension'
        else open 'x-apple.systempreferences:com.apple.preference.security?General'; fi
    elif [[ ${major:-0} -ge 13 ]]; then open "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?$1"
    else open "x-apple.systempreferences:com.apple.preference.security?$1"; fi
} >/dev/null 2>&1

# ask_allow TITLE MESSAGE PANE CHECK_FUNCTION -> 0 granted (verified), 1 skipped / timed out (15 min),
# 3 technician clicked "Done" but macOS does not show it yet (never re-asks: no endless popups)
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
            *Done*)   # TCC can lag a few seconds; then trust the technician instead of popping up again
                local k; for k in 1 2 3 4 5; do sleep 2; "$check" && { echo "    allowed: $title" | tee -a "$LOG_FILE"; return 0; }; done
                echo "    technician clicked Done, not visible to the check yet: $title" | tee -a "$LOG_FILE"
                return 3 ;;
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
BD_RE='bitdefender|epsecurity|bdldaemon|GUNFMW623Y'   # every Bitdefender component name seen on Macs
AGENT_RE='n-central|nagent|n-able|nable|msp-agent-core'
remote_app_installed() {
    ls -d /Applications/*.app /Library/MSP\ Anywhere* /Library/Application\ Support/MSP\ Anywhere* 2>/dev/null \
        | grep -Eiq 'msp anywhere|take ?control'
}
# N-central agent has a live TLS connection to the server (= registered and checking in).
ncentral_connected() {
    /usr/bin/sudo -n /usr/sbin/lsof -nP -a -c nagent -iTCP -sTCP:ESTABLISHED 2>/dev/null | grep -q ':443'
}
wait_ncentral() {   # right after the install: up to 90 s for the first check-in
    local end=$((SECONDS + ${HELFY_NC_WAIT:-90}))
    pgrep -x nagent >/dev/null 2>&1 || return 1
    while :; do ncentral_connected && return 0; [[ $SECONDS -lt $end ]] || return 1; sleep 5; done
}
mdm_enrolled() { profiles status -type enrollment 2>/dev/null | grep -q 'MDM enrollment: Yes'; }
# Polled while the MDM dialog is open: puts N-able's popup helper back when the agent removed it
# (IA-4244, 2026-12-30). The agent task installs the helper first, then stops: agent already there.
MDM_HELPER=/Library/DeviceManagementHelper/Controller
MDM_NEXT_TRY=0
mdm_ready() {
    mdm_enrolled && return 0
    [[ ! -f "$MDM_HELPER" && $SECONDS -ge $MDM_NEXT_TRY ]] || return 1
    MDM_NEXT_TRY=$((SECONDS + 30))
    stage_file tasks/Install_NCentral_Agent_mac.sh "$WORK/mdm-helper.sh" >>"$LOG_FILE" 2>&1 \
        && /usr/bin/sudo -n /bin/bash "$WORK/mdm-helper.sh" >>"$LOG_FILE" 2>&1
    return 1
}
no_ext_waiting() { ! systemextensionsctl list 2>/dev/null | grep -q 'waiting for user'; }
# macOS stores Bitdefender's Full Disk Access as EndpointSecurityClient, not as AllFiles.
bd_fda()  { tcc_allowed kTCCServiceSystemPolicyAllFiles "$BD_RE" mdm || tcc_allowed kTCCServiceEndpointSecurityClient "$BD_RE"; [[ $? != 1 ]]; }
agent_fda() { tcc_allowed kTCCServiceSystemPolicyAllFiles "$AGENT_RE" mdm; [[ $? != 1 ]]; }
rc_screen() { tcc_allowed kTCCServiceScreenCapture "$RC_RE"; [[ $? != 1 ]]; }
rc_access() { tcc_allowed kTCCServiceAccessibility "$RC_RE" mdm; [[ $? != 1 ]]; }

allow_result() { case $1 in 0) echo OK ;; 3) echo 'Done by technician (not verified)' ;; *) echo 'NOT allowed' ;; esac; }

# After the installers: everything macOS still wants a human "Allow" for, one popup each.
request_permissions() {
    [[ -z "${HELFY_NO_PERMS:-}" ]] || return 0
    local waiting r
    echo; echo 'Checking permissions macOS still wants approved...' | tee -a "$LOG_FILE"
    waiting=$(systemextensionsctl list 2>/dev/null | awk -F'\t' '/waiting for user/{print $NF}' | sed 's/ (.*//' | sort -u | tr '\n' ',' | sed 's/,$//; s/,/, /g')
    if [[ -n "$waiting" ]]; then
        ask_allow 'Allow system extensions' "Turn ON / Allow: $waiting
(System Settings > General > Login Items & Extensions; admin password may be asked)" Extensions no_ext_waiting ; r=$(allow_result $?)
            PERMS_SUMMARY+="System extensions: $r"$'\n'
    fi
    if [[ -d /Library/Bitdefender ]] && ! bd_fda; then
        ask_allow 'Bitdefender: Full Disk Access' 'Turn ON every Bitdefender entry in Full Disk Access.' Privacy_AllFiles bd_fda ; r=$(allow_result $?)
            PERMS_SUMMARY+="Bitdefender Full Disk Access: $r"$'\n'
    fi
    if [[ -d '/Library/N-central Agent' ]] && ! agent_fda; then
        ask_allow 'N-central agent: Full Disk Access' 'Turn ON the N-central Agent entries in Full Disk Access. Not listed? Click +, press Cmd+Shift+G and add /Library/MspAgent/msp-agent-core' Privacy_AllFiles agent_fda ; r=$(allow_result $?)
            PERMS_SUMMARY+="N-central Full Disk Access: $r"$'\n'
    fi
    if remote_app_installed; then
        if ! rc_access; then
            ask_allow 'Remote support: Accessibility' 'Turn ON MSP Anywhere / Take Control in Accessibility (lets IT control the mouse when you ask for help).' Privacy_Accessibility rc_access ; r=$(allow_result $?)
                PERMS_SUMMARY+="Remote support Accessibility: $r"$'\n'
        fi
        if ! rc_screen; then
            ask_allow 'Remote support: Screen Recording' 'Turn ON MSP Anywhere / Take Control in Screen & System Audio Recording (Apple requires this one click).' Privacy_ScreenCapture rc_screen ; r=$(allow_result $?)
                PERMS_SUMMARY+="Remote support Screen Recording: $r"$'\n'
        fi
    fi
    # Last: on a new device the agent removes the helper until Device Management is on in N-central.
    if [[ -d '/Library/N-central Agent' ]] && ! mdm_enrolled; then
        ask_allow 'Enroll this Mac in MDM' '1. N-central > this device > Settings > Device Management for Apple: turn on the user prompt, Save, Display User Prompt Now.
2. Click Continue in the N-able popup, then approve the profile in System Settings > General > Device Management (admin password).
No popup after a minute? Click Display User Prompt Now again.' Profiles mdm_ready ; r=$(allow_result $?)
            PERMS_SUMMARY+="MDM enrollment: $r"$'\n'
    fi
    [[ -n "$PERMS_SUMMARY" ]] || echo '    nothing to approve' | tee -a "$LOG_FILE"
    return 0
}

confirm_remove() {
    local answer
    printf '\nWARNING: removes the OLD N-sight agent (keep it until N-central shows this Mac). Take Control is preserved.\nType REMOVE to confirm: '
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

# ---------------------------------------------------------------- employee user
has_token() { sysadminctl -secureTokenStatus "$1" 2>&1 | grep -q ENABLED; }
is_admin()  { dseditgroup -o checkmember -m "$1" admin >/dev/null 2>&1; }

# Standard (never admin) local user. Runs in the foreground BEFORE the queue, because macOS
# itself asks for the passwords ("-"): they never reach the arguments, the log or this repo.
# First in line also means the per-user tasks (Mac settings, screen lock) cover the new home.
create_employee() {
    local tech n; tech=$(id -un)
    if id "$EMP_USER" >/dev/null 2>&1; then
        echo "User $EMP_USER already exists - not changed." | tee -a "$LOG_FILE"; return 0
    fi
    printf '\nCreating employee user %s (%s), standard user.\n' "$EMP_USER" "$EMP_NAME" | tee -a "$LOG_FILE"
    echo "macOS asks for: a TEMPORARY password for $EMP_USER, and the password of YOUR account ($tech)."
    for n in 1 2 3; do
        # -adminUser gives the SecureToken: without it the employee cannot unlock FileVault at startup.
        ( umask 022; sudo sysadminctl -addUser "$EMP_USER" -fullName "$EMP_NAME" -shell /bin/zsh \
            -home "/Users/$EMP_USER" -password - -adminUser "$tech" -adminPassword - )
        id "$EMP_USER" >/dev/null 2>&1 && break
        echo "User was not created (attempt $n of 3)."
    done
    id "$EMP_USER" >/dev/null 2>&1 || return 1
    [[ -d "/Users/$EMP_USER" ]] || ( umask 022; sudo /usr/sbin/createhomedir -c -u "$EMP_USER" >/dev/null 2>&1 )
    echo "Type the temporary password of $EMP_USER once more to check it:"
    if dscl . -authonly "$EMP_USER"; then echo 'Password OK'
    else echo "Password did NOT match. Reset it in System Settings > Users & Groups before handing over."; fi
    # After the check: an expired password would fail it.
    sudo pwpolicy -u "$EMP_USER" -setpolicy 'newPasswordRequired=1' >/dev/null 2>&1 \
        || echo 'Could not force a password change at first login.' | tee -a "$LOG_FILE"
}

# The queue step only reports what is really on the Mac.
check_employee() {
    id "$EMP_USER" >/dev/null 2>&1 || { echo "User $EMP_USER was not created."; return 1; }
    if is_admin "$EMP_USER"; then echo "$EMP_USER is an ADMIN - employees must be standard users."; return 233; fi
    [[ -d "/Users/$EMP_USER" ]] || { echo "No home folder yet - macOS builds it at first login."; return 233; }
    has_token "$EMP_USER" || { echo "$EMP_USER has no SecureToken: cannot unlock FileVault at startup. Run: sudo sysadminctl -secureTokenOn $EMP_USER -password - -adminUser $(id -un) -adminPassword -"; return 233; }
    echo "$EMP_USER: standard user, home folder, SecureToken OK"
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
        # "&&": when the task ends first the sleep is killed, and that must not count as a timeout.
        ( sleep "$secs" && { : > "$mark"; kill_tree "$pid"; } ) &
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
        "$I_NAME")  run_timed "$t" sudo /bin/bash "$task" "$NEW_NAME"; rc=$? ;;
        "$I_AGENT") run_timed "$t" sudo /bin/bash "$task"; rc=$? ;;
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
        "$I_EMP") run_timed "$t" check_employee; rc=$? ;;
        "$I_REMOVE") run_timed "$t" sudo /bin/bash "$task" --no-popup; rc=$? ;;
        "$I_REFRESH") if [[ $TC_CLEAN == 1 ]]; then run_timed "$t" sudo /bin/bash "$task" --clean-take-control; else run_timed "$t" sudo /bin/bash "$task"; fi; rc=$? ;;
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

# Did the selected tweaks really stick? (reads the live settings, not the task's exit code)
# Only root and the IT admin running this may be admin; employees are standard users.
extra_admins() { dscl . -read /Groups/admin GroupMembership 2>/dev/null | tr ' ' '\n' | grep -vxE "GroupMembership:|root|$(id -un)" | tr '\n' ' ' | sed 's/ $//'; }

tweak_checks() {
    local ok=0 ac idle ask
    if [[ ${SELECTED[19]:-0} == 1 ]]; then
        ac=$(pmset -g custom 2>/dev/null | awk '/^AC Power:/{f=1;next} /Power:/{f=0} f'); [[ -n "$ac" ]] || ac=$(pmset -g custom 2>/dev/null)
        if printf '%s\n' "$ac" | grep -Eq '^ *sleep +0( |$)'; then echo 'OK   No sleep on charger'; else echo '--   Mac still sleeps on charger'; ok=1; fi
    fi
    if [[ ${SELECTED[20]:-0} == 1 ]]; then
        idle=$(defaults -currentHost read com.apple.screensaver idleTime 2>/dev/null); ask=$(defaults read com.apple.screensaver askForPassword 2>/dev/null)
        if [[ "$idle" =~ ^[0-9]+$ && $idle -gt 0 && $idle -le 900 && "$ask" == 1 ]]; then echo "OK   Screen lock $((idle / 60)) min + password"
        else echo "--   Screen lock not set (idle '${idle:-?}', password '${ask:-?}') - the MDM baseline profile also sets it"; ok=1; fi
    fi
    if [[ ${SELECTED[20]:-0} == 1 ]] && sysadminctl -screenLock status 2>&1 | grep -Eq 'delay is [0-9]+ seconds|is off'; then
        echo '--   Password is not asked at once after the screen locks. Run: sysadminctl -screenLock immediate -password -'; ok=1
    fi
    if [[ ${SELECTED[18]:-0} == 1 ]]; then
        if [[ "$(defaults read NSGlobalDomain AppleShowAllExtensions 2>/dev/null)" == 1 && "$(defaults read com.apple.dock show-recents 2>/dev/null)" == 0 ]]; then
            echo 'OK   Mac settings applied'; else echo '--   Mac settings not applied'; ok=1; fi
    fi
    if [[ ${SELECTED[5]:-0} == 1 ]]; then
        if chrome_is_default; then echo 'OK   Chrome is the default browser'; else echo '--   Chrome is NOT the default browser (confirm the macOS dialog)'; ok=1; fi
    fi
    return $ok
}

final_checks() {
    # Same idea as the Windows USB "Final checks": what is actually on the Mac now.
    local name ok=1 i
    name=$(scutil --get ComputerName 2>/dev/null)
    if [[ "$name" =~ ^IA-[0-9]+$ ]]; then echo "OK   Computer name $name"; else echo "--   Computer name '$name' is not an IA-xxx asset key"; ok=0; fi
    if ! pgrep -x nagent >/dev/null 2>&1; then echo '--   N-central agent not running'; ok=0
    elif ncentral_connected; then echo 'OK   N-central agent running + connected to the server'
    else echo '--   N-central agent running but NOT connected (network / firewall / expired token?)'; ok=0; fi
    if pgrep -x rmmagentd >/dev/null 2>&1; then echo '--   old N-sight agent still installed (menu: Remove old N-sight agent)'; fi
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
    if nc -z -G 2 127.0.0.1 22 >/dev/null 2>&1 && /usr/bin/sudo -n /bin/bash -c 'grep -qs " helfy-mac-admin$" /Users/*/.ssh/authorized_keys'; then
        echo 'OK   IT SSH access (Remote Login + key)'
    else
        echo '--   IT SSH access missing (run: IT SSH access)'; ok=0
    fi
    name=$(extra_admins)
    if [[ -z "$name" ]]; then echo 'OK   No extra admin accounts'
    else echo "--   Extra admin account(s): $name. Remove with: sudo dseditgroup -o edit -d NAME -t user admin"; ok=0; fi
    tweak_checks || ok=0
    for ((i=0; i<${#NAMES[@]}; i++)); do
        [[ ${SELECTED[$i]:-0} == 1 && -n ${APPS[$i]} ]] || continue
        if [[ -d ${APPS[$i]} ]]; then echo "OK   ${NAMES[$i]}"; else echo "--   ${NAMES[$i]} missing"; ok=0; fi
    done
    [[ $ok == 1 ]]
}

# run_step INDEX LABEL: one task with live feedback (Terminal title, banner, sound on a problem).
run_step() {
    local i=$1 label=$2 rc t0=$SECONDS next=${3:-}
    printf '\n===== %s %s =====\n' "$label" "${NAMES[$i]}" | tee -a "$LOG_FILE"
    progress_title "$label ${NAMES[$i]}"
    run_task "$i"; rc=$?
    if [[ $i == "$I_AGENT" && $rc == 0 ]]; then
        echo 'Waiting for the N-central agent to check in with the server (max 90 s)...' | tee -a "$LOG_FILE"
        if wait_ncentral; then RESULTS[$i]='Done - connected to N-central'
        else RESULTS[$i]='Installed - not connected to N-central yet (check the console in a few min)'; fi
    fi
    printf '%s: %s (%ss)\n' "${NAMES[$i]}" "${RESULTS[$i]}" "$((SECONDS - t0))" | tee -a "$LOG_FILE"
    if [[ $rc == 0 ]]; then notify "$label ${NAMES[$i]}: OK" "${RESULTS[$i]} ($((SECONDS - t0)) s)${next:+ - next: $next}"
    else notify "$label ${NAMES[$i]}: PROBLEM" "${RESULTS[$i]}${next:+ - continuing with $next}"; sound Basso; fi
    return $rc
}

run_selected() {
    local i j rc failed=0 count=0 total=0 summary='' title='Setup finished' checks='' next t_start=$SECONDS
    local ready=() retry=()
    for ((i=0; i<${#NAMES[@]}; i++)); do [[ ${SELECTED[$i]:-0} != 1 ]] || total=$((total + 1)); done
    [[ $total == 0 ]] || notify "Starting $total step(s)" 'Keep the Mac on the charger with the lid open. A note pops up after every step.'
    for ((i=0; i<${#NAMES[@]}; i++)); do
        [[ ${SELECTED[$i]:-0} == 1 ]] || continue
        count=$((count + 1)); next=''
        for ((j=i+1; j<${#NAMES[@]}; j++)); do [[ ${SELECTED[$j]:-0} != 1 ]] || { next=${NAMES[$j]}; break; }; done
        run_step "$i" "[$count/$total]" "$next"; rc=$?
        # Plain failures get one automatic retry at the end (not timeouts or the removal).
        if [[ $rc == 1 && $i != "$I_REMOVE" && ${RESULTS[$i]} != Timed* ]]; then
            retry+=("$i")
        elif [[ $rc != 0 ]]; then
            failed=1
        elif [[ -n ${APPS[$i]} ]]; then
            ready+=("$i")
        fi
    done
    if [[ ${#retry[@]} -gt 0 ]]; then
        printf '\n%s step(s) failed - retrying once in %ss...\n' "${#retry[@]}" "${HELFY_RETRY_WAIT:-15}" | tee -a "$LOG_FILE"
        notify "Retrying ${#retry[@]} failed step(s)" "$(for i in "${retry[@]}"; do printf '%s, ' "${NAMES[$i]}"; done | sed 's/, $//')"
        sleep "${HELFY_RETRY_WAIT:-15}"
        for i in "${retry[@]}"; do
            run_step "$i" '[retry]'; rc=$?
            if [[ $rc != 0 ]]; then failed=1
            else RESULTS[$i]="${RESULTS[$i]} (2nd try)"; [[ -z ${APPS[$i]} ]] || ready+=("$i"); fi
        done
    fi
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
    [[ $checks != *'--   '* ]] || title="$title - final checks need attention"
    [[ $count != 0 ]] || title='No tasks run'
    progress_title "$title"
    if [[ $count != 0 ]]; then
        if [[ $title == 'Setup finished' ]]; then sound Glass; notify 'All done' "$count step(s) in $(((SECONDS - t_start) / 60)) min"
        else sound Basso; notify "$title" 'Details in the summary window'; fi
    fi
    local mode=log; [[ $title == 'Setup finished' || $count == 0 ]] || mode=report
    popup "$title" "${summary:-No tasks selected.}${checks:+$'\n'Final checks:$'\n'$checks}"$'\n'"Log: $LOG_FILE"$'\n'"$([[ $mode == report ]] && echo 'Something wrong? Click "Make problem report" and AirDrop the zip to Nir.')" "$mode"
    return "$failed"
}

serial_number() {
    ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | awk -F'"' '/IOPlatformSerialNumber/{print $4; exit}'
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
            printf '\nComputer name = Jira Assets key (N-central names the device from it). This serial is not in the asset map yet.\n'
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
    if [[ ${SELECTED[$I_EMP]:-0} == 1 ]]; then
        while [[ -z "$EMP_USER" ]]; do
            printf '\n'
            read -r -p 'Employee work email or username [Enter = skip]: ' answer || answer=''
            [[ -n "$answer" ]] || break
            answer=$(printf '%s' "${answer%%@*}" | tr '[:upper:]' '[:lower:]')
            if [[ ! "$answer" =~ ^[a-z][a-z0-9._-]{0,30}$ ]]; then echo 'Use English letters, digits, . - or _ (max 31).'; continue; fi
            if [[ "$answer" == "$(id -un)" ]]; then echo 'That is the account you are using now. Type the employee.'; continue; fi
            if ! id "$answer" >/dev/null 2>&1; then
                if [[ -e "/Users/$answer" ]]; then echo "Folder /Users/$answer already exists without a user. Pick another name."; continue; fi
                read -r -p "Full name [$answer]: " EMP_NAME || EMP_NAME=''
            fi
            EMP_USER=$answer; EMP_NAME=${EMP_NAME:-$answer}
        done
        if [[ -z "$EMP_USER" ]]; then SELECTED[$I_EMP]=0; RESULTS[$I_EMP]='Skipped - no name'; fi
    fi
    if [[ ${SELECTED[$I_REMOVE]} == 1 ]] && ! confirm_remove; then
        SELECTED[$I_REMOVE]=0; RESULTS[$I_REMOVE]='Cancelled'
    fi
    if [[ ${SELECTED[$I_REFRESH]:-0} == 1 ]]; then
        printf '\nRefresh N-central restarts the agent + Take Control. If Take Control still does not start,\n'
        printf 'wipe it so N-central reinstalls it (FIRST untick "Install Take Control" in the device'"'"'s Remote Control Settings).\n'
        read -r -p 'Type WIPE to also wipe Take Control (Enter = restart only): ' answer || answer=''
        if [[ "$answer" == WIPE ]]; then TC_CLEAN=1; else TC_CLEAN=0; fi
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
    [[ ${SELECTED[$I_EMP]:-0} != 1 ]] || create_employee
    mdm_enroll
    run_selected
    local rc=$?; EMP_USER='' EMP_NAME=''   # the next run from the menu asks again
    return $rc
}

# Already-set-up Mac that is assigned to the MDM in Apple Business Manager: ask macOS to
# enroll now (shows "Device Enrollment" notification -> user approves in System Settings).
# New/erased Macs enroll by themselves in Setup Assistant. Never blocks the queue.
mdm_enroll() {
    profiles status -type enrollment 2>/dev/null | grep -q 'MDM enrollment: Yes' && { echo 'MDM: already enrolled'; return 0; }
    echo 'MDM: not enrolled - asking Apple Business Manager for this Mac...' | tee -a "$LOG_FILE"
    if sudo /usr/bin/profiles renew -type enrollment >>"$LOG_FILE" 2>&1; then
        echo '>>> Click the "Device Enrollment" notification (or System Settings > General > Device Management) and approve.'
        if [[ -z "${HELFY_NO_PERMS:-}" ]] && ask_allow 'Enroll this Mac' 'Click the "Device Enrollment" notification, or Device Management in System Settings, and approve (admin password). The Helfy profiles arrive after that.' Profiles mdm_enrolled; then
            notify 'Enrolled in MDM' 'Helfy profiles will arrive in a few minutes'
        fi
    else
        echo 'MDM: not in Apple Business Manager - N-central shows its own enrollment popup after the agent is installed.' | tee -a "$LOG_FILE"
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
        printf '\nUp/Down: move | Space or 1-9: toggle | t: type numbers | a: all (no removal/refresh) | n: none\nEnter: run selected in order | q: quit\n'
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
            a|A) for ((i=0; i<${#NAMES[@]}; i++)); do SELECTED[$i]=1; done; SELECTED[$I_REMOVE]=0; SELECTED[$I_REFRESH]=0 ;;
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

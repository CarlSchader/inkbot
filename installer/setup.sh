#!/usr/bin/env bash
# InkBot standalone setup template. Generate the release script with make setup.
set +x
set -euo pipefail
umask 077
export LC_ALL=C
shopt -u nocasematch

version=0.20.0
app_sha=@APP_SHA256@
helper_sha=@HELPER_SHA256@

embedded_helper() {
    cat <<'__INKBOT_TABLET_SCRIPT__'
# @EMBED_TABLET@
__INKBOT_TABLET_SCRIPT__
}

say() { printf '%s\n' "$*" >&2; }
die() { say "InkBot: $*"; exit 1; }
usage() {
    cat <<'HELP'
Usage: bash inkbot-setup [--host root@10.11.99.1] [--login | --resume] [--cli] [--no-open]

  No action flag  Install, update or verify an official manual release, then choose a provider.
  --login         Set up a provider on an existing install. No UI restart.
  --resume        Reuse the previous mode after reboot. No login or download.
  --cli           Choose in the terminal (new ChatGPT login still uses a browser).
  --no-open       Show the private link in this terminal instead of opening it.
  --host          Use root@ plus an IPv4 address or DNS name instead of USB.

Run in a private terminal on your Mac or Linux computer, not on the tablet.
Back up your tablet first. SSH must already work. This script never enables
Developer Mode, changes boot settings or installs over a managed installation.
HELP
}

host=root@10.11.99.1
host_set=no
action=install
cli=no
auto_open=yes
while (( $# )); do
    case $1 in
        --host)
            [[ $# -ge 2 && $host_set == no ]] || die 'Specify --host root@address once.'
            host=$2; host_set=yes; shift ;;
        --login|--resume)
            [[ $action == install ]] || die 'Choose either --login or --resume.'
            action=${1#--} ;;
        --cli) cli=yes ;;
        --no-open) auto_open=no ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done
host_re='^root@([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)*[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$'
[[ ${#host} -le 258 && $host =~ $host_re ]] || die 'Use --host root@address (IPv4 or DNS name only).'
[[ $action != resume || $cli == no ]] || die '--resume does not run the CLI wizard.'
[[ -t 0 && -t 1 && -t 2 ]] || die 'Use a private interactive terminal. Do not pipe this script to bash.'
[[ $app_sha =~ ^[0-9a-f]{64}$ && $helper_sha =~ ^[0-9a-f]{64}$ ]] || die 'Use the release inkbot-setup, not the source template.'

for tool in ssh mktemp; do command -v "$tool" >/dev/null || die "Install $tool first."; done
if command -v sha256sum >/dev/null; then
    hash=(sha256sum)
elif command -v shasum >/dev/null; then
    hash=(shasum -a 256)
else
    die 'Install sha256sum or shasum first.'
fi
verify() {
    local sum
    sum=$("${hash[@]}" < "$1") || die 'Cannot verify SHA-256.'
    [[ ${sum%% *} == "$2" ]] || die 'SHA-256 mismatch. Stop and get a fresh verified release.'
}
confirm() {
    local answer
    say "$1"
    printf 'Type yes to continue: ' >&2
    IFS= read -r answer && [[ $answer == yes ]] || die "Canceled. $2"
}
fetch() {
    command -v curl >/dev/null || die 'Install curl first.'
    say "Downloading $1…"
    curl -q -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 20 --max-time 300 \
        -o "$work/$1" "$2" || die 'Download failed. Check your connection and the published release.'
    verify "$work/$1" "$3"
}

# Keep a short, private UNIX socket path even on macOS. No ssh_config
# forwards or local commands; normal OpenSSH key, agent and password prompts
# and known_hosts verification still apply. Do not forward the agent.
work=$(mktemp -d /tmp/inkbot-setup.XXXXXXXX) || die 'Cannot create private workspace.'
stage=''
connected=no
common=(-F /dev/null -S "$work/ssh" -o ForwardAgent=no -o ForwardX11=no -o GatewayPorts=no
        -o PermitLocalCommand=no -o StrictHostKeyChecking=ask)
mux() {
    # If the original session dies, fail instead of silently reconnecting.
    ssh "${common[@]}" -o ControlMaster=no -o BatchMode=yes -o ProxyCommand=false "$@"
}
bootstrap() { mux -T "$host" "sh -s -- $*" < "$work/tablet.sh"; }
run() { mux -nT "$host" "sh $stage/tablet.sh $*"; }
cleanup() {
    local status=$?
    trap - EXIT INT TERM HUP
    set +e
    if [[ -n $stage ]] && ! bootstrap clean "$stage"; then
        say "Could not confirm cleanup of $stage. Check for a running setup job; do not delete active files."
        status=1
    fi
    if [[ $connected == yes || -S $work/ssh ]]; then
        if ! mux -O exit "$host" >/dev/null 2>&1; then
            say 'Could not confirm SSH shutdown. Check the connection before running setup again.'
            status=1
        fi
    fi
    rm -rf "$work"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
embedded_helper > "$work/tablet.sh"
verify "$work/tablet.sh" "$helper_sha"

# The directory was made by the embedded helper. All other arguments here
# are literal file names; no user input is evaluated by a remote shell.
upload() {
    local result
    result=$(mux -T "$host" "umask 077; cd '$stage' && set -C && cat > '$1' && sha256sum '$1'" < "$work/$1") ||
        die 'Transfer failed. Check the USB connection and free space.'
    [[ $result == "$2  $1" ]] || die 'Tablet SHA-256 mismatch. Nothing transferred will be executed.'
}

# Never give a remote URL to an opener. Only the expected one-use loopback
# invitation may appear in a temporary private redirect, not in process argv.
show_invitation() {
    printf 'Open this private, single-use link on this computer within 10 minutes:\n%s\n' "$1" >/dev/tty
}
open_invitation() {
    local opener=''
    if [[ $auto_open == yes ]]; then
        case $(uname -s) in Darwin) opener=open ;; Linux) opener=xdg-open ;; esac
    fi
    if [[ -n $opener ]] && command -v "$opener" >/dev/null; then
        printf '%s\n' '<!doctype html><meta name="referrer" content="no-referrer">' \
            "<meta http-equiv=\"refresh\" content=\"0;url=$1\">" > "$work/connect.html" || return 1
        # xdg-open may remain attached to the browser for its whole lifetime.
        # Do not let it inherit the SSH stream or hold the results pipe open.
        (
            if ! "$opener" "$work/connect.html" && [[ -f $work/connect.html ]]; then
                show_invitation "$1"
            fi
        ) </dev/null >/dev/null 2>&1 &
        say 'Continue in your browser. If it does not open, cancel and rerun with --no-open.'
    else
        show_invitation "$1"
    fi
}

browser_result() {
    local line invited=no picked='' invite_re='^http://127\.0\.0\.1:47832/connect/[0-9a-f]{48}$'
    while IFS= read -r line; do
        if [[ $line =~ $invite_re && $invited == no ]]; then
            invited=yes
            open_invitation "$line" || return 1
        else
            case $line in
                demo|live|chatgpt|openai|openrouter|custom)
                    [[ -z $picked ]] || return 1
                    picked=$line ;;
            esac
        fi
    done
    [[ $invited == yes && -n $picked ]] || return 1
    printf '%s\n' "$picked"
}

say "InkBot $version · Connecting to $host with OpenSSH. Verify the tablet's host key before accepting it."
master=(-M -N -f -T -o ControlPersist=600 -o ConnectionAttempts=1 -o ConnectTimeout=20
        -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3)
if [[ $action != resume ]]; then
    master+=(-L 127.0.0.1:47832:127.0.0.1:47832)
fi
# shellcheck disable=SC2029 # The validated destination is local; there is no remote command here.
ssh "${common[@]}" "${master[@]}" "$host" || die 'Could not open SSH. Check USB, the host key and any other sign-in using port 47832.'
connected=yes
probe=$(bootstrap probe) || die 'Tablet preflight failed. Resolve the reported problem before retrying.'
probe_re='^(armv7|arm64) (absent|0\.4\.0|0\.5\.0|0\.6\.0|0\.7\.0|0\.7\.1|0\.8\.0|0\.9\.0|0\.10\.0|0\.11\.0|0\.12\.0|0\.13\.0|0\.14\.0|0\.14\.1|0\.15\.0|0\.16\.0|0\.17\.0|0\.18\.0|0\.19\.0|0\.20\.0|manual) (absent|ready) (active|stock)$'
[[ $probe =~ $probe_re ]] || die 'Unrecognized tablet preflight reply. No install attempted.'
IFS=' ' read -r arch app xovi ui <<< "$probe"
say "Tablet: $arch · InkBot: $app · XOVI: $xovi · UI: $ui"
if [[ $action != install && ( $app != "$version" || $xovi != ready ) ]]; then
    die 'Use the setup script matching your installed release. For a first install or upgrade, omit --login and --resume.'
fi
if [[ $xovi == absent && ( $app != absent || $ui != stock ) ]]; then
    die 'Inconsistent XOVI state; inspect the existing installation manually.'
fi

say 'In live chats with tools, Saved text, Search library and Saved images are on by default.'
say 'The model can request excerpts from your library and images of one saved page per question without a preview.'
say 'That can include scans or handwriting from other documents.'
say 'Before sending, open Sharing → Document access and turn off Saved text to block all three. Choices persist across providers.'
say 'Circle uses only its box. Crop image and Attach view each need separate approval every time.'
say 'Exa replaces DuckDuckGo for Web search. There is no fallback. Setup does not approve Exa.'
say 'Saved Web Off stays off. Without a choice or with the old Web On, choose Use Exa or Keep Web off on the tablet, then tap Send again.'
say 'With Web on, even a local model can ask InkBot to send Exa terms from your chat or notes. Exa sees your IP address and any date filter.'
say 'Search needs no API key. Extra model requests may cost more.'
say 'On OpenRouter with Web on, requiring tool support can change the route and price. InkBot does not change your selected model ID.'
say 'To opt out later, tap Sharing → Web: On → Turn off. Your choice applies across providers.'
if [[ $app != "$version" ]]; then
    say 'InkBot saves separate chats on the tablet by default, including in demo.'
    say 'Text, ink, replies, activity times and page references are not encrypted.'
    say 'New chat keeps saved chats. Turning off History in Chats → Settings deletes all chats for this document and provider profile.'
    say 'Back up first. Versions before 0.11.0 cannot read chats saved in the new format.'
    say 'Rolling back the app does not restore chat history. Keep the files intact and use 0.11.0 or later to read them.'
fi
if [[ $app == manual ]]; then
    say "The existing manual installation matches the official InkBot $version release. No files need replacing."
    say 'Live chat can check GitHub daily; you can turn this off in Menu → Updates. Downloads and installs need approval.'
    confirm 'Register this installation for in-app updates and continue to provider setup?' 'No registration attempted.'
elif [[ $app != "$version" ]]; then
    say 'Back up your tablet before proceeding. Setup plan:'
    if [[ $app == absent ]]; then
        say " • Install standalone InkBot $version, then choose a provider."
    else
        say " • Stop the InkBot bridge and update $app to $version. Keep the old app as .inkbot-previous-$app and preserve saved settings."
    fi
    if [[ $xovi == absent ]]; then
        say ' • Install official XOVI v19 + Qt Resource Rebuilder and build its table. These third-party mods change the tablet UI.'
    fi
    if [[ $xovi == absent || $ui == active ]]; then
        say ' • Interrupt the UI now and return it to stock. This can take several minutes; stay connected and unlock the tablet if prompted.'
        say ' • A second UI restart for activation requires separate approval.'
    else
        say ' • Keep the stock UI running until you approve activation.'
    fi
    say ' • Enable in-app updates. Live chat can check GitHub daily; you can turn this off. No automatic downloads or installs.'
    confirm 'Save and close all documents. Proceed with this plan?' 'No install attempted.'
    fetch inkbot.tar.gz "https://github.com/CarlSchader/inkbot/releases/download/v$version/inkbot-$version.tar.gz" "$app_sha"
    if [[ $xovi == absent ]]; then
        case $arch in
            arm64) asset=aarch64; pin=32d64d1262ddc984e3235c7d0340a398fe6d5b3efa6a979865f5977b32630d27 ;;
            armv7) asset=arm32; pin=9aa00537ad41e9be0c3151992bfc25106465318cf5bb4c41cf59b3ddd4866377 ;;
        esac
        fetch xovi.tar.gz "https://github.com/asivery/rm-xovi-extensions/releases/download/v19-23052026/xovi-$asset.tar.gz" "$pin"
    fi
fi

if [[ $action == resume ]]; then
    confirm 'Resume the previous InkBot provider and restart its bridge without signing in?' 'No provider selected.'
fi
remote_dir=$(bootstrap stage) || die 'Could not create private tablet staging.'
[[ $remote_dir =~ ^/home/root/\.inkbot-setup\.[a-zA-Z0-9]{8}$ ]] || die 'Unexpected staging directory. Stopping.'
stage=$remote_dir
upload tablet.sh "$helper_sha"
if [[ $app == manual ]]; then
    run register || die 'Could not register the existing app. Check the installation and use the matching setup script.'
elif [[ $app != "$version" ]]; then
    upload inkbot.tar.gz "$app_sha"
    if [[ $xovi == absent ]]; then upload xovi.tar.gz "$pin"; fi
    say 'Installing verified files. Stay connected and unlock the tablet if prompted.'
    run install "$app" "$xovi" "$ui" || die 'Install did not complete. Check tablet state before retrying.'
    ui=stock
fi

selected=''
if [[ $action == resume ]]; then
    selected=$(run resume) || die 'Could not resume. Use --login to choose a provider.'
else
    say 'Keep this terminal open. Your choice starts or switches the bridge. Choose demo for offline use.'
    if [[ $cli == yes ]]; then
        mux -tt "$host" "sh $stage/tablet.sh setup --cli" || die 'Terminal setup stopped. Run again with --cli to finish. No UI activation attempted.'
    else
        selected=$(run setup 2>&1 | browser_result) || die 'Browser setup canceled, expired or failed. Run again with --no-open or --cli to finish. No UI activation attempted.'
        rm -f "$work/connect.html"
    fi
fi
provider=$(run health) || die 'The selected InkBot bridge is not ready. Check its configuration.'
case $provider in
    demo) label='Offline demo' ;;
    anthropic) label='Claude API' ;;
    chatgpt) label='ChatGPT plan' ;;
    openai) label='OpenAI API' ;;
    openrouter) label=OpenRouter ;;
    custom) label='Custom OpenAI-compatible server' ;;
    *) die 'Unexpected bridge status.' ;;
esac
if [[ $action == resume || $cli == no ]]; then
    if [[ $selected == live ]]; then selected=anthropic; fi
    [[ $selected == "$provider" ]] || die 'The active provider does not match your selection. Stopping.'
fi
say "InkBot bridge ready: $label."
if [[ $ui == stock && $action != login ]]; then
    say 'Save and close all documents. If XOVI fails to start, setup may attempt one automatic stock UI recovery.'
    confirm 'Start XOVI and restart the tablet UI now?' 'The bridge is ready. Run with --resume later to activate the panel.'
    run activate || die 'Activation not confirmed. Check the tablet before retrying; do not repeatedly restart the UI.'
    ui=active
fi
if [[ $ui == active ]]; then
    say 'Open a notebook and tap the InkBot speech bubble near the upper right. Use Menu → Bottom or Menu → Side to move the panel.'
    say 'Ink → Expand opens the full-screen pad. Done returns to your draft without sending or writing on the page.'
else
    say 'Left the UI in stock mode. Run with --resume to activate the panel.'
fi
say 'After reboot, unlock the tablet and run this script with --resume.'

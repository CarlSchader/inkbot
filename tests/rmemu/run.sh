#!/usr/bin/env bash
# Disposable arm64 Paper Pro. No SSH, host port mappings, or persistent volumes.
set -euo pipefail
umask 077
die() { echo "rmemu: $*" >&2; exit 1; }
usage() { die 'usage: run.sh {start DIR ARCHIVE [--rm-shot | --record] | record DIR | observer DIR TEST_BINARY | stock DIR | smoke DIR [ARGS...] | stop DIR}'; }
(( $# >= 2 )) || usage
cmd=$1
work=$(realpath -e "$2")
shift 2
src=$(cd "$(dirname "$0")" && pwd -P)
[[ $(uname -sm) == 'Linux aarch64' && $EUID != 0 ]] || die 'use rootless Podman on arm64 Linux'
[[ -d $work && -O $work && $(stat -c %a "$work") == 700 && $work != *:* ]] || die 'use a fresh private mktemp -d directory'
state=$work/.inkbot-rmemu
if [[ $cmd == start ]]; then
    [[ ( $# == 1 || ( $# == 2 && ( $2 == --rm-shot || $2 == --record ) ) ) && -f $1 ]] || usage
    mkdir "$work/evidence"
    mkdir "$state"
    printf '%s\n' "$state" > "$state/owner"
    mkdir "$state"/{config,cache,data,run,tmp}
fi
[[ -d $state && ! -L $state && -O $state && -f $state/owner && ! -L $state/owner && $(<"$state/owner") == "$state" ]] || die 'not an InkBot workspace'
for dir in store run config cache data tmp; do
    [[ ! -L $state/$dir ]] || die 'unexpected symlink in Podman workspace'
done

# Use a separate local Podman store and pause process, even on a host which
# already runs containers. Never start an API service or mount the host socket.
unset CONTAINER_HOST CONTAINER_CONNECTION DOCKER_HOST REGISTRY_AUTH_FILE
unset DBUS_SESSION_BUS_ADDRESS DBUS_SYSTEM_BUS_ADDRESS DBUS_STARTER_ADDRESS DBUS_STARTER_BUS_TYPE
export HOME=$state XDG_CONFIG_HOME=$state/config XDG_CACHE_HOME=$state/cache
export XDG_DATA_HOME=$state/data XDG_RUNTIME_DIR=$state/run TMPDIR=$state/tmp

# SSH sessions often cannot create cgroups directly. Let the user manager
# delegate a scope, but give only the host Podman CLI the local bus address.
# An older workspace without a marker always used cgroupfs, even for stop.
bus=/run/user/$UID/bus
marker=$state/cgroup-manager
manager=cgroupfs
if [[ $cmd == start ]]; then
    if [[ -e $bus || -L $bus ]]; then manager=systemd; fi
elif [[ -e $marker || -L $marker ]]; then
    [[ -f $marker && ! -L $marker && -O $marker ]] || die 'unsafe cgroup manager marker'
    manager=$(<"$marker")
fi
podman_env=()
case $manager in
    systemd)
        [[ -S $bus && ! -L $bus && -O $bus && -O ${bus%/*} && $(realpath -e "$bus") == "$bus" ]] ||
            die 'expected an owned local user bus; retry from the same user session'
        podman_env=("DBUS_SESSION_BUS_ADDRESS=unix:path=$bus") ;;
    cgroupfs) ;;
    *) die 'invalid cgroup manager marker' ;;
esac
if [[ $cmd == start ]]; then printf '%s\n' "$manager" > "$marker"; fi
p() {
    env "${podman_env[@]}" podman --root "$state/store" --runroot "$state/run/storage" --storage-driver=vfs \
        --cgroup-manager="$manager" --events-backend=file "$@"
}
info=$(p info --format '{{.Host.Security.Rootless}} {{.Store.GraphRoot}} {{.Store.RunRoot}} {{.Host.CgroupManager}}')
[[ $info == "true $state/store $state/run/storage $manager" ]] || die "expected isolated rootless Podman with cgroup manager $manager"
name=inkbot-rmemu
node=docker.io/library/node@sha256:d113b57989a96e3d0815c7ac54fd3f86d3e65abfb60bba336fd39f9a7db1a31c
ubuntu=docker.io/library/ubuntu@sha256:90aa95dc2dc1c90f4757324b71c82f19bcafc69e46b22ac44fa3aeef7541a563
firmware=localhost/inkbot-ferrari:3.27.1.0
builder=localhost/inkbot-rmemu-builder:local
limited=(--cgroupns=private --security-opt=no-new-privileges --cpus=3 --memory=3g --pids-limit=384 --ulimit core=0:0)

fetch() {
    local url=$1 dst=$state/$2 sha=$3
    curl -q --proto '=https' --proto-redir '=https' -fsSL --max-time "${4:-300}" "$url" -o "$dst.part" || return 1
    printf '%s  %s\n' "$sha" "$dst.part" | sha256sum -c --status || die "checksum mismatch: $2"
    mv "$dst.part" "$dst"
}

prepare() {
    echo 'Fetching pinned rmemu, XOVI and Paper Pro OS 3.27.1.0 for private testing.'
    fetch https://codeload.github.com/aetherino/rmemu/tar.gz/bdab98106472e1aceab31d633b2dbc18607dd586 \
        src.tar.gz ff2b3e98f137aabe80a8e8ad27c109b02d54ddd181ce3e4eec52697f5c11da75
    fetch https://github.com/asivery/rm-xovi-extensions/releases/download/v19-23052026/xovi-aarch64.tar.gz \
        xovi.tar.gz 32d64d1262ddc984e3235c7d0340a398fe6d5b3efa6a979865f5977b32630d27
    fetch https://raw.githubusercontent.com/Jayy001/codexctl/590b11077887b3da11253d3bf8fb85aa42d35281/data/version-ids.json \
        index.json 8dcec656d58c50f90bffeac782af4240c901bc00dc2233e7c0c1fdd21a4b481e
    local swu sha mirror
    read -r swu sha < <(jq -r '.remarkablepp["3.27.1.0"] | @tsv' "$state/index.json")
    if [[ -n ${RMEMU_SWU:-} ]]; then
        [[ -f $RMEMU_SWU && ! -L $RMEMU_SWU ]] || die 'RMEMU_SWU must name a regular file, not a symlink'
        cp -- "$RMEMU_SWU" "$state/firmware.swu"
        printf '%s  %s\n' "$sha" "$state/firmware.swu" | sha256sum -c --status || die 'RMEMU_SWU checksum mismatch'
    else
        while read -r mirror; do
            if fetch "${mirror/REPLACE_ID/$swu}" firmware.swu "$sha" 1200; then break; fi
        done < <(jq -r '.["external-provider-urls"][] | select(contains("REPLACE_ID"))' "$state/index.json")
        [[ -f $state/firmware.swu ]] || die 'no firmware mirror succeeded; supply a verified RMEMU_SWU'
    fi
    mkdir "$state"/{rmemu,payload,build,opt}
    tar -xzf "$state/src.tar.gz" -C "$state/rmemu" --strip-components=1
    cpio -i --quiet --to-stdout "${swu%.swu}.ext4.verity.gz" < "$state/firmware.swu" | gzip -dc > "$state/payload/rootfs.ext4"
    # Only the public upstream compiler stage needs package downloads. Give
    # it just the two source directories, never firmware or test inputs.
    p pull -q "$node" >/dev/null
    p pull -q "$ubuntu" >/dev/null
    p tag "$ubuntu" docker.io/library/ubuntu:24.04
    cp -R "$state/rmemu/"{shim,daemon} "$state/build/"
    p build --jobs=1 --network=pasta --target=build --pull=never --layers=false -t "$builder" \
        -f "$state/rmemu/docker/Dockerfile" "$state/build" > "$state/build.log" 2>&1
    # Check the kernel's effective limits before extraction, not just the
    # requested Podman options. Stdout is the tar stream; use sh builtins.
    # shellcheck disable=SC2016 # Variables belong to the Ubuntu container.
    p run --rm --network=none "${limited[@]}" -v "$state/payload:/fw:ro" "$ubuntu" sh -ec '
        cg=/sys/fs/cgroup
        nnp=
        while read -r key value; do
            if test "$key" = NoNewPrivs:; then nnp=$value; break; fi
        done </proc/self/status
        read -r scope </proc/self/cgroup && test "$scope" = 0::/ &&
        read -r quota period <"$cg/cpu.max" && test "$period" -gt 0 && test "$quota" -eq "$((3 * period))" &&
        read -r mem <"$cg/memory.max" && test "$mem" = 3221225472 &&
        read -r pids <"$cg/pids.max" && test "$pids" = 384 &&
        test "$nnp" = 1 && test -z "${DBUS_SESSION_BUS_ADDRESS+x}${DBUS_SYSTEM_BUS_ADDRESS+x}" || {
            echo "rmemu: expected private cgroup v2 limits, no-new-privileges and no host bus in guest" >&2
            exit 1
        }
        mkdir /out
        debugfs -R "rdump / /out" /fw/rootfs.ext4 >/tmp/debug.log 2>&1
        test -x /out/usr/bin/xochitl
        tar -C /out --numeric-owner -cf - .
    ' | p import --arch=arm64 --os=linux - "$firmware" >/dev/null

    local opt=$state/opt/rmemu f
    mkdir "$opt"
    p create --name extract --network=none "$builder" /bin/true >/dev/null
    for f in rmemud rmemu-shim.so rmemu-pkcs11.so; do p cp "extract:/$f" "$opt/$f"; done
    p rm extract >/dev/null
    cp -R "$state/rmemu/docker/root" "$opt/"
    cp "$src/boot.sh" "$state/xovi.tar.gz" "$opt/"
    cp "$1" "$opt/inkbot.tar.gz"
    if [[ ${2-} == --record ]]; then
        bash "$src/record/seed.sh" "$opt/fixture"
    elif [[ ${2-} == --rm-shot ]]; then
        fetch https://github.com/rmitchellscott/rm-shot/releases/download/v1.2.0/rm-shot-aarch64.so \
            opt/rmemu/rm-shot-aarch64.so 1526fb4a0582c26801afc2861eeafd651286ef0f23bbdb372700dd025f66f786
        # The static Go bridge cannot see a preload shim. Use only a fake
        # model file on a read-only mount, not the host's real devices.
        mkdir -p "$state/fixture/soc0"
        printf 'reMarkable Ferrari\n' > "$state/fixture/soc0/machine"
    fi
    # Reuse the pinned MIT entrypoint. No dropbear; don't retry the optional
    # marker-docking service if the kernel lacks its alarm clock support.
    awk '/^dropbear / {next} /^supervise marker-manager / {sub(/^supervise marker-manager /, "")}
         /^supervise xochitl / {print "exec /bin/sh /opt/rmemu/boot.sh"; exit} {print}' \
         "$state/rmemu/docker/entrypoint.sh" > "$opt/entrypoint.sh"
    chmod -R u+rwX,go+rX "$opt"
}

launch() {
    local -a view=()
    if [[ -f $state/opt/rmemu/rm-shot-aarch64.so ]]; then
        view=(--tmpfs '/run:rw,nosuid,nodev,noexec,size=64m,mode=755' -v "$state/fixture:/sys/devices:ro")
    fi
    # The firmware expects separate partitions. Use private, anonymous
    # Podman volumes, never host /home, /data or an existing named volume.
    p create --name "$name" --network=none --hostname=imx8mm-ferrari "${limited[@]}" \
        --volume /home --volume /data "${view[@]}" \
        --env LD_PRELOAD=/opt/rmemu/rmemu-shim.so --log-driver=k8s-file \
        --log-opt path="$state/emulator.log" --log-opt max-size=8m "$firmware" \
        /bin/sh /opt/rmemu/entrypoint.sh > "$state/cid"
    if [[ $cmd == record ]]; then
        # A failed copy, boot or readiness check must not strand this take.
        # Use the ID returned by our own create, never a name or previous ID.
        record_cid=$(<"$state/cid")
        [[ $record_cid =~ ^[0-9a-f]{64}$ ]] || die 'invalid recording container ID'
        trap 'p rm -fv "$record_cid" >/dev/null' EXIT
    fi
    p cp "$state/opt" "$name:/opt"
    p start "$name" >/dev/null
    echo 'Waiting for XOVI to build its firmware hashtable (~60s)…'
    # shellcheck disable=SC2016 # The bounded loop runs on the emulated tablet.
    p exec "$name" sh -ec '
        for i in $(seq 1 130); do
            if test -L /home/root/xovi/exthome/qt-resource-rebuilder/inkbot.qmd &&
               grep -Fq "Loading file inkbot.qmd" /tmp/inkbot-xochitl.log 2>/dev/null &&
               pidof xochitl >/dev/null; then exit 0; fi
            sleep 1
        done
        exit 1' || die "xochitl or XOVI not ready; check $state/emulator.log privately, then stop the run"
    client -v "$state/rmemu/host:/rmemu/host:ro" "$node" node --input-type=module -e '
        import { Device } from "/rmemu/host/device.mjs";
        const d = new Device();
        await d.waitIdle(1200, 15000, 4500);
        if (!d.connected || !d.frames) throw Error("no rmemu display frames after XOVI startup");
        process.exit(0);'
}

# Node sees only rmemu's loopback namespace, not the host network.
client() {
    p run --rm --network="container:$name" --cap-drop=all "${limited[@]}" "$@"
}
bridge() {
    p exec -i "$name" sh -eu <<'SH'
if [ -s /run/inkbot.pid ]; then
    read -r pid < /run/inkbot.pid
    case "$(readlink /proc/"$pid"/exe)" in
        /home/root/inkbot/inkbot|/tmp/inkbot-observer) kill "$pid" ;;
        *) exit 1 ;;
    esac
    for i in $(seq 1 30); do
        if ! kill -0 "$pid" 2>/dev/null; then break; fi
        sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then exit 1; fi
fi
SH
    if [[ $cmd == observer ]]; then
        p exec "$name" mv /tmp/inkbot-observer.next /tmp/inkbot-observer
    fi
    p exec -d "$name" sh -c 'echo $$ > /run/inkbot.pid; exec "$@"' sh "$@" >/dev/null
    local mode=standard
    if [[ -f $state/opt/rmemu/rm-shot-aarch64.so ]]; then mode=view; fi
    client "$node" node --input-type=module -e '
        import { setTimeout as delay } from "node:timers/promises";
        const get = path => fetch("http://127.0.0.1:47831/" + path, {signal: AbortSignal.timeout(1000)});
        for (let i = 0; i < 12; i++) {
            const h = await get("health").then(r => r.json()).catch(() => null);
            if (h?.ok && h.demo && (h.rmShot === true) === (process.argv[2] === "view")) {
                const test = await get("test/observations");
                if (test.status === (process.argv[1] === "observer" ? 200 : 404)) {
                    console.log("Offline demo ready"); process.exit(0);
                }
            }
            await delay(200);
        }
        throw Error("expected InkBot demo bridge unavailable");' "$cmd" "$mode"
}
isolated() {
    [[ $(p inspect --format '{{.Id}} {{.State.Status}} {{.HostConfig.NetworkMode}}' "$name") == "$(<"$state/cid") running none" ]] || die 'emulator stopped or isolation changed'
}
if [[ $cmd != start && $cmd != stop && $cmd != record ]]; then
    [[ ! -d $state/opt/rmemu/fixture ]] || die 'use a separate workspace for smoke tests'
    isolated
fi
case $cmd in
    start)
        prepare "$@"
        if [[ -d $state/opt/rmemu/fixture ]]; then
            echo 'Recording workspace ready. Each take boots a fresh Paper Pro.'
        else
            launch
            bridge /home/root/inkbot/inkbot -demo
        fi ;;
    record)
        [[ $# == 0 && -d $state/opt/rmemu/fixture ]] || die 'start with --record first'
        exec 9>"$state/record.lock"
        flock -n 9 || die 'recording already in progress'
        if p container exists "$name"; then die 'interrupted take; stop the workspace first'; fi
        digest=$(sha256sum < "$state/opt/rmemu/fixture/"*.pdf)
        # Keep the pinned build, never chat history, ink or first-run UI state.
        # Only this client's private stdin/stdout connect to the recording host.
        launch </dev/null >&2
        isolated
        client -i -v "$state/rmemu/host:/rmemu/host:ro" -v "$src/record:/record:ro" \
            "$node" node /record/device.mjs "${digest%% *}" ;;
    observer)
        [[ $# == 1 && -f $1 ]] || usage
        p cp "$1" "$name:/tmp/inkbot-observer.next"
        bridge env INKBOT_RMEMU=1 /tmp/inkbot-observer '-test.run=^TestRmemuObserver$' -test.timeout=0 ;;
    stock) bridge /home/root/inkbot/inkbot -demo ;;
    smoke)
        [[ -d $work/evidence && ! -L $work/evidence ]] || die 'invalid evidence path'
        cp "$src/smoke.mjs" "$state/smoke.mjs"
        client -v "$state/rmemu/host:/rmemu/host:ro" -v "$state/smoke.mjs:/work/smoke.mjs:ro" \
            -v "$src/record/ink.mjs:/work/record/ink.mjs:ro" \
            -v "$work/evidence:/evidence" "$node" node /work/smoke.mjs /rmemu /evidence "$@" ;;
    stop)
        if [[ -d $state/opt/rmemu/fixture ]]; then
            exec 9>"$state/record.lock"
            flock -n 9 || die 'recording in progress'
        fi
        if p container exists "$name"; then
            [[ $(p inspect --format '{{.Id}}' "$name") == "$(<"$state/cid")" ]] || die 'unexpected container ID'
            p rm -fv "$name"
        fi
        if p container exists extract; then p rm -f extract; fi
        remaining=$(p ps -aq) || die 'could not verify the private container list'
        [[ -z $remaining ]] || die 'another command is still active in the test workspace'
        # VFS layers contain subordinate UIDs; remove only this private store
        # from its own user namespace. Never run a system-wide Podman reset.
        ns=$(p unshare readlink /proc/self/ns/user)
        p unshare rm -rf -- "$state/store"
        if [[ -e $state/run/libpod/tmp/pause.pid ]]; then
            pid=$(<"$state/run/libpod/tmp/pause.pid")
            if [[ $pid =~ ^[0-9]+$ && $(ps -p "$pid" -o comm=) == 'podman pause' &&
                  $(readlink "/proc/$pid/ns/user") == "$ns" ]]; then kill -TERM "$pid"; fi
        fi
        rm -rf -- "$state" ;;
    *) usage ;;
esac

#!/usr/bin/env bash
# Exercise the generated desktop installer under a synthetic PTY. Its PATH
# contains only local utilities and these mocks: never SSH/curl a real host.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
work=$(mktemp -d /tmp/inkbot-host-test.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/inkbot-bundle/ui" "$work/bin" "$work/again"
files=(README.md inkbot-{arm64,armv7} inkbot-pdf-{arm64,armv7} inkbot.sh inkbot.service LICENSE inkbot.qmd
       ui/{ChatOverlay,DocumentAccess,InkPad,KeyButton,PageContext,RmShot,TextKeyboard,Transcript,Updates}.qml)
for name in "${files[@]}"; do printf 'fixture %s\n' "$name" > "$work/inkbot-bundle/$name"; done
release=$work/inkbot-0.20.0.tar.gz
tar -czf "$release" -C "$work" "${files[@]/#/inkbot-bundle/}"
bash installer/build.sh "$release" "$work/inkbot-setup"
bash installer/build.sh "$release" "$work/again/inkbot-setup"
cmp "$work/inkbot-setup" "$work/again/inkbot-setup"
cmp "$work/SHA256SUMS" "$work/again/SHA256SUMS"
if bash installer/build.sh "$work/inkbot-bundle/LICENSE" "$work/again/inkbot-setup" >/dev/null 2>&1; then
    echo 'Accepted a non-archive' >&2; exit 1
fi
for tool in bash cat mkdir mktemp rm; do ln -s "$(command -v "$tool")" "$work/bin/$tool"; done

# Python is only a test dependency. Map two synthetic byte strings to the
# official pins so neither XOVI download is required to test the two branches.
printf '#!%s\n' "$(command -v python3)" > "$work/mock"
cat >> "$work/mock" <<'PY'
import hashlib, os, pathlib, re, sys
P = pathlib.Path
base = P(os.environ['FIXTURE'])
tool, args = P(sys.argv[0]).name, sys.argv[1:]
case = os.environ['CASE']
stage = '/home/root/.inkbot-setup.Fake1234'
invite = 'http://127.0.0.1:47832/connect/' + 'b9'*24
assert not any('b9'*24 in x for x in args)
def event(text):
    with (base/'events').open('a') as f: print(text, file=f)
def digest(data):
    return {b'arm32':'9aa00537ad41e9be0c3151992bfc25106465318cf5bb4c41cf59b3ddd4866377',
            b'aarch64':'32d64d1262ddc984e3235c7d0340a398fe6d5b3efa6a979865f5977b32630d27'}.get(data, hashlib.sha256(data).hexdigest())
def permissions(path): return path.stat().st_mode & 0o777
if tool in ('sha256sum','shasum'):
    if tool=='shasum': assert args == ['-a','256']
    print(digest(sys.stdin.buffer.read()), ' -')
elif tool=='curl':
    assert args[0]=='-q' and args[args.index('--proto')+1]==args[args.index('--proto-redir')+1]=='=https'
    url, dest = args[-1], P(args[args.index('-o')+1])
    if url=='https://github.com/CarlSchader/inkbot/releases/download/v0.20.0/inkbot-0.20.0.tar.gz':
        data=(base/'inkbot-0.20.0.tar.gz').read_bytes(); event('app')
        if case=='bad-app': data+=b'corrupt'
    else:
        arch='arm32' if 'armv7' in os.environ['PROBE'] else 'aarch64'
        assert url == 'https://github.com/asivery/rm-xovi-extensions/releases/download/v19-23052026/xovi-'+arch+'.tar.gz'
        data=arch.encode(); event('xovi')
        if case=='bad-xovi': data+=b'corrupt'
    dest.write_bytes(data)
elif tool=='uname': print('Darwin' if case=='mac' else 'Linux')
elif tool in ('open','xdg-open'):
    path=P(args[0]); assert len(args)==1 and permissions(path)==0o600 and permissions(path.parent)==0o700
    assert invite in path.read_text() and 'malicious' not in path.read_text()
    event(tool)
    with (base/'launch').open('w') as pipe: pipe.write('started')
    if case=='blocking':
        with (base/'release').open() as pipe: assert pipe.read()=='close'
    sys.exit(case=='opener-failed')
else:
    assert tool=='ssh' and args[:2]==['-F','/dev/null']
    assert 'StrictHostKeyChecking=ask' in args and 'ForwardAgent=no' in args and 'GatewayPorts=no' in args
    assert not set(args).intersection({'-R','-D','-g','-A','-X'})
    master=P(args[args.index('-S')+1]); endpoint=os.environ['TARGET']
    if '-M' in args:
        assert args[-1]==endpoint and 'ExitOnForwardFailure=yes' in args and permissions(master.parent)==0o700
        if case.startswith('resume'):
            assert '-L' not in args
        else:
            assert args.count('-L')==1 and args[args.index('-L')+1]=='127.0.0.1:47832:127.0.0.1:47832'
        (base/'socket').write_text(str(master)); event('master')
        sys.exit(case=='busy')
    assert 'BatchMode=yes' in args and 'ProxyCommand=false' in args and str(master)==(base/'socket').read_text()
    if '-O' in args:
        assert args[-2:]==['exit',endpoint]; event('exit')
        if case=='blocking':
            with (base/'release').open('w') as pipe: pipe.write('close')
        sys.exit(0)
    assert args[-2]==endpoint
    cmd=args[-1]
    if cmd.startswith('sh -s -- '):
        helper=sys.stdin.buffer.read()
        assert helper.startswith(b'#!/bin/sh') and b'@ARM64_SHA256@' not in helper
        if cmd=='sh -s -- probe':
            event('probe'); (base/'helper').write_bytes(helper); print(os.environ['PROBE'])
        elif cmd=='sh -s -- stage':
            event('stage'); print(stage+';false' if case=='bad-stage' else stage)
        else:
            assert cmd=='sh -s -- clean '+stage and (base/'helper').read_bytes()==helper
            event('clean'); sys.exit(case=='clean-failed')
    elif cmd.startswith('umask '):
        name=cmd.split("'")[-2]
        assert name in ('inkbot.tar.gz','xovi.tar.gz','tablet.sh')
        assert cmd==f"umask 077; cd '{stage}' && set -C && cat > '{name}' && sha256sum '{name}'"
        data=sys.stdin.buffer.read()
        if name=='tablet.sh': assert data==(base/'helper').read_bytes()
        event(name); print(digest(data) if case!='bad-upload' else 'BAD', ' '+name)
    else:
        assert cmd.startswith('sh '+stage+'/tablet.sh ')
        op=cmd.split(' ',2)[2]
        event(op)
        if op.startswith('install '):
            assert op=='install '+os.environ['PROBE'].split(' ',1)[1]; sys.exit(case=='install-failed')
        elif op=='setup':
            print('https://malicious.example/connect/'+'aa'*24,file=sys.stderr)
            print(invite+'?extra',file=sys.stderr)
            if case!='bad-link': print(invite,file=sys.stderr,flush=True)
            if case not in ('no-open','bad-link'):
                with (base/'launch').open() as pipe: assert pipe.read()=='started'
            if case=='duplicate-mode': print('demo')
            print('live'); sys.exit(case=='wizard-failed')
        elif op=='setup --cli':
            assert '-tt' in args and sys.stdin.isatty() and sys.stdout.isatty() and sys.stderr.isatty()
            print('live')
        elif op=='resume': print('live')
        elif op=='health':
            assert not (master.parent/'connect.html').exists()
            print('openai' if case=='mismatch' else 'anthropic')
        elif op not in ('activate','register'): raise AssertionError(op)
PY
chmod 700 "$work/mock"
for tool in ssh curl uname open xdg-open sha256sum shasum; do ln -s ../mock "$work/bin/$tool"; done

python3 - "$work" <<'PY'
import errno, hashlib, os, pathlib, pty, select, signal, subprocess, sys, time
base=pathlib.Path(sys.argv[1]); cmd=['bash',str(base/'inkbot-setup')]
env={'PATH':str(base/'bin'),'HOME':str(base),'FIXTURE':str(base),'BASH_COMPAT':'3.2'}
os.mkfifo(base/'release'); os.mkfifo(base/'launch')
for line in (base/'SHA256SUMS').read_text().splitlines():
    pin,name=line.split('  '); assert hashlib.sha256((base/name).read_bytes()).hexdigest()==pin
assert subprocess.run(cmd,env=env,capture_output=True).returncode!=0, 'must require a private terminal'
# Derive the enrollment marker independently of installer/build.sh.
for arch in ['armv7','arm64']:
    names=['inkbot-'+arch,'inkbot-pdf-'+arch,'inkbot.sh','inkbot.service','LICENSE','inkbot.qmd']
    names += ['ui/'+part+'.qml' for part in 'ChatOverlay DocumentAccess InkPad KeyButton PageContext RmShot TextKeyboard Transcript Updates'.split()]
    data=''.join(hashlib.sha256((base/'inkbot-bundle'/n).read_bytes()).hexdigest()+'\n' for n in names)
    assert 'current='+hashlib.sha256(data.encode()).hexdigest() in (base/'inkbot-setup').read_text()
current='arm64 0.20.0 ready active'; fresh='arm64 absent absent stock'
def check(case, args=(), probe=current, answers='yes\n'*6, success=True, required=(), absent=()):
    (base/'events').write_text('')
    env.update(CASE=case,PROBE=probe,TARGET='root@tablet.lan' if case=='mac' else 'root@10.11.99.1')
    pid, fd=pty.fork()
    if not pid: os.execvpe('bash',cmd+list(args),env)
    out=b''; end=time.monotonic()+12
    try:
        os.write(fd,answers.encode())
        while True:
            if not select.select([fd],[],[],max(0,end-time.monotonic()))[0]:
                os.killpg(pid,signal.SIGKILL); raise AssertionError('timeout '+case)
            try: data=os.read(fd,4096)
            except OSError as ex:
                if ex.errno==errno.EIO: break
                raise
            if not data: break
            out+=data
    finally:
        os.close(fd); _, status=os.waitpid(pid,0)
    events=(base/'events').read_text().splitlines()
    assert (status==0)==success and b'Traceback' not in out, (case,events,out)
    assert all(x in events for x in required) and all(x not in events for x in absent), (case,events,out)
    assert events.count('master')<=1 and (not events or case=='busy' or events[-1]=='exit'),(case,events)
    assert (b'b9'*24 in out)==(case in ('no-open','opener-failed')), (case,out)
    assert b'malicious' not in out
    if success or case in ('decline-update','decline-install','manual-decline','decline-activation','resume-cancel'):
        assert b'Saved text, Search library and Saved images are on by default' in out
        assert b'one saved page' in out and b'without a preview' in out and b'other documents' in out
        assert 'Sharing → Document access and turn off Saved text'.encode() in out and b'Choices persist across providers' in out
        assert b'Crop image and Attach view each need separate approval' in out
        engine = b'Exa replaces DuckDuckGo for Web search. There is no fallback. Setup does not approve Exa.'
        assert engine in out and b'Web search is on by default' not in out and b'to DuckDuckGo' not in out
        assert b'Saved Web Off stays off' in out and b'old Web On' in out
        assert b'Use Exa or Keep Web off on the tablet, then tap Send again' in out
        assert b'local model' in out and b'send Exa terms from your chat or notes' in out
        assert b'IP address and any date filter' in out and b'Extra model requests may cost more' in out
        web_off = 'Sharing → Web: On → Turn off'.encode()
        assert web_off in out and b'choice applies across providers' in out
        routing = b'On OpenRouter with Web on, requiring tool support can change the route and price. InkBot does not change your selected model ID.'
        assert routing in out
        if b'Type yes to continue:' in out:
            assert out.index(b'Document access') < out.index(engine) < out.index(routing) < out.index(web_off) < out.index(b'Type yes to continue:')
    if success and 'activate' in events:
        assert b'InkBot speech bubble near the upper right' in out and 'Menu → Bottom or Menu → Side'.encode() in out
        assert 'Ink → Expand'.encode() in out and b'Done returns to your draft without sending or writing on the page' in out
    if case in ('new','manual','manual-decline','upgrade','decline-update','decline-install'):
        notice, prompt, _ = out.partition(b'Type yes to continue:')
        assert prompt and b'separate chats on the tablet by default, including in demo' in notice
        assert b'Text, ink, replies, activity times and page references are not encrypted' in notice
        assert b'New chat keeps saved chats' in notice
        assert 'Chats → Settings deletes all chats for this document and provider profile'.encode() in notice
        assert b'Versions before 0.11.0 cannot read chats saved in the new format' in notice
        assert b'Rolling back the app does not restore chat history' in notice
        if case in ('manual','manual-decline'):
            assert 'turn this off in Menu → Updates. Downloads and installs need approval.'.encode() in notice
    if events: assert not pathlib.Path((base/'socket').read_text()).parent.exists(), 'local workspace left behind'
    return events

for host in ['-p','other@tablet','root@-o','root@x;id','root@a..b','root@a\nb','root@a b']:
    assert not check('unsafe',['--host',host],success=False)
for args in (['--host'],['--resume','--login'],['--resume','--cli'],['--wrong']):
    assert not check('invalid',args,success=False)
check('busy',success=False,absent=['probe','stage'])
check('bad-probe',probe=current+'; id',success=False,absent=['stage'])
check('bad-stage',success=False,absent=['tablet.sh','clean'])
check('old-login',['--login'],fresh,success=False,absent=['stage','app'])
check('resume-absent',['--resume'],fresh,success=False,absent=['stage','app'])
check('decline-install',probe=fresh,answers='no\n',success=False,absent=['stage','app'])
check('decline-update',probe='arm64 0.4.0 ready active',answers='no\n',success=False,absent=['stage','app'])
check('resume-cancel',['--resume'],answers='no\n',success=False,absent=['stage','resume','activate'])
for case in ('bad-app','bad-xovi'):
    check(case,probe=fresh,success=False,absent=['stage'])
check('bad-upload',success=False,required=['clean'],absent=['setup'])
check('install-failed',probe=fresh,success=False,required=['clean'],absent=['setup','activate'])
check('bad-link',success=False,required=['clean'],absent=['xdg-open','health'])
for case in ('wizard-failed','duplicate-mode'):
    check(case,success=False,required=['clean'],absent=['health','activate'])
check('mismatch',probe='arm64 0.20.0 ready stock',success=False,required=['health','clean'],absent=['activate'])
check('clean-failed',success=False,required=['clean'])
check('decline-activation',probe='arm64 0.20.0 ready stock',answers='no\n',success=False,required=['clean'],absent=['activate'])
for arch in ('arm64','armv7'):
    events=check('new',probe=fresh.replace('arm64',arch),answers='yes\nyes\n')
    assert events==['master','probe','app','xovi','stage','tablet.sh','inkbot.tar.gz','xovi.tar.gz','install absent absent stock','setup','xdg-open','health','activate','clean','exit'], events
check('upgrade',probe='armv7 0.11.0 ready stock',required=['app','install 0.11.0 ready stock','activate'],absent=['xovi'])
check('upgrade',probe='armv7 0.12.0 ready stock',required=['app','install 0.12.0 ready stock','activate'],absent=['xovi'])
check('upgrade',probe='armv7 0.13.0 ready stock',required=['app','install 0.13.0 ready stock','activate'],absent=['xovi'])
check('upgrade',probe='armv7 0.14.0 ready stock',required=['app','install 0.14.0 ready stock','activate'],absent=['xovi'])
check('upgrade',probe='armv7 0.14.1 ready stock',required=['app','install 0.14.1 ready stock','activate'],absent=['xovi'])
check('upgrade',probe='armv7 0.15.0 ready stock',required=['app','install 0.15.0 ready stock','activate'],absent=['xovi'])
check('upgrade',probe='armv7 0.16.0 ready stock',required=['app','install 0.16.0 ready stock','activate'],absent=['xovi'])
check('upgrade',probe='armv7 0.17.0 ready stock',required=['app','install 0.17.0 ready stock','activate'],absent=['xovi'])
check('upgrade',probe='armv7 0.18.0 ready stock',required=['app','install 0.18.0 ready stock','activate'],absent=['xovi'])
check('upgrade',probe='armv7 0.19.0 ready stock',required=['app','install 0.19.0 ready stock','activate'],absent=['xovi'])
for old in ('0.4.0','0.5.0','0.6.0','0.7.0','0.7.1','0.8.0','0.9.0','0.10.0','0.11.0','0.12.0','0.13.0','0.14.0','0.14.1','0.15.0','0.16.0','0.17.0','0.18.0','0.19.0'):
    before='arm64 '+old+' ready active'
    check('upgrade',probe=before,required=['app','install '+old+' ready active','activate'],absent=['xovi'])
    check('old-login',['--login'],before,success=False,absent=['stage','app'])
    check('resume-old',['--resume'],before,success=False,absent=['stage','app'])
for unknown in ('0.7.2','0.8.1','0.09.0','0.9.1','0.010.0','0.10.1','0.011.0','0.11.1','0.012.0','0.12.1','0.013.0','0.13.1','0.014.0','0.014.1','0.14.2','0.015.0','0.15.1','0.016.0','0.16.1','0.017.0','0.17.1','0.018.0','0.18.1','0.019.0','0.19.1','0.020.0','0.20.1','0.21.0'):
    check('unknown',probe='arm64 '+unknown+' ready active',success=False,absent=['stage','app'])
manual='arm64 manual ready active'
check('manual',probe=manual,required=['register','setup','health'],absent=['app','xovi','activate'])
check('manual-decline',probe=manual,answers='no\n',success=False,absent=['stage','register','app'])
check('resume-manual',['--resume'],manual,success=False,absent=['stage','register','resume'])
check('already',required=['setup','health'],absent=['app','xovi','activate'])
check('resume',['--resume'],probe='armv7 0.20.0 ready stock',required=['resume','activate'],absent=['setup','app','xovi'])
check('cli',['--cli'],required=['setup --cli','health'],absent=['xdg-open','app','activate'])
check('no-open',['--no-open','--login'],probe='arm64 0.20.0 ready stock',required=['setup'],absent=['xdg-open','app','activate'])
check('opener-failed',required=['xdg-open','health'])
check('blocking',required=['xdg-open','health','exit'])
(base/'bin/sha256sum').unlink()
check('mac',['--host','root@tablet.lan','--login'],required=['open','health'],absent=['activate','app'])
print('Standalone host setup checks passed (synthetic PTY, no network).')
PY

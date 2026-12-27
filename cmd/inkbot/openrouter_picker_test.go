package main

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"
)

func TestOpenRouterFiltering(t *testing.T) {
	models := []openRouterModel{
		{ID: "other/orbit", Name: "Luminous rain", Vendor: "other"},
		{ID: "vendor/cloud-2:free", Name: "Cloud 二", Vendor: "vendor"},
	}
	for query, want := range map[string]string{"VENDOR": models[1].ID, "cLd2f": models[1].ID, "cloud 二": models[1].ID, "lMnsR": models[0].ID, "other/orbit": models[0].ID} {
		rows := filterOpenRouterModels(models, query)
		if len(rows) != 1 || rows[0].ID != want {
			t.Errorf("bad match for %q", query)
		}
	}
	if len(filterOpenRouterModels(models, "no-such-result")) != 0 || len(filterOpenRouterModels(models, "")) != 2 {
		t.Fatal("filter did not clear or handle no matches")
	}
	for _, tc := range []struct {
		keys, model string
		cancel      bool
	}{
		{"\n", "", false}, {"\x1b[B\n", models[0].ID, false}, {"\x1b[B\x1b[B\x1b[A\n", models[0].ID, false},
		{"cLD\x1bOB\r", models[1].ID, false}, {"clouX\x7fd\x1b[B\n", models[1].ID, false},
		{"nothing\x15orbit\x1b[B\n", models[0].ID, false}, {"unknown\x1b[B\n", "", false},
		{"\x1b[B\t", "", false}, {"\x1b[Bother\n", "", false}, // editing clears selection
		{"", "", true}, {"\x1b", "", true}, {"\x03", "", true}, {"\x1a", "", true},
	} {
		got, err := browseOpenRouter(bufio.NewReader(strings.NewReader(tc.keys)), io.Discard, models, 20, 40, nil)
		if got != tc.model || errors.Is(err, errProfileCancel) != tc.cancel {
			t.Fatalf("unexpected selection for %q", tc.keys)
		}
	}
	base := "vendor/" + strings.Repeat("same-", 15)
	models = []openRouterModel{{ID: base + "v1:free"}, {ID: base + "v2:nitro"}}
	var out bytes.Buffer
	if err := drawRouterMenu(&out, models, 1, "", 13, 40); err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(out.String(), "\n")
	if len(lines) > 13 || !strings.Contains(strings.Join(strings.Fields(out.String()), ""), models[1].ID) {
		t.Fatal("selected long model ID was truncated or scrolled away")
	}
}

func TestOpenRouterCLIConfirmationAndReuse(t *testing.T) {
	profileHome(t)
	login := func() error { t.Fatal("unexpected sign-in"); return nil }
	selected := "vendor/model:free"
	p := cliInput(t, "4", "yes", "!private-fixture", "yes")
	p.pickRouter = func() (string, error) { return selected, nil }
	prompt := p.ask
	var beforeKey, confirmed bool
	p.ask = func(label string, hidden bool) (string, error) {
		if strings.Contains(label, "Allow document tools") {
			beforeKey = strings.Contains(label, selected)
		}
		if strings.Contains(label, "Save this profile") {
			confirmed = strings.Contains(label, selected)
		}
		return prompt(label, hidden)
	}
	if mode, err := chooseSetupMode(p, login); err != nil || mode != "openrouter" || !beforeKey || !confirmed {
		t.Fatal("missing selected ID before key or at confirmation")
	}
	for _, answers := range [][]string{{"4", "1"}, {"6"}, {"3", "test", "n", "!private-fixture", "y"}} {
		other := cliInput(t, answers...)
		other.pickRouter = func() (string, error) { t.Fatal("unexpected catalog request"); return "", nil }
		if _, err := chooseSetupMode(other, login); err != nil {
			t.Fatal(err)
		}
	}
	p = cliInput(t, "4", "2")
	p.pickRouter = func() (string, error) { return "", errProfileCancel }
	if mode, err := chooseSetupMode(p, login); mode != "" || !errors.Is(err, errProfileCancel) {
		t.Fatal("cancellation activated a profile")
	}
	if old, err := loadProviderProfile("openrouter"); err != nil || old.Model != selected {
		t.Fatal("replacement cancellation lost saved choice")
	}
}

// Optional on Linux/macOS with Python 3: INKBOT_TEST_PICKER_PTY=1 go test
// -run '^TestOpenRouterPickerPTY$' -count=1 ./cmd/inkbot. No network needed.
func TestOpenRouterPickerPTY(t *testing.T) {
	switch test := os.Getenv("INKBOT_TEST_PICKER_PTY"); test {
	case "":
		t.Skip("set INKBOT_TEST_PICKER_PTY=1 for the native PTY check")
	case "child", "offline":
		p, err := newProfilePrompt(func(ctx context.Context) ([]openRouterModel, error) {
			if test == "offline" {
				return nil, errOpenRouterCatalog
			}
			return parseOpenRouterCatalog(ctx, []byte(routerFixture))
		})
		if err != nil {
			os.Exit(2)
		}
		mode, err := chooseSetupMode(p, func() error { return errProfileCancel })
		if err != nil {
			os.Exit(3)
		}
		os.Stdout.WriteString(mode + "\n")
		os.Exit(0)
	case "1":
	default:
		t.Fatal("unknown PTY test mode")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 40*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "python3", "-I", "-c", routerPTYTest, os.Args[0], t.TempDir())
	cmd.Env = []string{"PATH=" + os.Getenv("PATH"), "HOME=" + t.TempDir()}
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("PTY test: %v: %s", err, out)
	}
}

const routerPTYTest = `
import fcntl, json, os, pathlib, secrets, select, signal, struct, subprocess, sys, termios, time
key = secrets.token_hex(24).encode()
for case in ['choose', 'manual', 'offline', 'small', 'decline', 'esc', 'ctrl-c', 'interrupt', 'suspend', 'disconnect']:
    home = pathlib.Path(sys.argv[2]) / case
    home.mkdir(mode=0o700)
    env = {'HOME':str(home), 'PATH':os.environ['PATH'], 'TERM':'xterm',
           'INKBOT_TEST_PICKER_PTY':'offline' if case == 'offline' else 'child'}
    master, slave = os.openpty()
    fcntl.ioctl(slave,termios.TIOCSWINSZ,struct.pack('HHHH', 6 if case=='small' else 18,40,0,0))
    state = termios.tcgetattr(slave)
    cmd = [sys.argv[1], '-test.run=^TestOpenRouterPickerPTY$']
    p = subprocess.Popen(cmd, stdin=slave, stderr=slave, stdout=subprocess.PIPE, env=env)
    text = bytearray()
    def until(label):
        end = time.monotonic()+4
        while label not in text:
            left = end-time.monotonic()
            assert left > 0 and select.select([master],[],[],left)[0], case
            text.extend(os.read(master,4096))
    def send(data): os.write(master,data)
    wanted = b'openrouter/auto'
    try:
        until(b'Choose 1'); send(b'4\n')
        if case not in ('offline','small'):
            until(b'Enter a model ID manually')
            assert not termios.tcgetattr(slave)[3] & (termios.ECHO|termios.ICANON)
        if case in ('choose','decline'):
            send(b'vnrmt'); until(b'Filter (1): vnrmt')
            send(b'\x1b[B'); until(b'> vendor/mist:free'); send(b'\r')
            wanted = b'vendor/mist:free'
            until(b'Selected OpenRouter model: '+wanted)
        elif case in ('manual','offline','small'):
            if case == 'manual':
                send(b'nothing'); until(b'No matches'); send(b'\t')
            until(b'Model ID: '); send(wanted+b'\n')
        elif case == 'esc': send(b'\x1b')
        elif case == 'ctrl-c': send(b'\x03')
        elif case == 'interrupt': p.send_signal(signal.SIGINT)
        elif case == 'suspend': p.send_signal(signal.SIGTSTP)
        elif case == 'disconnect': os.close(master); master = None
        if case in ('choose','manual','offline','small','decline'):
            until(b'Allow document tools'); assert termios.tcgetattr(slave) == state
            send(b'y\n'); until(b'API key (hidden):')
            assert not termios.tcgetattr(slave)[3] & termios.ECHO
            send(key+b'\n'); until(b'Save this profile')
            assert b'OpenRouter model: '+wanted in text
            send(b'n\n' if case == 'decline' else b'y\n')
        result, _ = p.communicate(timeout=4)
        if master is not None:
            assert termios.tcgetattr(slave) == state, case
            while select.select([master],[],[],0)[0]: text.extend(os.read(master,4096))
        assert key not in text and key not in result and b'CONTROL' not in text
        profile = home / '.config/inkbot-providers/openrouter.json'
        if case in ('choose','manual','offline','small'):
            assert p.returncode == 0 and result == b'openrouter\n', case
            assert json.loads(profile.read_bytes())['model'].encode() == wanted
        else:
            assert p.returncode and not result and not profile.exists(), case
    finally:
        if p.poll() is None: p.kill(); p.wait()
        os.close(slave)
        if master is not None: os.close(master)
`

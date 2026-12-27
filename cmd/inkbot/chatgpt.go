package main

// Sign in with ChatGPT for local open-source apps. These are public OpenAI
// endpoints; never borrow credentials from another client or use an API key.
// https://developers.openai.com/siwc/token-sharing-open-source/

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

const (
	issuer       = "https://auth.openai.com"
	authorizeURL = issuer + "/api/accounts/authorize"
	tokenURL     = issuer + "/api/accounts/oauth/token"
	resourceURL  = "https://api.openai.com/v1"
	planScope    = "chatgpt.tokens.use.direct"
	planScopes   = "openid profile email offline_access resource.invoke " + planScope
	usageURL     = "https://chatgpt.com/settings/usage"
)

var (
	errLogin       = errors.New("Sign in to InkBot with ChatGPT again.")
	errConsent     = errors.New("ChatGPT plan usage was not granted. Sign in again and allow plan usage.")
	errStorage     = errors.New("Cannot use InkBot’s private ChatGPT settings. Check ownership, permissions and free space.")
	errAuthBusy    = errors.New("ChatGPT settings are busy. Try again shortly.")
	errAuthNetwork = errors.New("Cannot reach OpenAI. Check Wi-Fi, time and trusted certificates.")
)

func randomHex(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic("secure randomness unavailable")
	}
	return hex.EncodeToString(b)
}

func newHostID() string {
	b := make([]byte, 16)
	if _, err := rand.Read(b); err != nil {
		panic("secure randomness unavailable")
	}
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	return fmt.Sprintf("urn:uuid:%x-%x-%x-%x-%x", b[:4], b[4:6], b[6:8], b[8:10], b[10:])
}

func openAIHTTP() *http.Client {
	return &http.Client{Timeout: 90 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	}}
}

type planTokens struct {
	Access   string `json:"access_token"`
	Refresh  string `json:"refresh_token"`
	ID       string `json:"id_token"`
	Scope    string `json:"scope"`
	Expires  int64  `json:"expires_at"`
	Earliest int64  `json:"earliest_refresh_at,omitempty"`
}

type registration struct {
	ClientID string `json:"client_id"`
	Subject  string `json:"subject,omitempty"`
	Email    string `json:"email,omitempty"`
}

// Saved registrations can be used again after logout. Only one of them has
// a live grant on this installation. It is never mixed with another client ID.
type planConfig struct {
	HostID     string         `json:"ext_agent_host_id"`
	Accounts   []registration `json:"accounts,omitempty"`
	Active     string         `json:"active,omitempty"`
	Generation string         `json:"generation,omitempty"`
	Model      string         `json:"model,omitempty"`
	Tokens     *planTokens    `json:"tokens,omitempty"`
}

func (c *planConfig) account(id string) *registration {
	for i := range c.Accounts {
		if id == c.Accounts[i].ClientID {
			return &c.Accounts[i]
		}
	}
	return nil
}

func (c *planConfig) signedIn() bool {
	a := c.account(c.Active)
	return a != nil && a.Subject != "" && c.Generation != "" && c.Model != "" && c.Tokens != nil &&
		c.Tokens.Access != "" && c.Tokens.Refresh != "" && hasPlan(c.Tokens.Scope)
}

func (c *planConfig) signOut() {
	c.Active, c.Generation, c.Model, c.Tokens = "", "", "", nil
}

type planStore struct {
	planConfig
	dir *os.File
}

func configDir() (string, error) {
	home, err := os.UserHomeDir()
	if err != nil || !filepath.IsAbs(home) {
		return "", errStorage
	}
	return filepath.Join(home, ".config", "inkbot-chatgpt"), nil
}

// Lock the directory rather than the file: the file is atomically replaced
// on every update, including refresh-token rotation. Never wait on login.
func openPlanStore(path string, create bool) (*planStore, error) {
	// Keep the tablet's .config parent local too, matching the installer.
	if info, err := os.Lstat(filepath.Dir(path)); err == nil && !info.IsDir() {
		return nil, errStorage
	}
	if create {
		if err := os.MkdirAll(path, 0700); err != nil {
			return nil, errStorage
		}
	}
	dir, err := os.OpenFile(path, os.O_RDONLY|syscall.O_DIRECTORY|syscall.O_NOFOLLOW, 0)
	if err != nil {
		if !create && os.IsNotExist(err) {
			return nil, errLogin
		}
		return nil, errStorage
	}
	s := &planStore{dir: dir}
	ok := false
	defer func() {
		if !ok {
			dir.Close()
		}
	}()
	if info, e := dir.Stat(); e != nil || info.Mode().Perm() != 0700 || info.Sys().(*syscall.Stat_t).Uid != uint32(os.Geteuid()) {
		return nil, errStorage
	}
	if err := syscall.Flock(int(dir.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		return nil, errAuthBusy
	}
	f, err := os.OpenFile(filepath.Join(path, "config.json"), os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if os.IsNotExist(err) {
		if !create {
			return nil, errLogin
		}
		s.HostID = newHostID()
		if err := s.save(); err != nil {
			return nil, err
		}
	} else {
		if err != nil {
			return nil, errStorage
		}
		defer f.Close()
		st, err := f.Stat()
		if err != nil || !st.Mode().IsRegular() || st.Mode().Perm() != 0600 || st.Size() > 512<<10 {
			return nil, errStorage
		}
		stat := st.Sys().(*syscall.Stat_t)
		if stat.Uid != uint32(os.Geteuid()) || stat.Nlink != 1 {
			return nil, errStorage
		}
		data, err := io.ReadAll(io.LimitReader(f, (512<<10)+1))
		if err != nil || len(data) > 512<<10 || json.Unmarshal(data, &s.planConfig) != nil || !strings.HasPrefix(s.HostID, "urn:uuid:") {
			return nil, errStorage
		}
	}
	ok = true
	return s, nil
}

func (s *planStore) save() error {
	data, err := json.Marshal(s.planConfig)
	if err != nil || len(data) > 512<<10 {
		return errStorage
	}
	f, err := os.CreateTemp(s.dir.Name(), ".pending-*")
	if err != nil {
		return errStorage
	}
	defer os.Remove(f.Name())
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	if closeErr := f.Close(); err != nil || closeErr != nil {
		return errStorage
	}
	if err = os.Rename(f.Name(), filepath.Join(s.dir.Name(), "config.json")); err != nil {
		return errStorage
	}
	// The rename is also made durable on the tablet's local filesystem.
	if err := s.dir.Sync(); err != nil && !errors.Is(err, syscall.EINVAL) {
		return errStorage
	}
	return nil
}

func hasPlan(scope string) bool {
	for _, word := range strings.Fields(scope) {
		if word == planScope {
			return true
		}
	}
	return false
}

// Only fixed, application-supplied endpoints. Do not log remote bodies or
// request errors: these can contain codes, account details or credentials.
func openAIJSON(ctx context.Context, client *http.Client, endpoint, bearer string, form url.Values, dst any) (int, error) {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	var req *http.Request
	var err error
	if form == nil {
		req, err = http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	} else {
		req, err = http.NewRequestWithContext(ctx, http.MethodPost, endpoint, strings.NewReader(form.Encode()))
	}
	if err != nil {
		return 0, errAuthNetwork
	}
	if form != nil {
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	}
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	}
	req.Header.Set("Accept", "application/json")
	resp, err := client.Do(req)
	if err != nil {
		return 0, errAuthNetwork
	}
	defer resp.Body.Close()
	if dst == nil {
		return resp.StatusCode, nil
	}
	const limit = 2 << 20
	body, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	if err != nil || len(body) > limit || json.Unmarshal(body, dst) != nil {
		return resp.StatusCode, errors.New("OpenAI did not return a valid response. Try again later.")
	}
	return resp.StatusCode, nil
}

func exchange(ctx context.Context, client *http.Client, form url.Values, old *planTokens) (*planTokens, error) {
	var reply struct {
		Access   string          `json:"access_token"`
		Refresh  string          `json:"refresh_token"`
		ID       string          `json:"id_token"`
		Type     string          `json:"token_type"`
		Expires  int64           `json:"expires_in"`
		Earliest json.RawMessage `json:"earliest_refresh_at"`
		Scope    string          `json:"scope"`
		Error    json.RawMessage `json:"error"`
	}
	form.Set("resource", resourceURL)
	status, err := openAIJSON(ctx, client, tokenURL, "", form, &reply)
	if err != nil {
		return nil, err
	}
	if status != 200 {
		var code string
		if json.Unmarshal(reply.Error, &code) != nil {
			var e struct {
				Code string `json:"code"`
			}
			_ = json.Unmarshal(reply.Error, &e)
			code = e.Code
		}
		switch code {
		case "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused", "invalid_client":
			return nil, errLogin
		}
		return nil, errors.New("ChatGPT authorization failed. Check your account and retry.")
	}
	if !strings.EqualFold(reply.Type, "Bearer") || reply.Access == "" || reply.Refresh == "" || reply.Expires <= 0 || reply.Expires > 86400 {
		return nil, errLogin
	}
	if old != nil {
		// RFC 6749 permits omission when the previously granted scope is unchanged.
		if reply.Scope == "" {
			reply.Scope = old.Scope
		}
		// Keep only the identity verified during interactive sign-in. A
		// refresh cannot select or modify the registered account.
		reply.ID = old.ID
	}
	if !hasPlan(reply.Scope) {
		return nil, errConsent
	}
	var earliest int64
	if json.Unmarshal(reply.Earliest, &earliest) != nil {
		var t time.Time
		if json.Unmarshal(reply.Earliest, &t) == nil {
			earliest = t.Unix()
		}
	}
	return &planTokens{
		Access: reply.Access, Refresh: reply.Refresh, Scope: reply.Scope, ID: reply.ID,
		Expires: time.Now().Unix() + reply.Expires, Earliest: earliest,
	}, nil
}

type chatGPTClient struct {
	client     *http.Client
	path       string
	generation string
}

func newChatGPTClient(path string) (*chatGPTClient, error) {
	s, err := openPlanStore(path, false)
	if err != nil {
		return nil, err
	}
	defer s.dir.Close()
	if !s.signedIn() {
		return nil, errLogin
	}
	return &chatGPTClient{client: openAIHTTP(), path: path, generation: s.Generation}, nil
}

func (c *chatGPTClient) credentials(ctx context.Context) (string, string, error) {
	s, err := openPlanStore(c.path, false)
	if err != nil {
		return "", "", err
	}
	defer s.dir.Close()
	if !s.signedIn() || s.Generation != c.generation {
		return "", "", errLogin
	}
	now := time.Now().Unix()
	if s.Tokens.Expires <= now+90 && now >= s.Tokens.Earliest {
		// Finish saving a rotated grant even if the tablet dismisses the
		// request; the token endpoint still has its own bounded timeout.
		tokens, err := exchange(context.WithoutCancel(ctx), c.client, url.Values{
			"grant_type": {"refresh_token"}, "client_id": {s.Active}, "refresh_token": {s.Tokens.Refresh},
		}, s.Tokens)
		if err != nil {
			if errors.Is(err, errLogin) || errors.Is(err, errConsent) {
				s.signOut()
				if saveErr := s.save(); saveErr != nil {
					return "", "", saveErr
				}
			}
			return "", "", err
		}
		s.Tokens = tokens
		if err := s.save(); err != nil {
			return "", "", err
		}
	}
	if s.Tokens.Expires <= now {
		return "", "", errLogin
	}
	return s.Tokens.Access, s.Model, nil
}

func (c *chatGPTClient) reply(ctx context.Context, messages []apiMessage) (string, *problem) {
	ctx, cancel := context.WithTimeout(ctx, 95*time.Second)
	defer cancel()
	token, model, err := c.credentials(ctx)
	if err != nil {
		return "", &problem{http.StatusServiceUnavailable, err.Error()}
	}
	return chatGPTReply(ctx, c.client, token, model, messages)
}

func logoutPlan(ctx context.Context, path string, client *http.Client) error {
	s, err := openPlanStore(path, false)
	if errors.Is(err, errLogin) {
		return nil
	}
	if err != nil {
		return err
	}
	defer s.dir.Close()
	if s.Tokens == nil {
		return nil
	}
	confirmed := false
	for i := 0; i < 2; i++ {
		status, err := openAIJSON(ctx, client, issuer+"/api/accounts/oauth/revoke", "", url.Values{
			"client_id": {s.Active}, "token_type_hint": {"refresh_token"}, "token": {s.Tokens.Refresh},
		}, nil)
		if err == nil && status == 200 {
			confirmed = true
			break
		}
		if err == nil && status < 500 || ctx.Err() != nil {
			break
		}
		time.Sleep(500 * time.Millisecond)
	}
	s.signOut()
	if err := s.save(); err != nil {
		return err
	}
	if !confirmed {
		return errors.New("Signed out locally; revocation not confirmed. Disconnect InkBot in ChatGPT settings.")
	}
	return nil
}

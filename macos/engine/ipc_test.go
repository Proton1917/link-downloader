package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

type object = map[string]any

type engine struct {
	t       *testing.T
	cmd     *exec.Cmd
	input   *json.Encoder
	output  *json.Decoder
	id      int
	methods map[string]string
	events  map[string]any
}

func check(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func read(t *testing.T, path string) []byte {
	t.Helper()
	data, err := os.ReadFile(path)
	check(t, err)
	return data
}

func (e *engine) start(dir string) object {
	t := e.t
	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Second)
	cmd := exec.CommandContext(ctx, os.Getenv("PAN_BINARY"), "-data", dir, "-download", filepath.Join(dir, "downloads"))
	cmd.Stderr = os.Stderr
	input, err := cmd.StdinPipe()
	check(t, err)
	output, err := cmd.StdoutPipe()
	check(t, err)
	check(t, cmd.Start())
	t.Cleanup(func() {
		cancel()
		if cmd.ProcessState == nil {
			cmd.Wait()
		}
	})
	e.cmd, e.input, e.output = cmd, json.NewEncoder(input), json.NewDecoder(output)
	for {
		msg := e.receive()
		if msg["event"] == "ready" {
			return msg["data"].(object)
		}
	}
}

func (e *engine) receive() object {
	var msg object
	check(e.t, e.output.Decode(&msg))
	if event, ok := msg["event"].(string); ok {
		if event == "fatal" {
			e.t.Fatal(msg)
		}
		e.events[event] = msg["data"]
	}
	return msg
}

func (e *engine) request(method string, params object, code, reason string) any {
	e.t.Helper()
	e.id++
	check(e.t, e.input.Encode(object{"id": e.id, "method": method, "params": params}))
	for {
		msg := e.receive()
		if msg["event"] != nil {
			continue
		}
		if msg["id"] != float64(e.id) {
			e.t.Fatalf("%s 回复编号错误 %v", method, msg)
		}
		value, exists := msg["result"]
		if !exists || (code == "" && (msg["code"] != nil || msg["error"] != nil)) ||
			(code != "" && (value != nil || msg["code"] != code || !strings.Contains(msg["error"].(string), reason))) {
			e.t.Fatalf("%s 预期错误码 %q，收到 %v", method, code, msg)
		}
		if _, seen := e.methods[method]; !seen || code == "" {
			e.methods[method] = code
		}
		return value
	}
}

func (e *engine) call(method string, params object) any {
	e.t.Helper()
	return e.request(method, params, "", "")
}

func (e *engine) stop() {
	if e.call("shutdown", nil) != true {
		e.t.Fatal("引擎退出响应异常")
	}
	check(e.t, e.cmd.Wait())
}

func (e *engine) waitTask(id, status string) object {
	e.t.Helper()
	var last object
	for deadline := time.Now().Add(8 * time.Second); time.Now().Before(deadline); {
		for _, value := range e.call("listTasks", nil).([]any) {
			task := value.(object)
			if task["id"] == id {
				last = task
				if task["status"] == status {
					return task
				}
			}
		}
		time.Sleep(30 * time.Millisecond)
	}
	e.t.Fatalf("等待任务 %s 达到 %s 超时，最后状态 %v", id, status, last)
	return nil
}

func (e *engine) accounts() {
	t := e.t
	var providers []string
	for _, row := range e.call("accounts", nil).([]any) {
		account := row.(object)
		if account["loggedIn"] != false {
			t.Fatal("隔离目录中出现登录会话")
		}
		providers = append(providers, account["provider"].(string))
	}
	if strings.Join(providers, ",") != "pan123,baidu,quark,mega,pikpak" {
		t.Fatal(providers)
	}
	quark := object{"provider": "quark"}
	e.request("startQR", object{"provider": "mega"}, "other", "暂不支持登录")
	if e.call("pollQR", quark).(object)["state"] != "expired" {
		t.Fatal("空二维码应已过期")
	}
	e.request("loginToken", quark, "other", "cookie")
	e.request("refreshAccount", quark, "other", "还没有登录")
	e.call("logout", quark)
	if len(e.call("pendingCaptchas", nil).([]any)) != 0 {
		t.Fatal("隔离目录中出现验证码请求")
	}
	e.request("submitCaptcha", nil, "other", "验证码")
	e.request("cancelCaptcha", nil, "other", "已失效")
	e.request("refreshCaptcha", nil, "other", "已失效")

	status := e.call("tgStatus", nil).(object)
	if status["hasApi"] != false || status["loggedIn"] != false {
		t.Fatal("离线检查要求使用公开版构建和空白账号目录")
	}
	e.call("tgConfig", object{"proxy": ""})
	if !reflect.DeepEqual(e.call("tgSetApi", object{"apiId": 0}), status) {
		t.Fatal("Telegram 恢复默认设置后状态异常")
	}
	links := e.call("tgDetect", object{"text": "tg://saved"}).([]any)
	if len(links) != 1 || links[0].(object)["saved"] != true {
		t.Fatal(links)
	}
	e.request("tgLoginQR", nil, "api_required", "API ID")
	e.request("tgSendCode", object{"phone": ""}, "other", "手机号")
	e.call("tgCancelLogin", nil)
	if e.call("tgLoginState", nil).(object)["stage"] != "error" {
		t.Fatal("关闭登录窗口后仍有登录会话")
	}
	for _, method := range []string{"tgResendCode", "tgSignIn", "tgPassword"} {
		e.request(method, nil, "other", "登录已经结束")
	}
	e.call("tgLogout", nil)
	e.request("tgDialogs", nil, "login_required", "登录")
	e.request("tgOpen", object{"url": links[0].(object)["url"]}, "login_required", "登录")
	e.call("tgClose", nil)
	for _, method := range []string{"tgScan", "tgThumbs", "tgDownload"} {
		e.request(method, nil, "session_expired", "过期")
	}
}

func (e *engine) share() {
	t := e.t
	path := filepath.Join(t.TempDir(), "sintel.torrent")
	check(t, os.WriteFile(path, read(t, os.Getenv("LOCAL_TORRENT")), 0600))
	links := e.call("detect", object{"text": path}).(object)["shares"].([]any)
	if len(links) != 1 || links[0].(object)["provider"] != "torrent" {
		t.Fatal(links)
	}
	opened := e.call("openShare", object{"link": links[0]}).(object)
	sid := opened["sessionId"].(string)
	session := object{"sessionId": sid}
	entries := e.call("listDir", session).([]any)
	tree := e.call("listTree", object{"sessionId": sid, "ids": []string{""}}).(object)
	if sid == "" || opened["title"] != "Sintel" || len(entries) == 0 ||
		!reflect.DeepEqual(entries, opened["entries"]) || !reflect.DeepEqual(entries, tree["dirs"].(object)[""]) {
		t.Fatal(opened, tree)
	}
	if e.call("downloadNote", session) != "" || e.call("stageNote", session).(object)["warn"] != false {
		t.Fatal("本地种子应可直接选择文件")
	}
	// 目标是普通文件，队列会在创建目录时失败，进入 BT 传输之前即可验证重试和移除。
	added := e.call("addShareTasks", object{"sessionId": sid, "entries": entries[:1], "saveDir": path}).(object)
	task := added["added"].([]any)[0].(object)
	id := task["id"].(string)
	if task["provider"] != "torrent" || task["size"] != entries[0].(object)["size"] {
		t.Fatal(added)
	}
	for i := 0; i < 2; i++ {
		failed := e.waitTask(id, "failed")
		if failed["code"] != "file" || !strings.Contains(failed["error"].(string), "下载目录") {
			t.Fatal(failed)
		}
		if i == 0 && e.call("retryFailed", nil) != float64(1) {
			t.Fatal("队列应重试唯一的失败任务")
		}
	}
	e.call("removeMany", object{"ids": []string{id}, "deleteFile": false})
	e.call("closeShare", session)
	e.request("listDir", session, "session_expired", "过期")
}

func (e *engine) cancelOpen() {
	t := e.t
	// 等到引擎已连上本地监听端口再取消，避开请求注册前的竞态。
	listener, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	check(t, err)
	defer listener.Close()
	url := "http://" + listener.Addr().String() + "/sintel.torrent"
	link := e.call("detect", object{"text": url}).(object)["shares"].([]any)[0]
	e.id++
	check(t, e.input.Encode(object{"id": e.id, "method": "openShare", "params": object{"link": link}}))
	check(t, listener.SetDeadline(time.Now().Add(5*time.Second)))
	conn, err := listener.Accept()
	check(t, err)
	defer conn.Close()
	check(t, e.input.Encode(object{"method": "cancel", "id": 0, "params": object{"request": e.id}}))
	for {
		msg := e.receive()
		if msg["event"] == nil {
			if msg["id"] != float64(e.id) || msg["code"] != "cancelled" {
				t.Fatal(msg)
			}
			break
		}
	}
	e.call("cancel", object{"request": e.id})
}

func (e *engine) download(dir string) {
	t := e.t
	binary := os.Getenv("PAN_BINARY")
	var resumeAt atomic.Int64
	var resumed atomic.Bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if offset := resumeAt.Load(); offset > 0 && strings.HasPrefix(r.Header.Get("Range"), fmt.Sprintf("bytes=%d-", offset)) {
			resumed.Store(true)
		}
		http.ServeFile(w, r, binary)
	}))
	defer server.Close()

	settings := e.call("getSettings", nil).(object)
	settings["connsPerTask"], settings["speedLimitKB"] = float64(1), float64(1024)
	if !reflect.DeepEqual(settings, e.call("saveSettings", object{"settings": settings})) {
		t.Fatal("下载设置保存结果异常")
	}
	target := filepath.Join(dir, "指定目录")
	urls := []string{server.URL + "/pan-engine", "file://" + binary}
	result := e.call("addDirect", object{"ids": urls, "saveDir": target}).(object)
	added := result["added"].([]any)
	if len(added) != 1 || len(result["errors"].([]any)) != 1 {
		t.Fatal(result)
	}
	id := added[0].(object)["id"].(string)
	for {
		msg := e.receive()
		if msg["event"] == "progress" {
			items := msg["data"].(object)["items"].([]any)
			if len(items) == 1 && items[0].(object)["id"] == id && items[0].(object)["downloaded"].(float64) > 0 {
				break
			}
		}
	}
	single, batch := object{"id": id}, object{"ids": []string{id}}
	e.call("pause", single)
	paused := e.waitTask(id, "paused")
	offset := int64(paused["downloaded"].(float64))
	if offset <= 0 || offset >= int64(paused["size"].(float64)) {
		t.Fatal(paused)
	}
	e.stop()
	ready := e.start(dir)
	if !reflect.DeepEqual(settings, ready["settings"]) || e.waitTask(id, "paused")["downloaded"] != paused["downloaded"] {
		t.Fatal("重开后设置或暂停进度发生变化")
	}
	resumeAt.Store(offset)
	e.call("resume", single)
	e.waitTask(id, "running")
	e.call("pauseMany", batch)
	e.waitTask(id, "paused")
	e.call("resumeMany", batch)
	e.waitTask(id, "running")
	e.call("pauseAll", nil)
	e.waitTask(id, "paused")
	settings["speedLimitKB"] = 0
	e.call("saveSettings", object{"settings": settings})
	e.call("resumeAll", nil)
	task := e.waitTask(id, "completed")
	if !reflect.DeepEqual(task, e.call("getTask", single)) {
		t.Fatal("按编号查询与列表结果有差异")
	}
	e.call("clearCompleted", nil)
	if e.call("getTask", single) != nil {
		t.Fatal("清理后的任务仍可查到")
	}
	if !resumed.Load() || len(e.call("listTasks", nil).([]any)) != 0 || task["saveDir"] != target ||
		!bytes.Equal(read(t, binary), read(t, task["filePath"].(string))) {
		t.Fatalf("续传偏移 %d，已观察到对应的 Range 请求 %t，结果 %v", offset, resumed.Load(), task)
	}
	t.Logf("重开后从第 %d 字节继续，下载完成并逐字节比对通过，大小 %.0f 字节", offset, task["size"])
}

func TestIPC(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("PAN_ENGINE_KEY", "")
	cmd := exec.CommandContext(t.Context(), os.Getenv("PAN_BINARY"), "-data", dir)
	raw, err := cmd.Output()
	if err == nil || cmd.ProcessState.ExitCode() != 2 {
		t.Fatalf("缺少密钥时引擎应拒绝启动，收到 %v", err)
	}
	var fatal object
	check(t, json.Unmarshal(raw, &fatal))
	if fatal["event"] != "fatal" || !strings.Contains(fatal["data"].(string), "密钥") {
		t.Fatal(fatal)
	}
	var key [32]byte
	rand.Read(key[:])
	t.Setenv("PAN_ENGINE_KEY", hex.EncodeToString(key[:]))
	e := &engine{t: t, methods: map[string]string{}, events: object{"fatal": fatal["data"]}}
	ready := e.start(dir)
	if e.call("ping", nil) != ready["version"] || !strings.Contains(e.call("debugStacks", nil).(string), "goroutine") {
		t.Fatal("版本或运行栈异常")
	}
	e.cancelOpen()
	e.accounts()
	e.share()
	e.download(dir)
	e.stop()

	var spec struct {
		Methods []struct{ Request struct{ Method string } }
	}
	check(t, json.Unmarshal(read(t, os.Getenv("PAN_PROTOCOL")), &spec))
	success := 0
	for _, pair := range spec.Methods {
		method := pair.Request.Method
		code, called := e.methods[method]
		if !called {
			t.Errorf("缺少 %s", method)
		} else if code == "" {
			success++
		}
	}
	if len(e.methods) != len(spec.Methods)+2 {
		t.Fatal(e.methods)
	}
	for _, event := range []string{"ready", "fatal", "tasks", "progress", "addProgress"} {
		if _, seen := e.events[event]; !seen {
			t.Errorf("缺少事件 %s", event)
		}
	}
	t.Logf("上游方法 %d 项，成功响应 %d 项，预期错误 %d 项。另测 addDirect、getTask，进程事件 %d 种",
		len(spec.Methods), success, len(spec.Methods)-success, len(e.events))
}

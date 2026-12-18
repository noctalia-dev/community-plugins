package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

// Run the actual sampler against Linux, with no external commands available.
// The test client speaks Noctalia's protocol, including the shared descriptor.
func TestService(t *testing.T) {
	runtime := t.TempDir()
	t.Setenv("PATH", runtime)
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	done := make(chan error, 1)
	go func() {
		done <- serve(ctx, linux{"/proc", "/sys"}, options{interval: 1, docker: true}, runtime, w)
		w.Close()
	}()
	reader := bufio.NewReader(r)
	line, err := reader.ReadBytes('\n')
	if err != nil {
		t.Fatal("missing sample", err, <-done)
	}
	var first struct {
		Root          string
		Time, CPUPeak float64
		Usage         usage
	}
	if err = json.Unmarshal(line, &first); err != nil || first.Usage.GPU != nil || first.Usage.RAMTotal <= 0 || first.CPUPeak != first.Usage.CPU || bytes.Contains(line, []byte(`"apps":{`)) {
		t.Fatal("unexpected widget data", err)
	}
	root := first.Root
	for file, mode := range map[string]os.FileMode{"": 0700, "plot": 0600, "input": 0600, "report.sock": 0600} {
		info, err := os.Stat(filepath.Join(root, file))
		if err != nil || info.Mode().Perm() != mode {
			t.Fatal("runtime permissions", file, err)
		}
	}
	q := query{Metric: "cpu", Since: "1h", Top: 3, Timeline: true}
	report, err := fetch(ctx, runtime, q)
	if err != nil || !*report.Partial || report.Sample.TCP || report.Sample.Docker || exists(root+"/view") {
		t.Fatal("closed-panel report", err)
	}
	requestView := func(raw string) view {
		t.Helper()
		fixture(t, root+"/request", raw)
		for {
			msg, err := reader.ReadString('\n')
			if err != nil {
				t.Fatal(err)
			}
			if strings.HasPrefix(msg, "!") {
				break
			}
		}
		var v view
		data, err := os.ReadFile(root + "/view")
		if err != nil || json.Unmarshal(data, &v) != nil {
			t.Fatal("invalid panel response", err)
		}
		return v
	}
	pinned := requestView(`{"metric":"ram","token":1,"mode":"peak"}`)
	if pinned.Token != 1 || !pinned.Pinned || len(pinned.Rows) == 0 || len(pinned.Cores) == 0 {
		t.Fatal("missing panel data")
	}
	testStream(t, root, "input", 1, 1)
	testStream(t, root, "plot", width, height)
	before, _ := os.Stat(root + "/view")
	time.Sleep(1100 * time.Millisecond)
	after, _ := os.Stat(root + "/view")
	report, err = fetch(ctx, runtime, q)
	if err != nil || report.Sample.Time == local(pinned.Time) || !after.ModTime().Equal(before.ModTime()) {
		t.Fatal("pin changed or sampler stalled", err)
	}
	v := requestView(`{"metric":"cpu","mode":"live","token":2}`)
	if v.Pinned || v.Time <= pinned.Time {
		t.Fatal("live did not resume")
	}
	fixture(t, root+"/request", `{"closed":true}`)
	for i := 0; i < 100 && exists(root+"/view"); i++ {
		time.Sleep(10 * time.Millisecond)
	}
	if _, err = fetch(ctx, runtime, q); err != nil || exists(root+"/view") {
		t.Fatal("panel close", err)
	}
	cancel()
	if err = <-done; err != nil || exists(root) {
		t.Fatal("sampler shutdown", err)
	}
}

func testStream(t *testing.T, root, name string, w, h int) {
	t.Helper()
	c, err := net.DialUnix("unixpacket", nil, &net.UnixAddr{Name: root + "/" + name, Net: "unixpacket"})
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(2 * time.Second))
	c.Write(packet(1, 1))
	data, oob := make([]byte, 16), make([]byte, syscall.CmsgSpace(4))
	n, anc, _, _, err := c.ReadMsgUnix(data, oob)
	if err != nil || !bytes.Equal(data[:n], packet(1, 0, uint32(w), uint32(h))) {
		t.Fatal(name, "handshake", err)
	}
	msgs, err := syscall.ParseSocketControlMessage(oob[:anc])
	if err != nil || len(msgs) != 1 {
		t.Fatal(err)
	}
	fds, err := syscall.ParseUnixRights(&msgs[0])
	if err != nil || len(fds) != 1 {
		t.Fatal(err)
	}
	fd := fds[0]
	defer syscall.Close(fd)
	seals, _, errno := syscall.Syscall(syscall.SYS_FCNTL, uintptr(fd), 1034, 0)
	if errno != 0 || seals&2 == 0 {
		t.Fatal("buffer can shrink")
	}
	buf, err := syscall.Mmap(fd, 0, w*h*4, syscall.PROT_READ, syscall.MAP_SHARED)
	if err != nil {
		t.Fatal(err)
	}
	defer syscall.Munmap(buf)
	frame := func() {
		t.Helper()
		c.Write(packet(2, 0))
		n, err := c.Read(data)
		if err != nil || !bytes.Equal(data[:n], packet(2, 0)) {
			t.Fatal("no frame", err)
		}
	}
	frame()
	if name == "input" {
		if !bytes.Equal(buf, []byte{0, 0, 0, 0}) {
			t.Fatal("pointer surface obscures the chart")
		}
		c.Write(packet(2, 0))
		c.SetReadDeadline(time.Now().Add(50 * time.Millisecond))
		if _, err := c.Read(data); !os.IsTimeout(err) {
			t.Fatal("static pointer surface should stay connected and idle", err)
		}
		return
	}
	if buf[3] != 255 {
		t.Fatal("missing chart background")
	}
	copyOfFrame := bytes.Clone(buf)
	fixture(t, root+"/pointer", "0.1 0.6")
	frame()
	if bytes.Equal(copyOfFrame, buf) {
		t.Fatal("pointer did not redraw")
	}
}

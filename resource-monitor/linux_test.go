package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

func fixture(t *testing.T, path, data string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(data), 0600); err != nil {
		t.Fatal(err)
	}
}

func TestSparseSMTAndSuspend(t *testing.T) {
	fs := linux{t.TempDir(), t.TempDir()}
	for _, id := range []string{"0", "8"} {
		fixture(t, fs.sys+"/devices/system/cpu/cpu"+id+"/topology/thread_siblings_list", "0,8")
	}
	fixture(t, fs.proc+"/stat", "cpu 100 0 0 100 0\ncpu0 110 0 0 90 0\ncpu8 95 0 0 105 0\ncpu1 50 0 0 50 0\nintr 1")
	ids := []int{0, 1, 8, 12}
	if !reflect.DeepEqual(fs.topology(ids), [][]int{{0, 8}, {1}, {12}}) {
		t.Fatal("failed to group hybrid CPU")
	}
	var h hardware
	old := observation{boot: 1, cpus: cpuTimes{0: {100, 90}, 8: {100, 5}}, ids: []int{0, 8}}
	now := observation{boot: 3, cpus: fs.cpus(), ids: []int{0, 8}}
	h.cpuUsage(now, old)
	if h.Usage.CPU != 50 || h.Threads[0] != 100 || h.Threads[1] != 0 || now.elapsed(old, 2) != 2 {
		t.Fatal("incorrect CPU load")
	}
	now.boot = 600
	if now.elapsed(old, 2) != 0 {
		t.Fatal("suspend counted as activity")
	}
	now.boot = 3
	now.ids = ids
	if now.elapsed(old, 2) != 0 {
		t.Fatal("CPU hotplug produced a spike")
	}
}

func TestProcessAccounting(t *testing.T) {
	old := processes{1: {start: 5, cpu: 13, io: &counters{50, 100}}, 2: {start: 1, cpu: 500}}
	now := processes{
		1: {name: "browser", start: 5, cpu: 213, ram: 47, swap: 5, io: &counters{120, 110}},
		2: {name: "browser", start: 90, cpu: 200, ram: 1},
		3: {name: "other", start: 5, cpu: 100, ram: 1, io: &counters{4, 4}},
	}
	a := activity{}
	a.addProcesses(now, old, 2, 100, 0.70, 16)
	if a[owner{pid: 1}] != (values{cpu: 6.25, ram: 47, swap: 5, read: 35, write: 5}) {
		t.Fatal(a)
	}
	if a[owner{pid: 2}][cpu] != 6.25 || a[owner{pid: 3}][cpu] != 0 || a[owner{pid: 3}][read] != 0 {
		t.Fatal("unknown PID or lifetime counted")
	}
	rows := (sample{Apps: a.group(now, nil)}).rankings("cpu", "")
	if len(rows) != 1 || rows[0].Name != "browser" || len(rows[0].Members) != 2 || rows[0].Value != 12.5 {
		t.Fatal(rows)
	}
}

func TestFullySwappedProcess(t *testing.T) {
	fs := linux{proc: t.TempDir()}
	fixture(t, fs.proc+"/55/stat", "55 (editor) S "+strings.Repeat("0 ", 22))
	fixture(t, fs.proc+"/55/status", "VmSwap:\t8192 kB\n")
	p := fs.processes(nil, false)[55]
	if p.swap != 8<<20 || p.ram != 0 || p.io != nil {
		t.Fatal(p)
	}
}

func TestHotplugAndReset(t *testing.T) {
	var h hardware
	old := observation{disks: devices{"a": {20, 5}}}
	now := observation{disks: devices{"a": {10, 15}, "b": {900, 2000}}}
	h.transfers(now, old, 2)
	if h.Usage.Write != 5 || h.Usage.Read != 0 || h.Drives[1].Written != 2000 {
		t.Fatal(h)
	}
}

func TestSystemDriveNames(t *testing.T) {
	dir := t.TempDir() + "/sdb"
	fixture(t, dir+"/device/model", "Full Drive Model X2")
	fixture(t, dir+"/size", "3906250000")
	fixture(t, dir+"/queue/rotational", "1")
	parts := []string{dir, dir + "/sdb1", dir + "/sdb2"}
	props := map[string]properties{"sdb": {"UDISKS_NAME": "Media", "ID_BUS": "usb"}, "sdb1": {"ID_FS_LABEL_ENC": `My\x20\xc3\x98`}, "sdb2": {"ID_FS_LABEL": "Boot", "ID_FS_USAGE": "raid"}}
	check := func(label, detail string) {
		t.Helper()
		d := describe(dir, parts, props)
		if d.Label != label || d.Detail != detail {
			t.Fatal(d)
		}
	}
	check("Media", "2 TB HDD")
	delete(props["sdb"], "UDISKS_NAME")
	check("My Ø", "2 TB HDD")
	props["sdb2"]["ID_FS_USAGE"] = "filesystem"
	check("Full Drive Model X2", "2 TB HDD")
	fixture(t, dir+"/removable", "1")
	check("Full Drive Model X2", "2 TB USB")
	props = nil
	check("Full Drive Model X2", "2 TB")
	fixture(t, dir+"/device/model", "")
	check("sdb", "2 TB")
}

func TestSharedContainerNetwork(t *testing.T) {
	fs := linux{proc: t.TempDir()}
	groups := parseContainers("abcdef /vpn 1 bridge\nb /app 2 container:abc\nc /node 3 host\nd /client 4 container:app\ne /loop 5 container:e")
	fixture(t, fs.proc+"/1/net/dev", "eth0: 100 0 0 0 0 0 0 0 50\ntun0: 100 0 0 0 0 0 0 0 50\n")
	net := traffic{}
	fs.addContainers(net, groups.groups)
	if len(net) != 1 || net["docker:abcdef"].owner.name != "app + client + vpn" || net["docker:abcdef"].in != 100 {
		t.Fatal(net)
	}
}

func TestTCPCounters(t *testing.T) {
	now := parseTCP(`ESTAB 0 0 192.0.2.1:12 192.0.2.2:23 users:(("web",pid=3,fd=5)) sk:1f bytes_sent:45 bytes_received:99
ESTAB 0 0 127.0.0.1:12 127.0.0.1:23 users:(("private",pid=2,fd=5)) sk:12 bytes_sent:50`)
	a := activity{}
	a.addNetwork(now, traffic{"tcp:1f": {counters: counters{19, 88}}}, nil, 2)
	v := a[owner{3, "web"}]
	if len(now) != 1 || v[down] != 40 || v[up] != 0 {
		t.Fatal(now, a)
	}
}

func TestHelperTimeoutAndBackoff(t *testing.T) {
	h := helper{command: "sleep"}
	start := time.Now()
	if h.output(context.Background(), "5") != "" || time.Since(start) > time.Second {
		t.Fatal("stalled sampler")
	}
	h.command = "echo"
	if h.output(context.Background(), "retried") != "" {
		t.Fatal("immediate retry")
	}
}

func TestGPUMixedCounters(t *testing.T) {
	for _, vendor := range []string{"AMD Radeon", "Intel Arc", "NVIDIA GeForce"} {
		var devices []adapter
		err := json.Unmarshal([]byte(`[{"gpu_util":3},{"gpu_util":null},{"device_name":"`+vendor+`","gpu_util":"68%","mem_total":"8192","mem_used":5200,"temp":"52C","power_draw":"43W","processes":[{"pid":"4","gpu_usage":"29%","gpu_mem_bytes_alloc":"4096","cmdline":"unrelated-private-data"},{"pid":5,"gpu_usage":"N/A"}]}]`), &devices)
		if err != nil {
			t.Fatal(err)
		}
		frames := (gpuRegistry{}).collect(&gpuSample{time.Now(), devices}, 2, processes{4: {name: "game"}}, nil)
		if len(frames) != 3 || frames[1].Usage.GPU != nil {
			t.Fatal(frames)
		}
		u, a := frames[2].Usage, frames[2].Apps
		if frames[2].Info.Name != vendor || *u.GPU != 68 || *u.VRAM != 5200 || *u.VRAMTotal != 8192 || *u.Watts != 43 || *u.GPUTemp != 52 || a["game"][0].Values[gpu] != 29 || len(a) != 1 {
			t.Fatal(u, a)
		}
	}
}

func TestBatteryPower(t *testing.T) {
	fs := linux{sys: t.TempDir()}
	root := fs.sys + "/class/power_supply/"
	if fs.onBattery() {
		t.Fatal("no power supply")
	}
	fixture(t, root+"mouse/type", "Battery")
	fixture(t, root+"mouse/status", "Discharging")
	fixture(t, root+"mouse/scope", "Device")
	fixture(t, root+"AC/online", "0")
	if fs.onBattery() {
		t.Fatal("peripheral battery")
	}
	fixture(t, root+"BAT/type", "Battery")
	for _, test := range []struct {
		status, present, usb string
		want                 bool
	}{
		{"Discharging", "1", "0", true},
		{"Discharging", "0", "0", false},
		{"Unknown", "1", "0", true},
		{"Full", "1", "1", false},
		{"Not charging", "1", "1", false},
		{"Charging", "1", "0", false},
	} {
		fixture(t, root+"BAT/status", test.status)
		fixture(t, root+"BAT/present", test.present)
		fixture(t, root+"usb/online", test.usb)
		if fs.onBattery() != test.want {
			t.Errorf("wrong power source for %+v", test)
		}
	}
}

func TestGPUWatcherPauseAndResume(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("PATH", dir+":"+os.Getenv("PATH"))
	const fake = "#!/bin/sh\necho '[{\"gpu_util\":42}]'\nexec sleep 30\n"
	if err := os.WriteFile(dir+"/nvtop", []byte(fake), 0700); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	var watcher gpuWatcher
	defer watcher.close()
	for range 2 {
		watcher.enable(ctx, 2, true)
		for watcher.latest.Load() == nil {
			if ctx.Err() != nil {
				t.Fatal("no fresh GPU sample")
			}
			time.Sleep(time.Millisecond)
		}
		watcher.enable(ctx, 2, false)
		if watcher.latest.Load() != nil || watcher.stop != nil || ctx.Err() != nil {
			t.Fatal("GPU watcher did not stop cleanly")
		}
	}
}

func TestFirefoxRolesAtSample(t *testing.T) {
	fs := linux{proc: t.TempDir()}
	stat := func(pid, comm string) {
		fixture(t, fs.proc+"/"+pid+"/stat", pid+" ("+comm+") S "+strings.Repeat("0 ", 22))
	}
	for pid, exe := range map[string]string{"7": "firefox", "8": "firefox", "9": "other"} {
		stat(pid, "RDD Process")
		if err := os.Symlink("/usr/bin/"+exe, fs.proc+"/"+pid+"/exe"); err != nil {
			t.Fatal(err)
		}
	}
	stat("8", "firefox")
	first := fs.processes(nil, false)
	if first[7].role != "media-decoder" || first[8].role != "browser" || first[9].role != "" {
		t.Fatal(first)
	}
	// A worker can take on a new role under the same PID and executable.
	stat("7", "Isolated Web Co")
	stat("8", "unknown title")
	second := fs.processes(first, false)
	if second[7].role != "isolated-web" || second[8].role != "" {
		t.Fatal(second)
	}
	var h history
	for i, procs := range []processes{first, second} {
		s := reading(100+2*float64(i), 90-50*float64(i))
		a := activity{{pid: 7}: {cpu: s.Usage.CPU - 1}, {pid: 8}: {cpu: 1}}
		s.Apps = a.group(procs, nil)
		h.add(s)
	}
	h.add(reading(23000, 1))
	v, _ := inspect(h.rows(), request{Metric: "cpu", Mode: busiestPoint, Window: day}, nil)
	r := v.Rows[0]
	if v.Time != 100 || r.Name != "firefox" || r.Value != 90 || r.Members[0] != (member{PID: 7, Value: 89, Role: "media-decoder"}) {
		t.Fatal(r)
	}
	report, err := summarize(h.rows(), query{Metric: "cpu", Since: "24h", Top: 1})
	if err != nil {
		t.Fatal(err)
	}
	top := (*report.Metrics["cpu"].AppsAtPeak)[0]
	if top.PIDs[0] != 7 || top.Roles[7] != "media-decoder" || top.Roles[8] != "browser" {
		t.Fatal(top)
	}
}

func TestProportionalMemoryFallback(t *testing.T) {
	fs := linux{proc: t.TempDir()}
	fixture(t, fs.proc+"/55/stat", "55 (editor) S "+strings.Repeat("0 ", 20)+"22")
	rss := uint64(22 * os.Getpagesize())
	if p := fs.processes(nil, true)[55]; p.ram != rss || p.pss {
		t.Fatal("missing rollup should fall back to RSS", p)
	}
	fixture(t, fs.proc+"/55/smaps_rollup", "0000-ffff [rollup]\nRss: 88 kB\nPss: 21 kB\nSwapPss: 9 kB\n")
	if p := fs.processes(nil, false)[55]; p.ram != rss || p.pss {
		t.Fatal("PSS should be opt-in", p)
	}
	if p := fs.processes(nil, true)[55]; p.ram != 21*1024 || !p.pss {
		t.Fatal("wrong proportional size", p)
	}
}

func TestPhysicalTotalsAndVirtualAdapters(t *testing.T) {
	now := observation{network: devices{"eth0": {500, 100}, "vpn": {200, 80}}, physical: map[string]bool{"eth0": true}}
	old := observation{network: devices{"eth0": {}, "vpn": {}}}
	var h hardware
	h.transfers(now, old, 2)
	if h.Usage.Down != 250 || h.Usage.Up != 50 || len(h.Interfaces) != 2 || !h.Interfaces[1].Virtual || h.Interfaces[1].Down != 100 {
		t.Fatal(h.Usage, h.Interfaces)
	}
	now.physical = nil
	h = hardware{}
	h.transfers(now, old, 2)
	if h.Usage.Down != 350 || h.Usage.Up != 90 {
		t.Fatal("virtual-only host missing traffic")
	}
}

package main

import (
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func TestVideoSnapshots(t *testing.T) {
	for _, test := range []struct {
		source      string
		temp, power float64
	}{
		{`[{"gpu_util":"42%","temp":"52C","power_draw":"43W","encode":"29%","decode":"4%","processes":[{"pid":7,"encode":"29%","decode":"4%"}]}]`, 52, 43},
		{"\x1e" + `{"nvtop_snapshot_format_version":1,"devices":[{"gpu_util":42,"temp":324150,"power_draw":42300,"encode":29,"decode":4,"processes":[{"pid":7,"encode":29,"decode":4}]}]}` + "\n\x1e", 51, 42.3},
	} {
		d := json.NewDecoder(snapshotStream{strings.NewReader(test.source + test.source)})
		for range 2 {
			var snap snapshot
			if err := d.Decode(&snap); err != nil {
				t.Fatal(err)
			}
			frame := (gpuRegistry{}).collect(&gpuSample{time.Now(), snap}, 2, processes{7: {name: "recorder"}}, nil)[0]
			u, a := frame.Usage, frame.Apps["recorder"][0].Values
			if *u.GPUTemp != test.temp || *u.Watts != test.power || *u.Encode != 29 || *u.Decode != 4 || a[encode] != 29 || a[decode] != 4 {
				t.Fatal(u, a)
			}
		}
	}
}

func TestPressureLatencyAndGroupAccounting(t *testing.T) {
	fs := linux{t.TempDir(), t.TempDir()}
	root := fs.sys + "/fs/cgroup/"
	fixture(t, root+"cgroup.controllers", "io")
	fixture(t, fs.sys+"/block/sda/device", "")
	fixture(t, fs.sys+"/block/sdb/device", "")
	observe := func() observation {
		o := observation{pressure: fs.pressure()}
		o.disks = fs.disks(&o)
		return o
	}
	fixture(t, fs.proc+"/pressure/cpu", "some avg10=9.00 total=900\nfull avg10=0 total=0")
	fixture(t, fs.proc+"/diskstats", "8 0 sda 1 0 2 3 4 0 5 6\n8 16 sdb 0 0 0 0 0 0 0 0")
	fixture(t, root+"parent.service/io.stat", "8:0 rbytes=0 wbytes=0")
	fixture(t, root+"parent.service/app-editor-124.scope/io.stat", "8:0 rbytes=100 wbytes=100\n8:16 rbytes=10 wbytes=20")
	old := observe()
	fixture(t, fs.proc+"/pressure/cpu", "some avg10=9.00 total=500900\nfull avg10=0 total=0")
	fixture(t, fs.proc+"/diskstats", "8 0 sda 2 0 4 6 6 0 8 15\n8 16 sdb 0 0 0 0 1 0 2 20")
	fixture(t, root+"parent.service/io.stat", "8:0 rbytes=106 wbytes=180")
	fixture(t, root+"parent.service/app-editor-124.scope/io.stat", "8:0 rbytes=106 wbytes=180\n8:16 rbytes=10 wbytes=50")
	now := observe()
	var h hardware
	h.transfers(now, old, 2)
	if *h.Usage.Latency != 8 || *h.Drives[0].Latency != 4 || *h.Drives[1].Latency != 20 {
		t.Fatal(h)
	}
	if *now.pressure.rate("cpu", old.pressure, 2) != 25 || now.pressure.rate("memory", old.pressure, 2) != nil {
		t.Fatal("bad PSI")
	}
	groups := now.groups.rates(old.groups, nil, 2)
	if len(groups) != 2 {
		t.Fatal(groups)
	}
	s := sample{hardware: h, Groups: groups, Time: 100}
	s.GroupIO = true
	var hist history
	hist.add(s)
	rows := hist.rows()
	v, pin := inspect(rows, request{Metric: "latency", Focus: "latency:sda", Rank: "read", Mode: busiestPoint}, nil)
	if v.Rank != "read:sda" || len(v.Rows) != 1 || v.Rows[0].Name != "editor" || v.Rows[0].Value != 3 || *v.Peak != 4 {
		t.Fatal(v.Rows)
	}
	var report panelReport
	if err := json.Unmarshal([]byte(v.Report), &report); err != nil || report.Apps["write:sda"][0].Value != 40 || report.Apps["write:sdb"][0].Value != 15 {
		t.Fatal(err, report)
	}
	r, err := summarize(rows, query{Since: "1m", Metric: "write", Drive: "sdb", Top: 3})
	if err != nil || (*r.Metrics["write:sdb"].AppsByAverage)[0].Average != 15 {
		t.Fatal(err)
	}
	if idle := now.groups.rates(now.groups, nil, 2); len(idle) != 0 {
		t.Fatal(idle)
	}
	v, _ = inspect(rows, request{Metric: "write", Focus: "write:sda", App: "editor", Mode: manual, Stamp: &pin.Time}, pin)
	if v.AppValue != 40 || v.Means["app:"+v.Focus] != 40 {
		t.Fatal("incorrect group chart")
	}
}

func TestHistoricalSensorPeaks(t *testing.T) {
	var h history
	for i := 0; i < 30; i++ {
		s := reading(120+2*float64(i), 10)
		s.Drives = []drive{{Name: "sda"}}
		s.GroupIO = true
		s.Usage.CPUPressure = ptr(0)
		s.GPUs = []gpuFrame{{Usage: gpuUsage{Encode: ptr(0)}}}
		switch i {
		case 1:
			s.Usage.CPUPressure = ptr(65)
		case 2:
			s.GPUs[0].Usage.Encode = ptr(75)
		case 3:
			s.Drives[0].Latency = ptr(48)
			s.Groups = []groupRate{{groupKey{"sda", "writer"}, 0, 90}}
		case 4:
			s.Drives[0].Latency = ptr(2)
		}
		h.add(s)
	}
	h.add(reading(23000, 1))
	rows := h.rows()
	for _, tc := range []struct {
		metric, drive, key string
		stamp, peak, avg   float64
	}{
		{"cpuPressure", "", "cpuPressure", 122, 65, 2.17},
		{"encode", "", "encode", 124, 75, 2.5},
		{"latency", "sda", "latency:sda", 126, 48, 25},
	} {
		v, _ := inspect(rows, request{Metric: tc.metric, Focus: tc.key, Window: day, Mode: busiestPoint}, nil)
		if !v.Coarse || v.Time != tc.stamp || v.Readings[tc.key] != tc.peak || v.Means[tc.key] != tc.avg {
			t.Fatalf("%s panel time %v, average %v", tc.key, v.Time, v.Means[tc.key])
		}
		if tc.drive != "" && (len(v.Rows) != 1 || v.Rows[0].Value != 90) {
			t.Fatal("missing drive writer at latency peak")
		}
		r, err := summarize(rows, query{Since: "24h", Metric: tc.metric, Drive: tc.drive, Timeline: true})
		if err != nil {
			t.Fatal(err)
		}
		m := r.Metrics[tc.key]
		if m.PeakTime != local(tc.stamp) || *m.Peak != tc.peak || *m.Average != tc.avg || len(m.Timeline) == 0 {
			t.Fatal(tc.key, m.RangeReport)
		}
	}
}

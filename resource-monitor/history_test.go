package main

import (
	"encoding/json"
	"math"
	"testing"
)

func ptr(n float64) *float64 { return &n }
func reading(t, load float64) sample {
	return sample{
		Time: t, hardware: hardware{
			Interval: 2, IDs: []int{0, 8}, Cores: [][]int{{0, 8}}, Threads: []float64{load, load},
			Usage:  usage{CPU: load, RAM: 4096, RAMTotal: 8192, Down: 100, Up: 4},
			Drives: []drive{},
		},
		Apps: applications{"browser": {{PID: 21, Values: values{cpu: load * 0.4, ram: 500}}, {PID: 22, Values: values{cpu: load * 0.6, ram: 500}}}},
	}
}

func TestPeakMatchesTimelineAndApplication(t *testing.T) {
	var h history
	for i := 0; i <= 360; i++ {
		s := reading(float64(i), 10)
		if i == 90 {
			s = reading(90, 96)
			s.Usage.Write = 1234
			s.Apps["browser"][0].Values[write] = 1234
		}
		h.add(s)
	}
	rows := h.rows()
	recent, _ := inspect(rows, request{Window: 60}, nil)
	v, pin := inspect(rows, request{Mode: busiestPoint}, nil)
	if *recent.Peak != 10 || v.Time != 90 || *v.Peak != 96 || v.Means[v.Metric] >= 11 || len(v.Traces[0].Points) > 180 || v.Rows[0].Value != 96 || len(v.Rows[0].Members) != 2 {
		t.Fatal("peak lost across ranges")
	}
	for i, p := range v.Traces[0].Points {
		if p[0] == 90 && (p[1] != 96 || p[2] >= 96 || math.Abs(v.CoreSeries[0][i]-p[2]) > .06) {
			t.Fatal("inconsistent time bucket")
		}
	}
	other, _ := inspect(rows, request{Metric: "write", Stamp: &v.Time}, pin)
	if other.Time != 90 || other.Rows[0].Value != 1234 {
		t.Fatal("moving to another resource moved the pin")
	}
	r, err := summarize(rows, query{Since: "5m", Metric: "cpu", Top: 1, Timeline: true})
	if err != nil {
		t.Fatal(err)
	}
	m := r.Metrics["cpu"]
	if *m.Peak != 96 || len(m.Timeline) > 180 || m.PeakTime != local(v.Time) || (*m.AppsAtPeak)[0].Value != 96 {
		t.Fatal("CLI and panel disagree")
	}
	at, err := summarize(rows, query{Since: "15m", At: m.PeakTime, Top: 1})
	if err != nil || *at.Metrics["write"].Value != 1234 || *at.OffsetSeconds != 0 {
		t.Fatal("report peak failed to round-trip", err)
	}
}

func TestDayRollupAndDriveTotals(t *testing.T) {
	var h history
	for i := 0; i <= day; i += 10 {
		s := reading(float64(i), 6)
		a, b := 1., 1.
		switch i {
		case 2500:
			a = 90
		case 2510:
			b = 80
		case 2520:
			a, b = 70, 65
		case 2530:
			s.Usage.CPU = 98
		}
		s.Drives = []drive{{Name: "sda", Write: a, Written: 1000}, {Name: "sdb", Write: b, Written: 3000}}
		s.GroupIO = true
		s.Groups = []groupRate{{groupKey{"sda", "A"}, 0, a}, {groupKey{"sdb", "B"}, 0, b}}
		s.Usage.Write = a + b
		s.Apps["browser"][0].Values[write] = a + b
		h.add(s)
	}
	rows := h.rows()
	if rows[0].start != 0 || len(rows) > 1200 {
		t.Fatal("history is missing or not compacted")
	}
	for key, want := range map[string]float64{"write": 2520, "write:sda": 2500, "write:sdb": 2510} {
		v, _ := inspect(rows, request{Window: day, Metric: "write", Series: []string{key}, Focus: key, Mode: busiestPoint}, nil)
		wantRate := map[string]float64{"write": 135, "write:sda": 90, "write:sdb": 80}
		if v.Time != want || v.Focus != key || len(v.Rows) != 1 || v.Rows[0].Value != wantRate[key] || *v.Lines[1].Bytes != 4000 || !v.Coarse {
			t.Fatalf("%s peak mismatch at %v", key, v.Time)
		}
	}
	v, _ := inspect(rows, request{Window: day, Mode: busiestPoint}, nil)
	if v.Time != 2530 {
		t.Fatal("lost CPU peak")
	}
	for i := day + 10; i <= day+4000; i += 10 {
		h.add(reading(float64(i), 7))
	}
	v, _ = inspect(h.rows(), request{Window: day}, nil)
	if *v.Peak != 7 || v.Start < 4000 {
		t.Fatal("expired peak still selectable")
	}
	h.add(reading(0, 40))
	if len(h.rows()) != 1 {
		t.Fatal("wall clock rollback did not reset history")
	}
}

func TestWindowBoundaryAndNearest(t *testing.T) {
	var h history
	h.add(reading(40, 8))
	for i := 60; i <= 118; i += 2 {
		load := 1.
		if i == 80 {
			load = 98
		}
		h.add(reading(float64(i), load))
	}
	h.add(reading(3900, 2))
	rows := h.rows()
	v, _ := inspect(rows, request{Start: ptr(40), End: ptr(90), Mode: busiestPoint}, nil)
	if v.Time != 80 || *v.Peak != 98 {
		t.Fatal("lost peak inside clipped window")
	}
	empty, _ := inspect(rows, request{Start: ptr(42), End: ptr(50)}, nil)
	if !empty.Empty {
		t.Fatal("invented a reading in gap")
	}
	r, err := summarize(rows, query{Since: "15m", At: local(121)})
	if err != nil || *r.OffsetSeconds != -3 {
		t.Fatal("wrong nearest retained snapshot", err)
	}
}

func TestAppAbsenceAndZoom(t *testing.T) {
	var h history
	for i := 0; i < 100; i++ {
		s := reading(float64(i), float64(i))
		if i%2 == 0 {
			s.Apps = applications{}
		}
		h.add(s)
	}
	v, _ := inspect(h.rows(), request{App: "browser", Start: ptr(20), End: ptr(39), Stamp: ptr(31)}, nil)
	if v.Means["app:cpu"] != 15 || v.Time != 31 || v.AppValue != 31 || *v.Peak != 39 {
		t.Fatal("absent app was excluded")
	}
	v, _ = inspect(h.rows(), request{App: "missing", Stamp: ptr(31)}, nil)
	if len(v.Rows) > 0 || v.AppValue != 0 {
		t.Fatal("missing app")
	}
}

func TestMissingSensorsAndDisconnectedDrives(t *testing.T) {
	var h history
	for i := 0; i < 5; i++ {
		s := reading(float64(i*61), 8)
		if i%2 == 0 {
			s.GPUs = []gpuFrame{{Usage: gpuUsage{GPU: ptr([]float64{80, 10, 30}[i/2])}}}
			s.Drives = []drive{{Name: "sdb", Read: 60}}
		}
		h.add(s)
	}
	h.add(reading(23000, 1))
	rows := h.rows()
	v, _ := inspect(rows, request{Window: day, Metric: "gpu"}, nil)
	if v.Means[v.Metric] != 40 || v.Traces[0].Points[len(v.Traces[0].Points)-1][1] != -1 {
		t.Fatal("missing GPU samples counted as zero")
	}
	disk, _ := inspect(rows, request{Window: day, Metric: "read", Series: []string{"read:sdb"}}, nil)
	if disk.Means[disk.Focus] != 60 || disk.Lines[2].Value != nil {
		t.Fatal("detached disk counted")
	}
	absent, _ := inspect(rows, request{Metric: "gpu", Mode: busiestPoint}, nil)
	if absent.Mode != manual || absent.HasData || !absent.Pinned {
		t.Fatal("missing peak should remain pinned")
	}
	r, err := summarize(rows, query{Since: "24h", Metric: "gpu", Timeline: true})
	if err != nil || *r.Metrics["gpu"].Average != 40 || r.Metrics["gpu"].Current != nil {
		t.Fatal("rollup weights changed", err)
	}
}

func TestGapsPinsAndHover(t *testing.T) {
	var h history
	for _, i := range []float64{0, 2, 4, 50, 52, 54} {
		h.add(reading(i, 10))
	}
	v, _ := inspect(h.rows(), request{Metric: "down", Stamp: ptr(50)}, nil)
	if !v.Breaks[3] || v.Traces[1].Points[3][2] != 4 || v.column(50) < width*9/10 {
		t.Fatal("graph no longer follows elapsed time")
	}
	for _, dark := range []bool{false, true} {
		p := newChart(v, dark)
		buf := make(canvas, len(p.base))
		p.render(buf, &cursor{0.1, 0.5, 0})
		pixel := func(x, y int) rgb { off := (width*y + x) * 4; return rgb(buf[off : off+3]) }
		if pixel(v.column(50), 11) != p.pin || pixel(width/2, 11) == pixel(width/2, 8) {
			t.Fatal("pin or dashed hover missing")
		}
		if pixel(width/3, 10) == p.background {
			t.Fatal("no drag feedback")
		}
	}
}

func TestInvalidReports(t *testing.T) {
	for _, q := range []query{{Since: "25h"}, {Since: "0s"}, {Since: "1m", Top: 31}, {Since: "1m", Drive: "sda"}, {Since: "1s", Timeline: true}, {Since: "1m", Metric: "bad"}, {Since: "1h", At: "no-offset"}} {
		var h history
		h.add(reading(10, 20))
		if _, err := summarize(h.rows(), q); err == nil {
			t.Errorf("accepted %+v", q)
		}
	}
}

func TestHistoryBudget(t *testing.T) {
	// Share one buffer to exercise the full budget without allocating 128 MiB.
	var h history
	frame := make([]byte, 1<<20)
	for i := 0; i < 127; i++ {
		stamp := float64(i * 300)
		h.push(2, &block{start: stamp, end: stamp, frames: frame})
	}
	h.add(reading(64000, 5))
	if h.rows()[0].start != 0 {
		t.Fatal("discarded history below 128 MiB")
	}
	h.push(2, &block{start: 38100, end: 38100, frames: frame})
	h.add(reading(64002, 6))
	if h.rows()[0].start != 300 || h.used > 128<<20 || h.rows().last() != 64002 {
		t.Fatal("oldest block should be evicted first above 128 MiB")
	}
}

func TestBudgetIncludesMetadata(t *testing.T) {
	b := block{frames: make([]byte, 16, 128)}
	before := b.size()
	check := func(part string) {
		t.Helper()
		if b.size() <= before {
			t.Errorf("budget does not include %s", part)
		}
		before = b.size()
	}
	b.cores = make([]statistic, 0, 64)
	check("reserved per-core statistics")
	b.stats = map[string]statistic{"latency:sda": {}}
	check("metric index")
	b.sparse = map[string][]float64{"latency:sda": make([]float64, 3, 16)}
	check("valid timestamps")
	b.groups = make([]groupRate, 0, 8)
	check("reserved I/O groups")
	b.gpus = map[int]*gpuBlock{0: {info: gpuInfo{Name: "test"}}}
	check("GPU index")
}

func TestSummarizedAppRange(t *testing.T) {
	var h history
	// A single 90% observation among 30 readings averages to 3%.
	for i := 0; i < 60; i += 2 {
		load := 0.0
		if i == 10 {
			load = 90
		}
		h.add(reading(float64(i), load))
	}
	h.add(reading(3650, 2))
	h.add(reading(3660, 0))
	rows := h.rows()
	q := request{App: "browser", Metric: "cpu", Mode: busiestPoint, Window: 7200, Display: "both"}
	v, _ := inspect(rows, q, nil)
	if !v.AveragesOnly || v.Display != "avg" || v.Peak != nil || v.Mode != manual || !v.HasData || v.Traces[0].Points[0][2] != 3 || v.Mini["app:cpu"][0] != 3 {
		t.Fatal("summarized app history must show averages only", v.AveragesOnly, v.Display, v.Peak, v.Mode, v.HasData, v.Ranges[0], v.Traces[0].Points[0], v.Mini["app:cpu"][0])
	}
	var r panelReport
	if err := json.Unmarshal([]byte(v.Report), &r); err != nil || !r.AveragesOnly || r.Selection.Peak != nil || r.Selection.PeakTime != nil || *r.System["cpu"].Peak != 90 {
		t.Fatal("report mixed app averages with genuine system peaks", err)
	}
	q.Window = 300
	recent, _ := inspect(rows, q, nil)
	if recent.AveragesOnly || recent.Peak == nil || *recent.Peak != 2 || recent.Time != 3650 {
		t.Fatal("recent app peaks lost")
	}
	q.Window = 7200
	q.App = ""
	system, _ := inspect(rows, q, nil)
	if *system.Peak != 90 || system.Time != 10 || system.Rows[0].Value != 90 {
		t.Fatal("system spike lost its apps")
	}
}

func TestAveragePinsOnlyValidSamples(t *testing.T) {
	for _, coarse := range []bool{false, true} {
		var h history
		for i := 0; i <= 900; i += 2 {
			s := reading(float64(i), 5)
			s.Drives = []drive{{Name: "ssd"}}
			if i == 0 {
				s.Usage.Latency = ptr(42)
				s.Drives[0].Latency = ptr(32)
				s.GPUs = []gpuFrame{{Usage: gpuUsage{GPU: ptr(87)}}}
			}
			h.add(s)
		}
		if coarse {
			h.add(reading(23000, 1))
		}
		rows := h.rows()
		for _, q := range []request{{Metric: "latency"}, {Metric: "latency", Focus: "latency:ssd"}, {Metric: "gpu"}} {
			q.Window = day
			q.Display = "avg"
			v, _ := inspect(rows, q, nil)
			p := v.Traces[0].Points[0]
			if v.Coarse != coarse || p[0] != 0 || p[2] <= 0 || v.Ranges[0][1] <= 0 {
				t.Fatal("invalid representative for average", q.Metric, p)
			}
			q.Stamp = &p[0]
			pin, _ := inspect(rows, q, nil)
			if !pin.Pinned || pin.Readings[v.Traces[0].ID] != p[2] {
				t.Fatal("pinned unavailable sensor", q.Metric)
			}
		}
	}
}

func TestAverageChoosesNearestValidRetainedFrame(t *testing.T) {
	var h history
	for i := 0; i < 60; i += 2 {
		s := reading(float64(i), 5)
		switch i {
		case 2:
			s.Usage.Latency = ptr(70)
		case 24:
			s.Usage.Latency = ptr(20)
			s.Usage.CPU = 98
		case 58:
			s.Usage.Latency = ptr(10)
		}
		h.add(s)
	}
	h.add(reading(3660, 1))
	v, _ := inspect(h.rows(), request{Metric: "latency", Window: day, Display: "avg"}, nil)
	if v.Traces[0].Points[0][0] != 24 {
		t.Fatal("average selected the wrong retained frame")
	}
}

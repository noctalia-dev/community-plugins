package main

import (
	"encoding/json"
	"testing"
)

func TestPanelReport(t *testing.T) {
	var h history
	for i, cpuLoad := range []float64{98, 10, 80, 40, 5} {
		s := reading(100+2*float64(i), cpuLoad)
		s.Drives = []drive{{Name: "sda", Write: float64(i)}}
		h.add(s)
	}
	decode := func(v view) panelReport {
		t.Helper()
		var r panelReport
		if err := json.Unmarshal([]byte(v.Report), &r); err != nil {
			t.Fatal(err)
		}
		if r.Sample.Time != local(v.Time) || r.From != local(v.Start) || r.To != local(v.End) || r.Mode != v.Mode {
			t.Fatal("copied a different frame")
		}
		return r
	}
	v, _ := inspect(h.rows(), request{Window: 60}, nil)
	r := decode(v)
	if !v.Partial || r.Mode != live || r.Sample.Usage.CPU != 5 || len(r.AtPeak) != 1 || r.AtPeak[0].Value != 98 {
		t.Fatal("live range")
	}
	q := request{Start: ptr(102), End: ptr(106), Metric: "cpu", Mode: busiestPoint}
	v, pin := inspect(h.rows(), q, nil)
	r = decode(v)
	if v.Partial || r.Sample.Time != local(104) || *r.Selection.Peak != 80 || len(r.Apps["cpu"][0].PIDs) != 2 {
		t.Fatal("zoomed peak")
	}
	h.add(reading(110, 100))
	q.Mode, q.Stamp, q.App = manual, &pin.Time, "browser"
	v, _ = inspect(h.rows(), q, pin)
	r = decode(v)
	if r.App != "browser" || *r.AppValue != 80 || r.Sample.Threads[1] != 80 || r.To != local(106) {
		t.Fatal("app at pin")
	}
	q.Metric, q.App, q.Focus, q.Series = "write", "", "write:sda", []string{"write:sda"}
	v, _ = inspect(h.rows(), q, pin)
	r = decode(v)
	if r.Focus != q.Focus || r.Sample.Drives[0].Write != 2 || *r.System[q.Focus].Peak != 3 || *r.Selection.PeakTime != local(106) {
		t.Fatal("drive at pin")
	}
}

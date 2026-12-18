package main

import (
	"math"
	"testing"
	"time"
)

func TestPlotIntervals(t *testing.T) {
	var h history
	for i := 0; i <= 900; i += 2 {
		s := reading(float64(i), 5)
		if i == 556 {
			s.Usage.Up = 1050
			s.Usage.Write = 256e6
			s.Usage.RAM = 8000
		}
		if i == 558 {
			s.Usage.Down = 600
			s.Usage.Read = 230e6
		}
		h.add(s)
	}
	rows := h.rows()
	q := request{Metric: "down", Window: 900}
	net, _ := inspect(rows, q, nil)
	if !net.Grouped || net.Display != "both" || len(net.Traces) != 2 || net.Scale != 1200 {
		t.Fatal("missing secondary network peak", net.Scale)
	}
	idx := -1
	for i, pt := range net.Traces[0].Points {
		if pt[1] == 600 {
			idx = i
		}
	}
	if idx < 0 {
		t.Fatal("lost download peak")
	}
	for _, tc := range []struct {
		metric        string
		first, second float64
	}{{"down", 600, 1050}, {"read", 230e6, 256e6}} {
		q.Metric = tc.metric
		v, _ := inspect(rows, q, nil)
		a, b := v.Traces[0].Points[idx], v.Traces[1].Points[idx]
		if a[0] != 558 || b[0] != 556 || a[1] != tc.first || b[1] != tc.second || a[1] <= a[2] || b[1] <= b[2] {
			t.Fatalf("%s lost independent averages or times: %v %v", tc.metric, a, b)
		}
		if tc.metric == "read" && v.Scale != 300e6 {
			t.Fatal("oversized disk range", v.Scale)
		}
	}
	q.Metric = "ram"
	q.Display = "avg"
	ram, _ := inspect(rows, q, nil)
	pt := ram.Traces[0].Points[idx]
	if ram.plotted(pt) != pt[2] || pt[1] != 8000 || pt[2] >= pt[1] || math.Abs(ram.Means["ram"]-(4096+float64(8000-4096)/451)) > .01 {
		t.Fatal("missing RAM average", pt)
	}
	q.Metric = "up"
	q.SoloNetwork = true
	q.Display = "peak"
	up, _ := inspect(rows, q, nil)
	if len(up.Traces) != 1 || up.plotted(up.Traces[0].Points[idx]) != 1050 {
		t.Fatal("solo upload")
	}
	q.Window = 60
	short, _ := inspect(rows, q, nil)
	if short.Grouped {
		t.Fatal("single samples should not need a selector")
	}
}

func TestScaleModes(t *testing.T) {
	var h history
	h.add(reading(0, 27))
	for _, tc := range []struct {
		axis string
		want float64
	}{{"auto", 30}, {"fixed", 100}, {"log", 30}} {
		v, _ := inspect(h.rows(), request{Axis: tc.axis, Background: "#304152"}, nil)
		if v.Scale != tc.want || v.fraction(0) != 0 || v.fraction(v.Scale) != 1 {
			t.Fatalf("bad %s axis", tc.axis)
		}
		if tc.axis == "log" && v.fraction(0.3) < .3 {
			t.Fatal("log scale lost small changes")
		}
		for i, tick := range v.Ticks {
			if math.Abs(v.fraction(tick)-float64(i)/float64(len(v.Ticks)-1)) > 1e-6 {
				t.Fatal("bad axis tick", tick)
			}
		}
		c := newChart(v, true)
		if c.background.hex() != "#304152" {
			t.Fatal("palette not used")
		}
	}
	v, _ := inspect(h.rows(), request{Metric: "down", Axis: "fixed", FixedMax: 50}, nil)
	if v.Scale != 50 || !v.Clipped {
		t.Fatal("missing overflow warning")
	}
	var hold axisHold
	now := time.Unix(1000, 0)
	v = view{Scale: 300}
	hold.update(&v, now)
	for i, want := range []float64{300, 300, 200, 500} {
		v.Scale = 30
		if i == 3 {
			v.Scale = 500
		}
		hold.update(&v, now.Add(time.Duration(i)*4*time.Second))
		if v.Scale != want {
			t.Fatal("scale changed at the wrong time", i, v.Scale)
		}
	}
}

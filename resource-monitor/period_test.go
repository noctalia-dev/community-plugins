package main

import (
	"slices"
	"testing"
)

func TestPeriodRankingsAcrossGapAndCompaction(t *testing.T) {
	var h history
	for i, stamp := range []float64{1, 4, 900, 902} {
		s := reading(stamp, 10)
		s.Seconds = []float64{1, 3, 2, 2}[i]
		rate := float64((i + 1) * 10)
		s.Apps["browser"][0].Values[write] = rate
		s.Apps["browser"][0].Values[down] = rate
		s.Drives = []drive{{Name: "ssd", Write: rate}}
		s.GroupIO = true
		s.Groups = []groupRate{{groupKey: groupKey{"ssd", "group"}, Write: rate}}
		s.Interfaces = []linkRate{{Name: "wifi", Down: rate, Up: 1}}
		h.add(s)
	}
	raw := h.rows()
	packed := combine(window{combine(raw[:2], &h.codec), combine(raw[2:], &h.codec)}, &h.codec)
	for _, rows := range []window{raw, {packed}} {
		for _, metric := range []string{"write", "down", "write:ssd"} {
			q := request{Window: 1000, Metric: "write", Period: "total", Focus: metric, Series: []string{metric}}
			if metric == "down" {
				q.Metric = "down"
				q.Interface = "wifi"
			}
			v, _ := inspect(rows, q, nil)
			if len(v.Rows) != 1 || v.Rows[0].Value != 210 || len(v.Rows[0].Members) != 0 {
				t.Fatalf("%s total: %+v", metric, v.Rows)
			}
			if metric == "down" && (v.Focus != "down:wifi" || v.Rank != "down" || !slices.Equal(v.Traffic, []float64{210, 8})) {
				t.Fatal("interface totals or system-wide app scope", v.Focus, v.Rank, v.Traffic)
			}
			q.Period = "average"
			v, _ = inspect(rows, q, nil)
			if len(v.Rows) != 1 || v.Rows[0].Value != 25 {
				t.Fatalf("%s average: %+v", metric, v.Rows)
			}
		}
	}
}

func TestAdapterSelectionSurvivesGaps(t *testing.T) {
	var h history
	for i := range 5 {
		s := reading(float64(i*2), 1)
		if i == 1 || i == 3 {
			s.Interfaces = []linkRate{{Name: "vpn", Down: 33, Up: 12, Virtual: true}}
		}
		h.add(s)
	}
	q := request{Window: 10, Metric: "up", Interface: "vpn"}
	v, _ := inspect(h.rows(), q, nil)
	if !slices.Equal(v.Mini["up:vpn"], []float64{-1, 12, -1, 12, -1}) || v.Traces[1].ID != "down:vpn" {
		t.Fatal("missing data appeared as traffic", v.Mini["up:vpn"])
	}
	q.Window = 1
	v, _ = inspect(h.rows(), q, nil)
	if v.HasData || v.Focus != "up:vpn" {
		t.Fatal("silently switched to aggregate traffic")
	}
}

func TestSelectedGPUPeriodAndIdleExpansion(t *testing.T) {
	var h history
	for i := range 3 {
		s := reading(float64(2*i), 0)
		if i != 1 {
			s.GPUs = []gpuFrame{
				{Info: gpuInfo{Index: 0}, Usage: gpuUsage{GPU: ptr(80)}, Apps: applications{"other": {{PID: 10, Values: values{gpu: 80}}}}},
				{Info: gpuInfo{Index: 1}, Usage: gpuUsage{GPU: ptr(12)}, Apps: applications{"render": {{PID: 11, Values: values{gpu: 12}}}}},
			}
		}
		h.add(s)
	}
	index := 1
	v, _ := inspect(h.rows(), request{Metric: "gpu", GPU: &index, Period: "average"}, nil)
	if len(v.Rows) != 1 || v.Rows[0].Name != "render" || v.Rows[0].Value != 12 {
		t.Fatal(v.Rows)
	}
	v, _ = inspect(h.rows(), request{Metric: "cpu", Expanded: "browser"}, nil)
	if len(v.Rows) != 1 || len(v.Rows[0].Members) != 2 || v.Rows[0].Value != 0 {
		t.Fatal(v.Rows)
	}
}

func TestDashPhaseAcrossShortSegments(t *testing.T) {
	c := make(canvas, width*height*4)
	draw := c.path(true)
	for i := 0; i < 32; i++ {
		draw(i, 10, i+1, 10, rgb{255, 255, 255}, 1)
	}
	if c[(10*width+10)*4] == 0 || c[(10*width+19)*4] != 0 || c[(10*width+27)*4] == 0 {
		t.Fatal("dash phase reset at a sample boundary")
	}
}

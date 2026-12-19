package main

import (
	"encoding/json"
	"testing"
	"time"
)

func TestDeviceHistory(t *testing.T) {
	var h history
	reg := gpuRegistry{}
	procs := processes{7: {name: "game"}, 8: {name: "render"}}
	// Same model on two PCI devices. Order changes, a sensor drops out
	// while still reporting process load, then the adapter disappears.
	for i, raw := range []string{
		`[{"pci":"0000:01:00.0","device_name":"Twin","gpu_util":90,"mem_used":500,"processes":[{"pid":7,"gpu_usage":55}]},{"pci":"0000:02:00.0","device_name":"Twin","gpu_util":10,"mem_used":125,"processes":[{"pid":7,"gpu_usage":4}]}]`,
		`[{"pci":"0000:02:00.0","device_name":"Twin","gpu_util":99,"mem_used":700,"encode":80,"processes":[{"pid":8,"gpu_usage":90,"encode":80}]},{"pci":"0000:01:00.0","device_name":"Twin","gpu_util":40,"mem_used":400,"processes":[{"pid":7,"gpu_usage":25}]}]`,
		`[{"pci":"0000:01:00.0","device_name":"Twin","gpu_util":20,"mem_used":300},{"pci":"0000:02:00.0","device_name":"Twin","mem_used":100,"processes":[{"pid":8,"gpu_usage":30}]}]`,
		`[{"pci":"0000:01:00.0","device_name":"Twin","gpu_util":50}]`,
	} {
		var snap snapshot
		if err := json.Unmarshal([]byte(raw), &snap); err != nil {
			t.Fatal(err)
		}
		s := reading(120+2*float64(i), 5)
		s.GPUs = reg.collect(&gpuSample{time.Now(), snap}, 2, procs, nil)
		h.add(s)
	}
	one := 1
	for _, compact := range []bool{false, true} {
		if compact {
			h.add(reading(23000, 1))
		}
		rows := h.rows()
		q := request{Metric: "gpu", Window: day, Mode: busiestPoint}
		v, p := inspect(rows, q, nil)
		if len(v.GPUs) != 2 || *v.SelectedGPU != 0 || v.Time != 120 || *v.Peak != 90 || v.Means[v.Metric] != 50 || v.Rows[0].Value != 55 {
			t.Fatal("first GPU", v.Time, v.Rows)
		}
		q.Mode, q.GPU, q.Stamp = manual, &one, &v.Time
		v, p = inspect(rows, q, p)
		if v.Time != 120 || *v.Usage.GPU != 10 || *v.Usage.VRAM != 125 || v.Rows[0].Value != 4 || v.Means[v.Metric] != 54.5 {
			t.Fatal("switched pin", v.Time, v.Rows)
		}
		q.Mode = busiestPoint
		v, _ = inspect(rows, q, p)
		if v.Time != 122 || *v.Usage.Encode != 80 || v.Rows[0].Name != "render" || v.Rows[0].Value != 90 {
			t.Fatal("GPU peak lost", v.Time, v.Rows)
		}
		var copy panelReport
		if err := json.Unmarshal([]byte(v.Report), &copy); err != nil || *copy.SelectedGPU != one || *copy.System["gpu"].Peak != 99 || copy.Apps["gpu"][0].Name != "render" {
			t.Fatal("copy report", err)
		}
		q.App = "game"
		v, _ = inspect(rows, q, nil)
		if v.Means["app:gpu"] != 2 {
			t.Fatal("app from wrong device", v.Means["app:gpu"])
		}
		r, err := summarize(rows, query{GPU: &one, Metric: "gpu", Since: "24h", Timeline: true, Top: 3})
		if err != nil {
			t.Fatal(err)
		}
		m := r.Metrics["gpu"]
		if m.Current != nil || *m.Peak != 99 || *m.Average != 54.5 || (*m.AppsByAverage)[0].Average != 45 || (*m.AppsAtPeak)[0].PIDs[0] != 8 || *r.SelectedGPU != one {
			t.Fatal("device report", m)
		}
	}
	invalid := 5
	if _, err := summarize(h.rows(), query{GPU: &invalid, Since: "1m"}); err == nil {
		t.Fatal("unknown GPU silently substituted")
	}
}

func TestGPUIdentityWithoutPCI(t *testing.T) {
	reg := gpuRegistry{}
	frames := func(devs ...adapter) []gpuFrame { return reg.collect(&gpuSample{time.Now(), devs}, 2, nil, nil) }
	a, b := adapter{Name: "A"}, adapter{Name: "B"}
	first := frames(a, b, a, adapter{Kind: "NPU"})
	second := frames(a, a, b)
	if len(first) != 3 || second[0].Info.Index != 0 || second[1].Info.Index != 2 || second[2].Info.Index != 1 {
		t.Fatal(first, second)
	}
}

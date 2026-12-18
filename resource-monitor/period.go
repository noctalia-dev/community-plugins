package main

import (
	"cmp"
	"slices"
	"strings"
)

// Rates represent the actual observation interval, not the configured timer.
// Integrate before compacting so gaps (including suspend) contribute no bytes.
type flow struct {
	Metric string `json:"metric"`
	App    string `json:"app,omitempty"`
}
type volume struct {
	flow
	Bytes float64 `json:"bytes"`
}

func (b *block) transfers(add func(flow, float64)) {
	if b.count > 1 {
		for _, v := range b.volumes {
			add(v.flow, v.Bytes)
		}
		return
	}
	for key, s := range b.stats {
		if key == "down" || key == "up" || strings.HasPrefix(key, "down:") || strings.HasPrefix(key, "up:") {
			add(flow{key, ""}, s.sum*b.seconds)
		}
	}
	for _, a := range b.apps {
		for i := down; i <= write; i++ {
			if a.sum[i] > 0 {
				add(flow{appMetrics[i], a.name}, float64(a.sum[i])*b.seconds)
			}
		}
	}
	for _, g := range b.groups {
		if g.Read > 0 {
			add(flow{"read:" + g.Drive, g.Name}, g.Read*b.seconds)
		}
		if g.Write > 0 {
			add(flow{"write:" + g.Drive, g.Name}, g.Write*b.seconds)
		}
	}
}

func (w window) volumes() []volume {
	sums := map[flow]float64{}
	add := func(f flow, n float64) {
		if n > 0 {
			sums[f] += n
		}
	}
	for _, b := range w {
		b.transfers(add)
	}
	out := make([]volume, 0, len(sums))
	for k, n := range sums {
		out = append(out, volume{k, n})
	}
	slices.SortFunc(out, func(a, b volume) int {
		return cmp.Or(strings.Compare(a.Metric, b.Metric), strings.Compare(a.App, b.App))
	})
	return out
}

func (v *view) periodRows(w window, mode string) {
	metric, device, _ := strings.Cut(v.Rank, ":")
	i := slices.Index(appMetrics[:], metric)
	network := metric == "down" || metric == "up"
	if v.App != "" || i < 0 || (mode != "average" && mode != "total") {
		mode = ""
	}
	if mode == "total" && !network && metric != "read" && metric != "write" {
		mode = "average"
	}
	v.Period = mode
	sums := map[string]float64{}
	count := 1
	if mode == "average" {
		if device != "" {
			count = 0
			for _, b := range w {
				count += min(b.coverage, b.stats[v.Rank].count)
				for _, g := range b.groups {
					if g.Drive == device {
						sums[g.Name] += g.value(metric)
					}
				}
			}
		} else {
			var gpuID *int
			count = w.count()
			if gpuMetric(metric) {
				gpuID = v.SelectedGPU
				count = v.measure(w, metric, "").count
			}
			if count > 0 {
				for name, vals := range w.appSums(gpuID) {
					sums[name] = vals[i]
				}
			}
		}
	}
	if network || mode == "total" {
		rx, tx := v.networkKey("down"), v.networkKey("up")
		if network {
			v.Traffic = []float64{0, 0}
		}
		add := func(f flow, n float64) {
			if mode == "total" && f.App != "" && f.Metric == v.Rank {
				sums[f.App] += n
			}
			if network && f.App == v.App {
				switch f.Metric {
				case rx:
					v.Traffic[0] += n
				case tx:
					v.Traffic[1] += n
				}
			}
		}
		for _, b := range w {
			b.transfers(add)
		}
	}
	if mode == "" {
		return
	}
	v.Rows = []ranking{}
	for name, n := range sums {
		if count > 0 && n > 0 {
			v.Rows = append(v.Rows, ranking{Name: name, Value: round(n/float64(count), 1000)})
		}
	}
	sortRows(v.Rows)
}

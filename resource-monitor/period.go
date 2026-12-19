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

func (b *block) transfers(includeApps bool, add func(flow, float64)) {
	if b.count > 1 {
		for _, v := range b.volumes {
			add(v.flow, v.Bytes)
		}
		return
	}
	for key, s := range b.stats {
		metric, _, _ := strings.Cut(key, ":")
		if metric == "down" || metric == "up" || metric == "read" || metric == "write" {
			add(flow{key, ""}, s.sum*b.seconds)
		}
	}
	if !includeApps {
		return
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
		b.transfers(true, add)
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

// A rate belongs to the interval ending at the sample. Clip both edges
// rather than charging the entire first sample to every selected range.
func (w window) transfersBetween(start, end float64, includeApps bool, add func(flow, float64)) {
	for _, b := range w {
		if b.end <= start || b.seconds <= 0 {
			continue
		}
		// Whole summaries already exclude missing intervals. For a clipped
		// summary, prorate only over the observed part of the interval.
		left := b.end - b.seconds
		for _, gap := range b.gaps {
			left -= max(0, gap[1]-gap[0]-float64(b.interval))
		}
		if left >= end {
			break
		}
		fraction := 1.0
		if start > left || end < b.end {
			overlap := min(end, b.end) - max(start, left)
			for _, gap := range b.gaps {
				overlap -= max(0, min(end, gap[1]-float64(b.interval))-max(start, gap[0]))
			}
			if overlap <= 0 {
				continue
			}
			fraction = min(1, overlap/b.seconds)
		}
		b.transfers(includeApps, func(f flow, n float64) { add(f, n*fraction) })
	}
}

func (v *view) periodRows(w, all window, mode string, from, to float64) {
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
	if mode == "average" {
		if device != "" {
			count := 0
			for _, b := range w {
				count += min(b.coverage, b.stats[v.Rank].count)
				for _, g := range b.groups {
					if g.Drive == device {
						sums[g.Name] += g.value(metric)
					}
				}
			}
			for name := range sums {
				sums[name] /= float64(max(1, count))
			}
		} else {
			var gpuID *int
			count := w.count()
			if gpuMetric(metric) {
				gpuID = v.SelectedGPU
				count = v.measure(w, metric, "").count
			}
			var samples networkCounts
			if network {
				samples = w.networkCounts()
			}
			for name, vals := range w.appSums(gpuID) {
				n := count
				if network {
					n = samples.samples(name)
				}
				if n > 0 {
					sums[name] = vals[i] / float64(n)
				}
			}
		}
	}
	if network || mode == "total" || len(v.Lines) > 0 {
		if len(v.Lines) > 0 {
			v.DiskBytes = make(map[string]float64)
		}
		rx, tx := v.networkKey("down"), v.networkKey("up")
		if network {
			v.Traffic = []float64{0, 0}
		}
		add := func(f flow, n float64) {
			if mode == "total" && f.App != "" && f.Metric == v.Rank {
				sums[f.App] += n
			}
			if v.DiskBytes != nil && f.App == "" && (strings.HasPrefix(f.Metric, "read") || strings.HasPrefix(f.Metric, "write")) {
				v.DiskBytes[f.Metric] += n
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
		all.transfersBetween(from, to, mode == "total" || v.App != "", add)
	}
	if mode == "" {
		return
	}
	v.Rows = []ranking{}
	for name, n := range sums {
		if n > 0 {
			v.Rows = append(v.Rows, ranking{Name: name, Value: round(n, 1000)})
		}
	}
	sortRows(v.Rows)
}

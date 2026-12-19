package main

import "slices"

// Every visible trace uses the same intervals. Each series retains its own
// peak timestamp so pinning an upload spike never selects a download peak.
type plotSeries struct {
	ID     string       `json:"id"`
	Color  string       `json:"color"`
	Points [][3]float64 `json:"points"` // pin time, maximum, weighted mean
}

func (v *view) series(groups []window, key string, q request) map[string]statistic {
	totals := make(map[string]statistic)
	v.Background, v.Foreground = q.Background, q.Foreground
	v.Display = q.Display
	if v.Display != "avg" && v.Display != "peak" {
		v.Display = "both"
	}
	add := func(id, color string) { v.Traces = append(v.Traces, plotSeries{ID: id, Color: color}) }
	if len(v.Lines) > 0 && (v.Metric == "read" || v.Metric == "write") {
		for _, focused := range []bool{true, false} {
			for _, line := range v.Lines {
				if line.Enabled && (line.ID == key) == focused {
					add(line.ID, line.Color)
				}
			}
		}
	} else {
		add(key, metricColor(v.Metric, q.Dark))
		if !q.SoloNetwork && (v.Metric == "up" || v.Metric == "down") {
			other := "down"
			if v.Metric == "down" {
				other = "up"
			}
			add(v.networkKey(other), metricColor(other, q.Dark))
		}
	}
	v.Mini = map[string][]float64{}
	v.CoreSeries = make([][]float64, len(v.Cores))
	keys := metrics
	if v.Interface != "" {
		keys = append(slices.Clone(metrics), v.networkKey("up"), v.networkKey("down"))
	}
	if len(v.Lines) > 0 {
		keys = slices.Clone(metrics)
		for _, line := range v.Lines {
			if line.Name != "" {
				keys = append(keys, line.ID)
				if line.Metric == "read" {
					keys = append(keys, "latency:"+line.Name)
				}
			}
		}
	}
	for i, g := range groups {
		gap := i > 0 && g[0].start-groups[i-1].last() > float64(3*v.Interval)
		v.Breaks = append(v.Breaks, gap)
		for _, metric := range keys {
			if p := v.measure(g, metric, ""); p.count > 0 {
				totals[metric] = totals[metric].plus(p)
				if v.Mini[metric] == nil {
					v.Mini[metric] = make([]float64, i, len(groups))
					for j := 0; j < i; j++ {
						v.Mini[metric][j] = -1
					}
				}
				v.Mini[metric] = append(v.Mini[metric], p.peak.value)
			} else if v.Mini[metric] != nil {
				v.Mini[metric] = append(v.Mini[metric], -1)
			}
		}
		for j := range v.CoreSeries {
			var stat statistic
			for _, b := range g {
				if j < len(b.cores) {
					stat = stat.plus(b.cores[j])
				}
			}
			value := -1.0
			if stat.count > 0 {
				value = round(stat.sum/float64(stat.count), 10)
			}
			v.CoreSeries[j] = append(v.CoreSeries[j], value)
		}
		v.Ranges = append(v.Ranges, [2]float64{g[0].start, g.last()})
		v.Grouped = v.Grouped || g.count() > 1
		for j := range v.Traces {
			line := &v.Traces[j]
			stat := v.measure(g, line.ID, v.App)
			point := [3]float64{g.last(), -1, -1}
			if stat.count > 0 {
				stamp := stat.peak.stamp
				// An average has no exact timestamp. Pin a retained sample
				// near the center instead of silently selecting its peak.
				if v.Display == "avg" {
					stamp = v.midpoint(g, line.ID)
				}
				mean := *stat.mean()
				high := stat.peak.value
				if v.AveragesOnly {
					high = mean
				}
				point = [3]float64{stamp, high, mean}
			}
			line.Points = append(line.Points, point)
		}
	}
	if !v.Grouped {
		v.Display = "peak"
	}
	v.Means = make(map[string]float64, len(totals))
	for k, s := range totals {
		v.Means[k] = *s.mean()
	}
	return totals
}

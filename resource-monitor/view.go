package main

import (
	"fmt"
	"slices"
	"strings"

	"resource-monitor/internal/plot"
)

type mode string

const (
	live         mode = "live"
	manual       mode = "manual"
	busiestPoint mode = "peak"
)

type request struct {
	Period, Interface, Expanded string
	Display, Axis               string
	Background, Foreground      string
	SoloNetwork                 bool
	FixedMax                    float64
	GPU                         *int
	Metric, App, Rank           string
	Mode                        mode
	Window                      float64
	Start, End, Stamp           *float64
	Focus                       string
	Series                      []string
	Dark                        bool
	Token                       int
	Closed                      bool
}

type view struct {
	Period    string   `json:"period"`
	Interface string   `json:"interface"`
	Links     []string `json:"links,omitempty"`
	PlotSize  [2]int   `json:"plotSize"`
	gpuSelection
	Traffic   []float64          `json:"traffic,omitempty"`
	Rank      string             `json:"rank"`
	Readings  map[string]float64 `json:"readings"`
	Report    string             `json:"report,omitempty"`
	Partial   bool               `json:"partial,omitempty"`
	Snapped   bool               `json:"snapped,omitempty"`
	DiskBytes map[string]float64 `json:"diskBytes,omitempty"`
	hardware
	Time                   float64              `json:"time"`
	Start                  float64              `json:"start"`
	End                    float64              `json:"end"`
	Latest                 float64              `json:"latest"`
	Token                  int                  `json:"token"`
	Empty                  bool                 `json:"empty,omitempty"`
	Mode                   mode                 `json:"mode"`
	Pinned                 bool                 `json:"pinned"`
	Metric                 string               `json:"metric"`
	App                    string               `json:"app"`
	Rows                   []ranking            `json:"rows"`
	AppValue               float64              `json:"-"`
	Scale                  float64              `json:"scale"`
	Peak                   *float64             `json:"peak,omitempty"`
	HasData                bool                 `json:"hasData"`
	Coarse                 bool                 `json:"-"`
	AveragesOnly           bool                 `json:"averagesOnly,omitempty"`
	Traces                 []plotSeries         `json:"traces"`
	Ranges                 [][2]float64         `json:"ranges"`
	Means                  map[string]float64   `json:"means"`
	Grouped                bool                 `json:"grouped"`
	Display                string               `json:"display"`
	Axis                   string               `json:"axis"`
	Knee                   float64              `json:"knee"`
	Ticks                  []float64            `json:"ticks"`
	Clipped                bool                 `json:"clipped"`
	Background, Foreground string               `json:"-"`
	Breaks                 []bool               `json:"breaks"`
	Mini                   map[string][]float64 `json:"mini"`
	CoreSeries             [][]float64          `json:"coreSeries"`
	Lines                  []diskLine           `json:"lines,omitempty"`
	Focus                  string               `json:"focus,omitempty"`
}

func (q request) bounds(all window) (float64, float64) {
	end := all.last()
	if q.End != nil {
		end = min(end, *q.End)
	}
	width := q.Window
	if width <= 0 {
		width = 300
	}
	start := end - min(width, day)
	if q.Start != nil {
		start = *q.Start
	}
	return max(start, end-day), end
}

func (q request) selectSample(rows window, stat statistic, pin *sample) (mode, sample) {
	stamp := rows.last()
	selected := q.Mode
	if selected == "" {
		selected = live
		if q.Stamp != nil || q.Start != nil {
			selected = manual
		}
	}
	switch selected {
	case live:
		return live, rows.nearest(stamp)
	case busiestPoint:
		if stat.count > 0 {
			return busiestPoint, rows.nearest(stat.peak.stamp)
		}
	}
	if q.Stamp != nil && *q.Stamp >= rows[0].start && *q.Stamp <= rows.last() {
		stamp = *q.Stamp
	}
	if pin != nil && pin.Time == stamp {
		return manual, *pin
	}
	return manual, rows.nearest(stamp)
}

// An old interval only retains its summary and peak frames. Widen
// a zoom to whole summaries instead of treating peaks as raw samples.
func (all window) summaryBounds(from, to float64) (float64, float64) {
	for _, b := range all {
		if b.count == 1 || b.end < from || b.start > to {
			continue
		}
		if slices.ContainsFunc(b.gaps, func(gap [2]float64) bool { return from > gap[0] && to < gap[1] }) {
			continue
		}
		if from > b.start {
			from = b.start
		}
		if to < b.end {
			to = b.end
		}
	}
	return from, to
}

// The same window, selected frame and effective series feed every card,
// graph and process row. Only a manual pin may reuse a previous snapshot.
func inspect(all window, q request, pin *sample) (view, *sample) {
	if len(all) == 0 {
		return view{Empty: true, Token: q.Token}, nil
	}
	from, to := q.bounds(all)
	snapped := false
	if q.Start != nil {
		start, end := all.summaryBounds(from, to)
		snapped = start != from || end != to
		from, to = start, end
	}
	rows := all.between(from, to)
	if len(rows) == 0 {
		return view{Empty: true, Token: q.Token}, nil
	}
	v := view{PlotSize: [2]int{plotWidth, plotHeight}, gpuSelection: all.selectGPU(q.GPU), Start: rows[0].start, End: rows.last(), Latest: all.last(), Token: q.Token}
	key := v.resolve(rows, all, q)
	v.Coarse = rows.count() > len(rows)
	v.AveragesOnly = v.App != "" && v.Coarse
	selected := v.measure(rows, key, v.App)
	v.HasData = selected.count > 0
	if v.AveragesOnly {
		q.Display = "avg"
		if q.Mode == busiestPoint {
			// Zoom normally pins a spike. Summarized app history has no
			// exact spike, so anchor the zoom on a retained reading.
			stamp := v.midpoint(rows, key)
			q.Mode, q.Stamp = manual, &stamp
		}
	} else if v.HasData {
		v.Peak = &selected.peak.value
	}
	mode, raw := q.selectSample(rows, selected, pin)
	chosen := v.project(raw)
	v.setSnapshot(mode, chosen, q.Expanded)
	groups := rows.buckets(v.Start, v.End)
	totals := v.series(groups, key, q)
	v.appCards(rows, groups, chosen)
	v.Snapped = snapped
	v.periodRows(rows, all, q.Period, from, to)
	v.setScale(q)
	v.diskReadings()
	v.Partial = q.Start == nil && v.End-all[0].start+float64(v.Interval) < q.Window
	v.Report = v.reportJSON(rows, chosen, selected, totals)
	if v.Pinned {
		return v, &chosen
	}
	return v, nil
}

func (v view) networkKey(metric string) string {
	if v.Interface != "" {
		return metric + ":" + v.Interface
	}
	return metric
}

func (v *view) resolve(rows, all window, q request) string {
	if !slices.Contains(metrics[:], q.Metric) {
		q.Metric = "cpu"
	}
	v.Metric, v.App = q.Metric, q.App
	key := v.Metric
	if key == "read" || key == "write" || key == "latency" || key == "ioPressure" {
		if q.App == "" {
			v.Lines, v.Focus = diskLines(rows, q)
			key = v.Focus
			v.Metric, _, _ = strings.Cut(key, ":")
		} else if strings.HasPrefix(q.Focus, key+":") && (key == "read" || key == "write") {
			key = q.Focus
			v.Focus = key
		}
	}
	if (key == "up" || key == "down") && q.App == "" {
		// Include adapters which have since disappeared but are still retained in history.
		links := map[string]bool{}
		for _, b := range all {
			for k := range b.stats {
				if name, ok := strings.CutPrefix(k, "down:"); ok {
					links[name] = true
				}
			}
		}
		for name := range links {
			v.Links = append(v.Links, name)
		}
		slices.Sort(v.Links)
		if links[q.Interface] {
			v.Interface = q.Interface
			v.Focus = v.networkKey(key)
		}
		v.Rank = key // ss cannot attribute TCP traffic to an interface.
		return v.networkKey(key)
	}
	v.Rank = rankingKey(key, q.Rank)
	if q.App != "" && key != v.Rank {
		v.App = ""
	}
	return key
}

func (v *view) setSnapshot(selected mode, chosen sample, expanded string) {
	v.Mode, v.Pinned = selected, selected != live
	v.hardware, v.Time = chosen.hardware, chosen.Time
	v.Readings = chosen.readings()
	for _, frame := range chosen.GPUs {
		if frame.Usage.GPU != nil {
			v.Readings[fmt.Sprintf("gpu:%d", frame.Info.Index)] = *frame.Usage.GPU
		}
	}
	v.Rows = chosen.rankings(v.Rank, v.App)
	// An expanded app stays open while idle. Never keep exited processes.
	if expanded != "" && v.App == "" && selected == live {
		if idle := chosen.rankings(v.Rank, expanded); len(idle) > 0 && idle[0].Value == 0 {
			v.Rows = append(v.Rows, idle[0])
		}
	}
	if len(v.Rows) > 0 {
		v.AppValue = v.Rows[0].Value
	}
}

func (v *view) appCards(rows window, groups []window, chosen sample) {
	if v.App == "" {
		return
	}
	// The sidebar stays system-wide when drilling into a process or group.
	for _, metric := range appMetrics {
		id := metric
		if _, dev, scoped := strings.Cut(v.Focus, ":"); scoped {
			if metric != "read" && metric != "write" {
				continue
			}
			id += ":" + dev
		}
		if v.Mini[metric] == nil {
			continue
		}
		name := "app:" + id
		if mean := v.measure(rows, id, v.App).mean(); mean != nil {
			v.Means[name] = *mean
		}
		for _, group := range groups {
			stat := v.measure(group, id, v.App)
			value := stat.peak.value
			if stat.count == 0 {
				value = -1
			}
			if v.AveragesOnly && stat.count > 0 {
				value = *stat.mean()
			}
			v.Mini[name] = append(v.Mini[name], value)
		}
		value := 0.0
		if ranks := chosen.rankings(id, v.App); len(ranks) > 0 {
			value = ranks[0].Value
		}
		if _, available := v.Readings[id]; available {
			v.Readings[name] = value
		}
	}
}

// System pressure and request latency have no per-process breakdown.
// Label the related ranking explicitly, including the selected drive.
func rankingKey(key, direction string) string {
	metric, device, _ := strings.Cut(key, ":")
	switch metric {
	case "cpuPressure":
		return "cpu"
	case "memoryPressure":
		return "ram"
	case "ioPressure", "latency":
		if direction != "read" {
			direction = "write"
		}
		if device != "" {
			return direction + ":" + device
		}
		return direction
	}
	return key
}

type diskLine struct {
	Enabled bool     `json:"enabled"`
	ID      string   `json:"id"`
	Name    string   `json:"name"`
	Metric  string   `json:"metric"`
	Color   string   `json:"color"`
	Value   *float64 `json:"value"`
	Bytes   *uint64  `json:"bytes"`
}

func diskLines(rows window, q request) ([]diskLine, string) {
	palette := []plot.Color{
		{128, 186, 255}, {92, 222, 203}, {183, 160, 255}, {255, 146, 153}, {222, 209, 111}, {126, 216, 255}, {235, 158, 231},
	}
	names := []string{""}
	for _, b := range rows {
		for k := range b.stats {
			if name, ok := strings.CutPrefix(k, "read:"); ok && !slices.Contains(names, name) {
				names = append(names, name)
			}
		}
	}
	slices.Sort(names)
	var lines []diskLine
	var focus string
	if q.Focus == "" {
		q.Focus = q.Metric
	}
	for index, name := range names {
		for _, metric := range []string{"read", "write"} {
			key := metric
			if name != "" {
				key += ":" + name
			}
			ink := palette[index%len(palette)]
			if metric == "write" {
				if index == 0 {
					ink = plot.Color{255, 180, 92}
				} else {
					ink = plot.Mix(ink, plot.Color{255, 255, 255}, .35)
				}
			}
			if !q.Dark {
				ink = plot.Mix(plot.Color{}, ink, 0.55)
			}
			line := diskLine{ID: key, Metric: metric, Name: name, Color: ink.Hex()}
			if slices.Contains(q.Series, key) {
				line.Enabled = true
				if q.Metric == "latency" || q.Metric == "ioPressure" {
					lines = append(lines, line)
					continue
				}
				if focus == "" || key == q.Focus {
					focus = key
				}
			}
			lines = append(lines, line)
		}
	}
	if q.Metric == "ioPressure" {
		return lines, q.Metric
	}
	if q.Metric == "latency" {
		_, name, _ := strings.Cut(q.Focus, ":")
		if name != "" && slices.Contains(names, name) {
			return lines, "latency:" + name
		}
		return lines, "latency"
	}
	if focus == "" {
		lines[0].Enabled = true
		lines[1].Enabled = true
		focus = q.Metric
	}
	return lines, focus
}

func (v *view) diskReadings() {
	if len(v.Lines) == 0 {
		return
	}
	devices := map[string]drive{}
	total := drive{Read: v.Usage.Read, Write: v.Usage.Write}
	for _, d := range v.Drives {
		total.ReadBytes += d.ReadBytes
		total.Written += d.Written
		devices[d.Name] = d
	}
	devices[""] = total
	for i := range v.Lines {
		line := &v.Lines[i]
		d, ok := devices[line.Name]
		if !ok {
			continue
		}
		if line.Metric == "read" {
			line.Value, line.Bytes = &d.Read, &d.ReadBytes
		} else {
			line.Value, line.Bytes = &d.Write, &d.Written
		}
	}
}

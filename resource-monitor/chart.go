package main

import (
	"cmp"
	"strings"

	"resource-monitor/internal/plot"
)

const plotWidth, plotHeight = 520, 154

// Render at 2x for crisp lines at fractional desktop scales.
const width, height = 2 * plotWidth, 2 * plotHeight

// Translate Resource Monitor's time buckets into drawing instructions.
// The renderer never needs the snapshot, metric IDs or application list.
func newChart(v view, dark bool) *plot.Chart {
	bg, fg, pin := plot.Color{242, 242, 242}, plot.Color{30, 30, 30}, plot.Color{149, 66, 0}
	if dark {
		bg, fg, pin = plot.Color{31, 31, 31}, plot.Color{230, 230, 230}, plot.Color{255, 211, 138}
	}
	spec := plot.Spec{
		Width: width, Height: height,
		Start: v.Start, End: v.End,
		Axis: plot.Axis{Scale: v.Scale, Knee: v.Knee},
		Rows: len(v.Ticks) - 1, Columns: 4,
		Background: plot.ParseColor(v.Background, bg),
		Foreground: plot.ParseColor(v.Foreground, fg),
		Pin:        pin,
		Series:     make([]plot.Series, len(v.Traces)),
	}
	for i, t := range v.Traces {
		metric, _, _ := strings.Cut(t.ID, ":")
		line := plot.Series{
			Color:  plot.ParseColor(t.Color, spec.Foreground),
			Dashed: metric == "up" || metric == "write",
			Points: make([]plot.Point, len(t.Points)),
		}
		if len(t.Points) == 1 && v.Grouped {
			// One summary has a mean over the entire interval and a timestamped peak.
			switch v.Display {
			case "avg":
				line.Style = plot.Level
			case "peak":
				line.Style = plot.Dot
			case "both":
				line.Style = plot.LevelAndDot
			}
		} else if v.Display == "both" {
			line.Style = plot.Band
		}
		for j, p := range t.Points {
			line.Points[j] = plot.Point{
				X: p[0], Y: v.plotted(p), Low: p[2],
				Missing: p[1] < 0, Break: v.Breaks[j],
			}
		}
		spec.Series[i] = line
	}
	if v.Pinned {
		spec.Marker = &plot.Marker{X: v.Time}
		if v.Display != "avg" {
			spec.Marker.Y = v.pinnedValue()
		}
	}
	return plot.New(spec)
}

func (v *view) pinnedValue() *float64 {
	if v.App != "" {
		value := v.AppValue
		return &value
	}
	key := cmp.Or(v.Focus, v.Metric)
	value, ok := (sample{hardware: v.hardware}).readings()[key]
	if !ok {
		return nil
	}
	return &value
}

func metricColor(key string, dark bool) string {
	var c plot.Color
	switch {
	case key == "ram" || key == "swap":
		c = plot.Color{187, 154, 247}
	case gpuMetric(key):
		c = plot.Color{247, 168, 184}
	case strings.HasSuffix(key, "Pressure"):
		c = plot.Color{196, 160, 252}
	case key == "latency":
		c = plot.Color{111, 209, 243}
	case key == "read" || key == "write":
		c = plot.Color{255, 176, 90}
	case key == "down":
		c = plot.Color{158, 206, 106}
	case key == "up":
		c = plot.Color{120, 196, 255}
	default:
		c = plot.Color{130, 170, 255}
	}
	if !dark {
		c = plot.Mix(plot.Color{}, c, 0.55)
	}
	return c.Hex()
}

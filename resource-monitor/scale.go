package main

import (
	"time"

	"resource-monitor/internal/plot"
)

func (v view) roundLimit(top float64) float64 {
	unit := 1.0
	if v.Metric == "ram" || v.Metric == "vram" || v.Metric == "swap" {
		if top >= 1<<30 {
			unit = 1 << 30
		} else if top >= 1<<20 || top == 0 {
			unit = 1 << 20
		}
	}
	return plot.RoundUp(top/unit) * unit
}

func (v view) capacity() float64 {
	switch v.Metric {
	case "ram":
		return v.Usage.RAMTotal
	case "swap":
		return v.Usage.SwapTotal
	case "vram":
		if v.Usage.VRAMTotal != nil {
			return *v.Usage.VRAMTotal
		}
	case "cpu", "gpu", "encode", "decode", "video", "cpuPressure", "ioPressure", "memoryPressure":
		return 100
	}
	return 0
}

// Auto and log share the same upper bound. Fixed uses physical capacity
// where one exists, otherwise the range captured when Fixed was selected.
func (v *view) setScale(q request) {
	v.Axis = q.Axis
	if v.Axis != "fixed" && v.Axis != "log" {
		v.Axis = "auto"
	}
	var top float64
	for _, line := range v.Traces {
		for _, point := range line.Points {
			top = max(top, v.plotted(point))
		}
	}
	cap := v.capacity()
	limit := v.roundLimit(top)
	if cap > 0 {
		limit = min(limit, cap)
	}
	if v.Axis == "fixed" {
		if cap > 0 {
			limit = cap
		} else if q.FixedMax > 0 {
			limit = q.FixedMax
		}
	}
	v.Clipped = v.Axis == "fixed" && top > limit
	if v.Axis != "fixed" {
		limit = max(limit, top)
	}
	v.setTicks(limit)
}

func (v *view) setTicks(limit float64) {
	v.Scale, v.Knee = limit, 0
	if v.Axis == "log" {
		v.Knee = limit / 1000
	}
	div := 1.0
	if v.Metric == "ram" || v.Metric == "swap" || v.Metric == "vram" {
		div = 1 << 20
		if limit >= 1<<30 {
			div = 1 << 30
		}
	}
	axis := plot.Axis{Scale: limit, Knee: v.Knee}
	v.Ticks = axis.Ticks(div)
}
func (v view) plotted(p [3]float64) float64 {
	if v.Display == "avg" {
		return p[2]
	}
	return p[1]
}

// Grow immediately. After a spike leaves the window, wait for a stable
// lower range and step down instead of bouncing on every update.
type axisHold struct {
	limit float64
	since time.Time
}

func (h *axisHold) update(v *view, now time.Time) {
	if v.Axis == "fixed" || v.Pinned || v.Scale >= h.limit {
		h.limit = v.Scale
		h.since = time.Time{}
		return
	}
	if h.since.IsZero() {
		h.since = now
	}
	if now.Sub(h.since) >= 8*time.Second {
		h.limit = max(v.Scale, v.roundLimit(h.limit*0.55))
		h.since = now.Add(-6 * time.Second)
	}
	v.setTicks(h.limit)
}

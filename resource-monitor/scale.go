package main

import (
	"math"
	"strings"
	"time"
)

// Auto and log share the same upper bound. Fixed uses physical capacity
// where one exists, otherwise the range captured when Fixed was selected.
func axisLimit(peak float64) float64 {
	if peak <= 0 {
		return 1
	}
	unit := math.Pow(10, math.Floor(math.Log10(peak)))
	for _, step := range []float64{1, 1.2, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10} {
		if step*unit >= peak {
			return step * unit
		}
	}
	return peak
}

func (v view) roundLimit(top float64) float64 {
	unit := 1.0
	if v.Metric == "ram" || v.Metric == "vram" || v.Metric == "swap" {
		if top >= 1<<30 {
			unit = 1 << 30
		} else if top >= 1<<20 || top == 0 {
			unit = 1 << 20
		}
	}
	return axisLimit(top/unit) * unit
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
	v.Scale = limit
	v.Knee = 0
	if v.Axis == "log" {
		// A soft log includes zero and is nearly linear near idle.
		v.Knee = limit / 1000
	}
	v.Ticks = nil
	steps := 4
	if v.Knee == 0 {
		unit := limit
		if v.Metric == "ram" || v.Metric == "vram" || v.Metric == "swap" {
			if limit >= 1<<30 {
				unit /= 1 << 30
			} else {
				unit /= 1 << 20
			}
		}
		lead := unit / math.Pow(10, math.Floor(math.Log10(unit)))
		if math.Abs(lead-3) < .001 || math.Abs(lead-1.5) < .001 || math.Abs(lead-6) < .001 {
			steps = 3
		}
		if math.Abs(lead-2.5) < .001 {
			steps = 5
		}
	}
	for i := 0; i <= steps; i++ {
		f := float64(i) / float64(steps)
		if v.Knee > 0 {
			f = math.Expm1(f*math.Log1p(limit/v.Knee)) * v.Knee / limit
		}
		v.Ticks = append(v.Ticks, f*limit)
	}
}

func (v view) fraction(n float64) float64 {
	if v.Knee > 0 {
		return math.Log1p(n/v.Knee) / math.Log1p(v.Scale/v.Knee)
	}
	return n / v.Scale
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

func metricColor(key string, dark bool) string {
	var c rgb
	switch {
	case key == "ram" || key == "swap":
		c = rgb{187, 154, 247}
	case gpuMetric(key):
		c = rgb{247, 168, 184}
	case strings.HasSuffix(key, "Pressure"):
		c = rgb{196, 160, 252}
	case key == "latency":
		c = rgb{111, 209, 243}
	case key == "read" || key == "write":
		c = rgb{255, 176, 90}
	case key == "down":
		c = rgb{158, 206, 106}
	case key == "up":
		c = rgb{120, 196, 255}
	default:
		c = rgb{130, 170, 255}
	}
	if !dark {
		c = mix(rgb{}, c, 0.55)
	}
	return c.hex()
}

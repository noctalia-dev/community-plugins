package main

import (
	"cmp"
	"fmt"
	"math"
	"strconv"
	"strings"
)

const plotWidth, plotHeight = 520, 154
const width, height = 2 * plotWidth, 2 * plotHeight

type rgb [3]byte
type canvas []byte
type cursor struct {
	anchor, x float64
	index     int
}

func mix(a, b rgb, f float64) rgb {
	for i, c := range a {
		a[i] = byte(math.Round(float64(c)*(1-f) + float64(b[i])*f))
	}
	return a
}

func (v view) column(stamp float64) int {
	if v.End <= v.Start {
		return width - 1
	}
	return max(0, min(width-1, int(math.Round((stamp-v.Start)*(width-1)/(v.End-v.Start)))))
}

func (v view) y(value float64) int {
	return int(math.Round((height-4)*(1-min(1, v.fraction(value))))) + 2
}

func (c canvas) set(x, y int, ink rgb) {
	i := (y*width + x) * 4
	p := c[i : i+4]
	p[0], p[1], p[2], p[3] = ink[0], ink[1], ink[2], 255
}

func (c canvas) stroke(y, left, right int, ink rgb) {
	if y < 0 || y >= height {
		return
	}
	for x := max(0, left); x < min(right, width); x++ {
		c.set(x, y, ink)
	}
}

func (c canvas) dot(x, y, r int, ink rgb) {
	for dy := -r; dy <= r; dy++ {
		half := int(math.Round(math.Sqrt(float64(r*r - dy*dy))))
		c.stroke(y+dy, x-half, x+half+1, ink)
	}
}

func (ink rgb) hex() string { return fmt.Sprintf("#%02x%02x%02x", ink[0], ink[1], ink[2]) }
func parseColor(s string, fallback rgb) rgb {
	if len(s) != 7 || s[0] != '#' {
		return fallback
	}
	n, err := strconv.ParseUint(s[1:], 16, 24)
	if err != nil {
		return fallback
	}
	return rgb{byte(n >> 16), byte(n >> 8), byte(n)}
}

type chart struct {
	v                           view
	background, foreground, pin rgb
	base                        canvas
}

func (c canvas) blend(x, y int, ink rgb, opacity float64) {
	if x < 0 || y < 0 || x >= width || y >= height {
		return
	}
	i := (y*width + x) * 4
	c.set(x, y, mix(rgb(c[i:i+3]), ink, opacity))
}

// Sample the edge of a constant-width stroke along its longer axis.
// The 2x stream also keeps thin lines legible at fractional desktop scales.
func (c canvas) line(x, y, u, v int, ink rgb, r float64) {
	steep := abs(v-y) > abs(u-x)
	if steep {
		x, y, u, v = y, x, v, u
	}
	if x > u {
		x, u, y, v = u, x, v, y
	}
	slope := float64(v-y) / float64(max(1, u-x))
	r *= math.Sqrt(1 + slope*slope)
	for col := x; col <= u; col++ {
		row := float64(y) + float64(col-x)*slope
		for j := int(row - r); j <= int(row+r+1); j++ {
			alpha := min(1, r+.5-math.Abs(float64(j)-row))
			if alpha <= 0 {
				continue
			}
			if steep {
				c.blend(j, col, ink, alpha)
			} else {
				c.blend(col, j, ink, alpha)
			}
		}
	}
}
func abs(n int) int {
	if n < 0 {
		return -n
	}
	return n
}

// Keep the dash phase continuous across samples, including steep segments.
func (c canvas) path(dashed bool) func(int, int, int, int, rgb, float64) {
	if !dashed {
		return c.line
	}
	phase := 0.0
	return func(x, y, u, v int, ink rgb, r float64) {
		dx, dy := float64(u-x), float64(v-y)
		length := math.Hypot(dx, dy)
		const period = 23
		point := func(start int, delta, d float64) int { return start + int(math.Round(delta*d/length)) }
		for a := -phase; a < length; a += period {
			l, h := max(0, a), min(length, a+15)
			if h > l {
				c.line(point(x, dx, l), point(y, dy, l), point(x, dx, h), point(y, dy, h), ink, r)
			}
		}
		phase = math.Mod(phase+length, period)
	}
}

func (p *chart) draw(t plotSeries, primary bool) {
	metric, _, _ := strings.Cut(t.ID, ":")
	dashed := metric == "up" || metric == "write"
	mainLine, peakLine := p.base.path(dashed), p.base.path(dashed)
	ink := parseColor(t.Color, p.foreground)
	weight := 1.6
	if primary {
		weight = 2.1
	}
	lastX, lastY, lastAvg := -1, 0, 0
	for i, pt := range t.Points {
		if pt[1] < 0 {
			lastX = -1
			continue
		}
		x, y, avg := p.v.column(pt[0]), p.v.y(p.v.plotted(pt)), p.v.y(pt[2])
		if len(t.Points) == 1 && p.v.Grouped {
			// A single summary has an interval mean and a timestamped peak.
			if p.v.Display != "peak" {
				mainLine(0, avg, width-1, avg, ink, weight)
			}
			if p.v.Display != "avg" {
				p.base.dot(x, y, 5, ink)
			}
			return
		}
		if lastX < 0 || p.v.Breaks[i] {
			lastX, lastY, lastAvg = x, y, avg
			p.base.dot(x, y, 2, ink)
		}
		if p.v.Display == "both" || len(p.v.Traces) == 1 {
			for col := lastX; col < x; col++ {
				top := lastY + (y-lastY)*(col-lastX)/(x-lastX)
				bottom := lastAvg + (avg-lastAvg)*(col-lastX)/(x-lastX)
				if p.v.Display == "both" {
					for j := top; j < bottom; j++ {
						p.base.blend(col, j, ink, .29)
					}
				} else {
					bottom = top
				}
				if len(p.v.Traces) == 1 {
					for j := bottom; j < height; j++ {
						p.base.blend(col, j, ink, .09)
					}
				}
			}
		}
		if p.v.Display == "both" {
			peakLine(lastX, lastY, x, y, mix(p.background, ink, .68), 1.1)
			mainLine(lastX, lastAvg, x, avg, ink, weight)
		} else {
			mainLine(lastX, lastY, x, y, ink, weight)
		}
		lastX, lastY, lastAvg = x, y, avg
	}
	// Mark a few well-separated local maxima, always including the largest.
	marked := []int{}
	for len(marked) < 4 && (primary || len(marked) == 0) {
		best := -1
		for i, pt := range t.Points {
			n := p.v.plotted(pt)
			if (!primary && n < p.v.Scale*.43) || n <= 0 || (best >= 0 && n <= p.v.plotted(t.Points[best])) {
				continue
			}
			if len(marked) > 0 && (n < p.v.Scale*.43 || i == 0 || i == len(t.Points)-1 || n <= 1.08*max(p.v.plotted(t.Points[i-1]), p.v.plotted(t.Points[i+1]))) {
				continue
			}
			far := true
			for _, x := range marked {
				if abs(p.v.column(pt[0])-x) < width/10 {
					far = false
				}
			}
			if far {
				best = i
			}
		}
		if best < 0 {
			break
		}
		pt := t.Points[best]
		x, y := p.v.column(pt[0]), p.v.y(p.v.plotted(pt))
		p.base.dot(x, y, 7, p.background)
		p.base.dot(x, y, 5, ink)
		marked = append(marked, x)
	}
}

func newChart(v view, dark bool) *chart {
	p := &chart{v: v, base: make(canvas, width*height*4)}
	if dark {
		p.background, p.foreground, p.pin = rgb{31, 31, 31}, rgb{230, 230, 230}, rgb{255, 211, 138}
	} else {
		p.background, p.foreground, p.pin = rgb{242, 242, 242}, rgb{30, 30, 30}, rgb{149, 66, 0}
	}
	p.background = parseColor(v.Background, p.background)
	p.foreground = parseColor(v.Foreground, p.foreground)
	for y := 0; y < height; y++ {
		p.base.stroke(y, 0, width, p.background)
	}
	grid := mix(p.background, p.foreground, .16)
	for i := range v.Ticks {
		y := i * (height - 1) / (len(v.Ticks) - 1)
		for x := 0; x < width; x += 14 {
			p.base.stroke(y, x, x+7, grid)
		}
	}
	for i := 1; i < 4; i++ {
		for j := 0; j < height; j += 12 {
			for k := j; k < min(height, j+5); k++ {
				p.base.set(i*width/4, k, grid)
			}
		}
	}
	for i := len(v.Traces) - 1; i >= 0; i-- {
		p.draw(v.Traces[i], i == 0)
	}
	return p
}

func (p *chart) hover(c canvas, pos cursor) {
	left, right := int(pos.anchor*(width-1)), int(pos.x*(width-1))
	if left > right {
		left, right = right, left
	}
	if math.Abs(pos.anchor-pos.x) > 0.006 {
		tint := 22
		if p.foreground[0] < 128 {
			tint = -22
		}
		for y := 0; y < height; y++ {
			for x := left; x < right; x++ {
				off := (y*width + x) * 4
				for i := off; i < off+3; i++ {
					c[i] = byte(min(255, max(0, int(c[i])+tint)))
				}
			}
		}
	}
	x := max(1, int(math.Round(pos.x*(width-1))))
	preview := mix(p.background, p.foreground, 0.65)
	for y := 0; y < height; y++ {
		if y%16 < 9 {
			c.stroke(y, x-1, x+1, preview)
		}
	}
	for _, line := range p.v.Traces {
		if pos.index < 1 || pos.index > len(line.Points) {
			continue
		}
		pt := line.Points[pos.index-1]
		if pt[1] < 0 {
			continue
		}
		color := parseColor(line.Color, p.foreground)
		mark := func(n float64) {
			x, y := p.v.column(pt[0]), p.v.y(n)
			c.dot(x, y, 8, p.background)
			c.dot(x, y, 6, color)
			c.dot(x, y, 3, p.background)
		}
		mark(p.v.plotted(pt))
		if p.v.Display == "both" {
			mark(pt[2])
		}
	}
}

func (v view) pinnedValue() (float64, bool) {
	if v.App != "" {
		return v.AppValue, true
	}
	key := cmp.Or(v.Focus, v.Metric)
	value, ok := (sample{hardware: v.hardware}).readings()[key]
	return value, ok
}

// Copy the static plot directly into the shared buffer and add transient
// markers there. Hover and drag never change the pinned snapshot.
func (p *chart) render(dst canvas, pos *cursor) {
	copy(dst, p.base)
	if pos != nil {
		p.hover(dst, *pos)
	}
	v := p.v
	if !v.Pinned || v.Time < v.Start || v.Time > v.End {
		return
	}
	x := min(width-3, max(2, v.column(v.Time)))
	for y := 0; y < height; y++ {
		w := max(2, 10-y)
		dst.stroke(y, x-w, x+w, p.pin)
	}
	if value, ok := v.pinnedValue(); ok && value <= v.Scale && v.Display != "avg" {
		y := v.y(value)
		dst.dot(x, y, 12, p.background)
		dst.dot(x, y, 9, p.pin)
		dst.dot(x, y, 4, p.background)
	}
}

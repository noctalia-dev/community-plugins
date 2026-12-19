// Package plot draws time series into RGBA buffers. A chart caches the
// static layer so pointer motion only redraws the interaction overlay.
package plot

import "math"

// X is a timestamp. Y and Low are nonnegative values in data units.
// Break disconnects the preceding segment without dropping this point.
type Point struct {
	X, Y, Low      float64
	Missing, Break bool
}

type Style uint8

const (
	Line Style = iota
	Band       // fill between Low and Y
	// A single interval can show a level across its span, a point, or both.
	Level
	Dot
	LevelAndDot
)

type Series struct {
	Points []Point
	Color  Color
	Dashed bool
	Style  Style
}

type Marker struct {
	X float64
	Y *float64 // nil draws only the vertical line
}

// Anchor and X are normalized horizontal positions. Index is the shared
// one-based interval index, or zero when no point is under the pointer.
type Cursor struct {
	Anchor, X float64
	Index     int
}

// Spec describes one time range and its presentation in pixels.
type Spec struct {
	Width, Height int
	Start, End    float64
	Axis
	Rows, Columns               int
	Background, Foreground, Pin Color
	Series                      []Series // primary first
	Marker                      *Marker
}

type Chart struct {
	Spec
	base canvas
}

func (v *Spec) Column(stamp float64) int {
	if v.End <= v.Start {
		return v.Width - 1
	}
	return max(0, min(v.Width-1, int(math.Round((stamp-v.Start)*float64(v.Width-1)/(v.End-v.Start)))))
}

func (v *Spec) y(value float64) int {
	return int(math.Round(float64(v.Height-4)*(1-min(1, v.Fraction(value))))) + 2
}

func (p *Chart) draw(t Series, primary bool) {
	mainLine, contour := p.base.path(t.Dashed), p.base.path(t.Dashed)
	ink := t.Color
	weight := 1.6
	if primary {
		weight = 2.1
	}
	lastX, lastY, lastLow := -1, 0, 0
	for _, pt := range t.Points {
		if pt.Missing {
			lastX = -1
			continue
		}
		x, y, low := p.Column(pt.X), p.y(pt.Y), p.y(pt.Low)
		if len(t.Points) == 1 {
			switch t.Style {
			case Level:
				mainLine(0, y, p.Width-1, y, ink, weight)
				return
			case LevelAndDot:
				mainLine(0, low, p.Width-1, low, ink, weight)
				fallthrough
			case Dot:
				p.base.dot(x, y, 5, ink)
				return
			}
		}
		if lastX < 0 || pt.Break {
			lastX, lastY, lastLow = x, y, low
			p.base.dot(x, y, 2, ink)
		}
		if t.Style == Band || len(p.Series) == 1 {
			for col := lastX; col < x; col++ {
				top := lastY + (y-lastY)*(col-lastX)/(x-lastX)
				bottom := lastLow + (low-lastLow)*(col-lastX)/(x-lastX)
				if t.Style == Band {
					for j := top; j < bottom; j++ {
						p.base.blend(col, j, ink, .29)
					}
				} else {
					bottom = top
				}
				if len(p.Series) == 1 {
					for j := bottom; j < p.Height; j++ {
						p.base.blend(col, j, ink, .09)
					}
				}
			}
		}
		if t.Style == Band {
			contour(lastX, lastY, x, y, Mix(p.Background, ink, .68), 1.1)
			mainLine(lastX, lastLow, x, low, ink, weight)
		} else {
			mainLine(lastX, lastY, x, y, ink, weight)
		}
		lastX, lastY, lastLow = x, y, low
	}
	p.markPeaks(t, primary)
}

// Mark a few well-separated local maxima, always including the primary maximum.
func (p *Chart) markPeaks(t Series, primary bool) {
	marked := []int{}
	for len(marked) < 4 && (primary || len(marked) == 0) {
		best := -1
		for i, pt := range t.Points {
			if pt.Missing {
				continue
			}
			n := pt.Y
			if (!primary && n < p.Scale*.43) || n <= 0 || (best >= 0 && n <= t.Points[best].Y) {
				continue
			}
			if len(marked) > 0 && (n < p.Scale*.43 || i == 0 || i == len(t.Points)-1 || n <= 1.08*max(t.Points[i-1].Y, t.Points[i+1].Y)) {
				continue
			}
			far := true
			for _, x := range marked {
				if abs(p.Column(pt.X)-x) < p.Width/10 {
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
		x, y := p.Column(pt.X), p.y(pt.Y)
		p.base.dot(x, y, 7, p.Background)
		p.base.dot(x, y, 5, t.Color)
		marked = append(marked, x)
	}
}

// New retains the series for hover markers. The caller must not mutate
// them while the chart is in use.
func New(s Spec) *Chart {
	p := &Chart{Spec: s, base: canvas{make([]byte, s.Width*s.Height*4), s.Width, s.Height}}
	for y := 0; y < p.Height; y++ {
		p.base.stroke(y, 0, p.Width, p.Background)
	}
	grid := Mix(p.Background, p.Foreground, .16)
	for i := 0; i <= p.Rows && p.Rows > 0; i++ {
		y := i * (p.Height - 1) / p.Rows
		for x := 0; x < p.Width; x += 14 {
			p.base.stroke(y, x, x+7, grid)
		}
	}
	for i := 1; i < p.Columns; i++ {
		for j := 0; j < p.Height; j += 12 {
			for k := j; k < min(p.Height, j+5); k++ {
				p.base.set(i*p.Width/p.Columns, k, grid)
			}
		}
	}
	for i := len(p.Series) - 1; i >= 0; i-- {
		p.draw(p.Series[i], i == 0)
	}
	return p
}

func (p *Chart) hover(c canvas, pos Cursor) {
	left, right := int(pos.Anchor*float64(p.Width-1)), int(pos.X*float64(p.Width-1))
	if left > right {
		left, right = right, left
	}
	if math.Abs(pos.Anchor-pos.X) > 0.006 {
		tint := 22
		if p.Foreground[0] < 128 {
			tint = -22
		}
		for y := 0; y < p.Height; y++ {
			for x := max(0, left); x < min(p.Width, right); x++ {
				off := (y*p.Width + x) * 4
				for i := off; i < off+3; i++ {
					c.pixels[i] = byte(min(255, max(0, int(c.pixels[i])+tint)))
				}
			}
		}
	}
	x := max(1, int(math.Round(pos.X*float64(p.Width-1))))
	preview := Mix(p.Background, p.Foreground, 0.65)
	for y := 0; y < p.Height; y++ {
		if y%16 < 9 {
			c.stroke(y, x-1, x+1, preview)
		}
	}
	for _, line := range p.Series {
		if pos.Index < 1 || pos.Index > len(line.Points) {
			continue
		}
		pt := line.Points[pos.Index-1]
		if pt.Missing {
			continue
		}
		color := line.Color
		mark := func(n float64) {
			x, y := p.Column(pt.X), p.y(n)
			c.dot(x, y, 8, p.Background)
			c.dot(x, y, 6, color)
			c.dot(x, y, 3, p.Background)
		}
		mark(pt.Y)
		if line.Style == Band || line.Style == LevelAndDot {
			mark(pt.Low)
		}
	}
}

// Copy the static plot directly into the shared buffer and add transient
// markers there. Hover and drag never change the pinned snapshot.
func (p *Chart) Render(pixels []byte, pos *Cursor) {
	dst := canvas{pixels, p.Width, p.Height}
	copy(pixels, p.base.pixels)
	if pos != nil {
		p.hover(dst, *pos)
	}
	m := p.Marker
	if m == nil || m.X < p.Start || m.X > p.End {
		return
	}
	x := min(p.Width-3, max(2, p.Column(m.X)))
	for y := 0; y < p.Height; y++ {
		w := max(2, 10-y)
		dst.stroke(y, x-w, x+w, p.Pin)
	}
	if m.Y != nil && *m.Y <= p.Scale {
		y := p.y(*m.Y)
		dst.dot(x, y, 12, p.Background)
		dst.dot(x, y, 9, p.Pin)
		dst.dot(x, y, 4, p.Background)
	}
}

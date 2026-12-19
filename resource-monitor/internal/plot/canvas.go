package plot

import (
	"fmt"
	"math"
	"strconv"
)

type Color [3]byte

type canvas struct {
	pixels        []byte
	Width, Height int
}

func Mix(a, b Color, f float64) Color {
	for i, c := range a {
		a[i] = byte(math.Round(float64(c)*(1-f) + float64(b[i])*f))
	}
	return a
}

func (c canvas) set(x, y int, ink Color) {
	i := (y*c.Width + x) * 4
	p := c.pixels[i : i+4]
	p[0], p[1], p[2], p[3] = ink[0], ink[1], ink[2], 255
}

func (c canvas) stroke(y, left, right int, ink Color) {
	if y < 0 || y >= c.Height {
		return
	}
	for x := max(0, left); x < min(right, c.Width); x++ {
		c.set(x, y, ink)
	}
}

func (c canvas) dot(x, y, r int, ink Color) {
	for dy := -r; dy <= r; dy++ {
		half := int(math.Round(math.Sqrt(float64(r*r - dy*dy))))
		c.stroke(y+dy, x-half, x+half+1, ink)
	}
}

func (ink Color) Hex() string { return fmt.Sprintf("#%02x%02x%02x", ink[0], ink[1], ink[2]) }
func ParseColor(s string, fallback Color) Color {
	if len(s) != 7 || s[0] != '#' {
		return fallback
	}
	n, err := strconv.ParseUint(s[1:], 16, 24)
	if err != nil {
		return fallback
	}
	return Color{byte(n >> 16), byte(n >> 8), byte(n)}
}

func (c canvas) blend(x, y int, ink Color, opacity float64) {
	if x < 0 || y < 0 || x >= c.Width || y >= c.Height {
		return
	}
	i := (y*c.Width + x) * 4
	c.set(x, y, Mix(Color(c.pixels[i:i+3]), ink, opacity))
}

// Sample the edge of a constant-width stroke along its longer axis.
func (c canvas) line(x, y, u, v int, ink Color, r float64) {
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
func (c canvas) path(dashed bool) func(int, int, int, int, Color, float64) {
	if !dashed {
		return c.line
	}
	phase := 0.0
	return func(x, y, u, v int, ink Color, r float64) {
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

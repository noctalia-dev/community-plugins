package plot

import "math"

// Axis starts at zero. A positive Knee uses a soft log, approximately
// linear near zero, so that idle readings remain visible.
type Axis struct {
	Scale, Knee float64
}

func (v Axis) Fraction(n float64) float64 {
	scale, knee := v.Scale, v.Knee
	if knee > 0 {
		return math.Log1p(n/knee) / math.Log1p(scale/knee)
	}
	return n / scale
}

// RoundUp returns a readable upper limit in the caller’s display units.
func RoundUp(peak float64) float64 {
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

// Ticks returns values evenly spaced in screen coordinates. For a linear
// axis, prefer whole or half-unit steps in the chosen display unit.
func (v Axis) Ticks(divisor float64) []float64 {
	limit := v.Scale
	steps := 4
	if v.Knee == 0 {
		unit := limit / divisor
		lead := unit / math.Pow(10, math.Floor(math.Log10(unit)))
		if math.Abs(lead-3) < .001 || math.Abs(lead-1.5) < .001 || math.Abs(lead-6) < .001 {
			steps = 3
		}
		if math.Abs(lead-2.5) < .001 {
			steps = 5
		}
	}
	ticks := make([]float64, steps+1)
	for i := range ticks {
		f := float64(i) / float64(steps)
		if v.Knee > 0 {
			f = math.Expm1(f*math.Log1p(limit/v.Knee)) * v.Knee / limit
		}
		ticks[i] = f * limit
	}
	return ticks
}

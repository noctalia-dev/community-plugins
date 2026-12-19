package plot

import (
	"bytes"
	"testing"
)

func TestDashPhaseAcrossShortSegments(t *testing.T) {
	const width, height = 40, 20
	c := canvas{make([]byte, width*height*4), width, height}
	draw := c.path(true)
	for i := 0; i < 32; i++ {
		draw(i, 10, i+1, 10, Color{255, 255, 255}, 1)
	}
	if c.pixels[(10*width+10)*4] == 0 || c.pixels[(10*width+19)*4] != 0 || c.pixels[(10*width+27)*4] == 0 {
		t.Fatal("dash phase reset at a sample boundary")
	}
}

// A small, irregular series exercises the renderer without a panel or sampler.
func TestBandAndGaps(t *testing.T) {
	const w, h = 161, 84
	ink := Color{200, 150, 90}
	points := []Point{
		{X: 0, Y: 8, Low: 4}, {X: 2, Y: 8, Low: 4}, {X: 3, Missing: true},
		{X: 5, Y: 8, Low: 4}, {X: 6, Y: 8, Low: 4}, {X: 8, Y: 8, Low: 4, Break: true},
	}
	c := New(Spec{Width: w, Height: h, End: 8, Axis: Axis{Scale: 10}, Series: []Series{{Color: ink, Points: points, Style: Band}}})
	buf := make([]byte, w*h*4)
	c.Render(buf, nil)
	pixel := func(x, y int) Color { off := (y*w + x) * 4; return Color(buf[off : off+3]) }
	if pixel(20, 34) != Mix(Color{}, ink, .29) || pixel(110, 66) != Mix(Color{}, ink, .09) {
		t.Fatal("band or baseline fill lost")
	}
	for _, x := range []int{60, 140} {
		for y := 0; y < h; y++ {
			if pixel(x, y) != (Color{}) {
				t.Fatalf("bridged gap at (%d,%d)", x, y)
			}
		}
	}
}

func TestIndependentOverlays(t *testing.T) {
	const w, h = 201, 80
	c := New(Spec{Width: w, Height: h, End: 10, Axis: Axis{Scale: 100}, Foreground: Color{240, 240, 240}, Pin: Color{255, 192, 60}, Marker: &Marker{X: 2}})
	before, after := make([]byte, w*h*4), make([]byte, w*h*4)
	c.Render(before, nil)
	c.Render(after, &Cursor{Anchor: .1, X: .8})
	pixel := func(x int) Color { off := (16*w + x) * 4; return Color(after[off : off+3]) }
	if pixel(40) != c.Pin {
		t.Fatal("drag overwrote the selection")
	}
	if pixel(160) == (Color{}) {
		t.Fatal("hover line missing")
	}
	c.Render(after, nil)
	if !bytes.Equal(before, after) {
		t.Fatal("hover changed the cached plot")
	}
}

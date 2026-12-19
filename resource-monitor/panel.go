package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"os"
	"os/exec"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"resource-monitor/internal/plot"
)

// Noctalia writes the controls in a private tmpfs directory. Listen for
// completed writes so there is no polling while the panel is closed.
func controls(ctx context.Context, root string) (<-chan string, error) {
	fd, err := syscall.InotifyInit1(syscall.IN_CLOEXEC | syscall.IN_NONBLOCK)
	if err != nil {
		return nil, err
	}
	f := os.NewFile(uintptr(fd), "controls")
	if _, err := syscall.InotifyAddWatch(fd, root, syscall.IN_CLOSE_WRITE|syscall.IN_MOVED_TO); err != nil {
		f.Close()
		return nil, err
	}
	events := make(chan string)
	go func() {
		defer close(events)
		defer f.Close()
		stop := context.AfterFunc(ctx, func() { f.Close() })
		defer stop()
		var buf [8192]byte
		for {
			n, err := f.Read(buf[:])
			if err != nil {
				return
			}
			data := buf[:n]
			for len(data) >= syscall.SizeofInotifyEvent {
				length := int(binary.NativeEndian.Uint32(data[12:16]))
				data = data[syscall.SizeofInotifyEvent:]
				if length > len(data) {
					break
				}
				name := string(bytes.TrimRight(data[:length], "\x00"))
				data = data[length:]
				if name == "request" || name == "pointer" {
					select {
					case events <- name:
					case <-ctx.Done():
						return
					}
				}
			}
		}
	}()
	return events, nil
}

func readCursor(path string) *plot.Cursor {
	f := strings.Fields(text(path))
	if len(f) != 2 && len(f) != 3 {
		return nil
	}
	a, errA := strconv.ParseFloat(f[0], 64)
	x, errX := strconv.ParseFloat(f[1], 64)
	if errA != nil || errX != nil || math.IsNaN(a) || math.IsNaN(x) {
		return nil
	}
	var index int
	if len(f) == 3 {
		index, _ = strconv.Atoi(f[2])
	}
	return &plot.Cursor{Anchor: max(0, min(1, a)), X: max(0, min(1, x)), Index: index}
}

func writeView(root string, v view) error {
	data, err := json.Marshal(v)
	if err != nil {
		return err
	}
	if err = os.WriteFile(root+"/next", data, 0600); err != nil {
		return err
	}
	return os.Rename(root+"/next", root+"/view")
}

type panel struct {
	axis     axisHold
	request  request
	pin      *sample
	image    picture
	names    map[string]*driveInfo
	disks    []string
	udevPath string
}

// One goroutine owns the open panel. A nil panel is closed. New readings
// refresh only live views. Every navigation request resolves exactly once.
func runPanel(ctx context.Context, fs linux, root string, h *history, d *display, events <-chan string, samples <-chan struct{}, out io.Writer) {
	var active *panel
	for {
		select {
		case <-ctx.Done():
			return
		case <-samples:
			if active == nil || active.request.Mode != live {
				continue
			}
		case event, ok := <-events:
			if !ok {
				return
			}
			if event == "pointer" {
				if active != nil {
					active.image.pointer = readCursor(root + "/pointer")
					d.publish(active.image)
				}
				continue
			}
			raw, err := os.ReadFile(root + "/request")
			q := request{Dark: true}
			if err != nil || len(raw) > 65536 || json.Unmarshal(raw, &q) != nil {
				continue
			}
			if q.Closed {
				active = nil
				d.publish(picture{})
				os.Remove(root + "/view")
				continue
			}
			if active == nil {
				active = &panel{}
			}
			active.axis = axisHold{}
			active.request = q
		}
		v, pin := inspect(h.rows(), active.request, active.pin)
		active.pin = pin
		if !v.Empty {
			active.axis.update(&v, time.Now())
		}
		active.request.Mode = v.Mode
		if len(v.Lines) > 0 || strings.Contains(v.Rank, ":") {
			ids := make([]string, len(v.Drives))
			for i, drive := range v.Drives {
				ids[i] = drive.Name
			}
			path, _ := exec.LookPath("udevadm")
			if active.names == nil || path != active.udevPath || !slices.Equal(ids, active.disks) {
				active.udevPath = path
				active.names = fs.identify(ctx)
				active.disks = ids
			}
			// Labels belong to the panel, not the retained pin or copied report.
			v.Drives = slices.Clone(v.Drives)
			for i := range v.Drives {
				v.Drives[i].driveInfo = active.names[v.Drives[i].Name]
			}
		}
		if err := writeView(root, v); err != nil {
			fmt.Fprintln(os.Stderr, err)
			continue
		}
		if v.Empty {
			active.image = picture{}
		} else {
			active.image.chart = newChart(v, active.request.Dark)
		}
		d.publish(active.image)
		fmt.Fprintln(out, "!"+root)
	}
}

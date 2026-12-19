package main

import (
	"cmp"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"os/exec"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
)

// NVTOP can use strings with units, plain numbers, or "N/A".
type sensor struct{ value *float64 }

func (s *sensor) UnmarshalJSON(b []byte) error {
	s.value = nil
	field := strings.Trim(string(b), "\"")
	v, err := strconv.ParseFloat(strings.TrimSuffix(strings.TrimSuffix(strings.TrimSuffix(field, "%"), "C"), "W"), 64)
	if err == nil && v >= 0 && !math.IsInf(v, 0) {
		n := math.Round(v)
		s.value = &n
	}
	return nil
}

func (s sensor) number() float64 {
	if s.value == nil {
		return 0
	}
	return *s.value
}

type adapter struct {
	PCI    string `json:"pci"`
	Kind   string `json:"processing_unit"`
	Name   string `json:"device_name"`
	Load   sensor `json:"gpu_util"`
	Temp   sensor `json:"temp"`
	Power  sensor `json:"power_draw"`
	Memory sensor `json:"mem_used"`
	Total  sensor `json:"mem_total"`
	Encode sensor `json:"encode"`
	Decode sensor `json:"decode"`
	Video  sensor `json:"encode_decode"`
	Tasks  []struct {
		PID    sensor `json:"pid"`
		Load   sensor `json:"gpu_usage"`
		Memory sensor `json:"gpu_mem_bytes_alloc"`
		Encode sensor `json:"encode"`
		Decode sensor `json:"decode"`
		Video  sensor `json:"encode_decode"`
	} `json:"processes"`
}

type gpuSample struct {
	at      time.Time
	devices snapshot
}

// NVTOP 3.4 has no PCI address. Within each model, keep the same ordinal
// across frames. No identifier or ordering depends on load or memory use.
type gpuKey struct {
	pci, model string
	ordinal    int
}

type gpuRegistry map[gpuKey]int

func (reg gpuRegistry) collect(d *gpuSample, interval int, procs processes, names map[string]string) []gpuFrame {
	if d == nil || time.Since(d.at) > time.Duration(interval*3+2)*time.Second {
		return nil
	}
	var frames []gpuFrame
	seen := map[string]int{}
	for _, dev := range d.devices {
		if dev.Kind != "" && dev.Kind != "GPU" {
			continue
		}
		model := cmp.Or(clean(dev.Name), "GPU")
		key := gpuKey{pci: clean(dev.PCI)}
		if key.pci == "" {
			key.model = model
			key.ordinal = seen[model]
			seen[model]++
		}
		index, ok := reg[key]
		if !ok {
			index = len(reg)
			reg[key] = index
		}
		frame := gpuFrame{
			Info: gpuInfo{Index: index, Name: model, PCI: key.pci},
			Usage: gpuUsage{
				GPU: dev.Load.value, VRAM: dev.Memory.value, VRAMTotal: dev.Total.value,
				GPUTemp: dev.Temp.value, Watts: dev.Power.value,
				Encode: dev.Encode.value, Decode: dev.Decode.value, Video: dev.Video.value,
			},
			Apps: dev.activity(procs).group(procs, names),
		}
		frames = append(frames, frame)
	}
	return frames
}

func (d adapter) activity(procs processes) activity {
	a := activity{}
	for _, task := range d.Tasks {
		pid := int(task.PID.number())
		if _, ok := procs[pid]; !ok {
			continue
		}
		id := owner{pid: pid}
		v := a[id]
		v[encode] += task.Encode.number()
		v[decode] += task.Decode.number()
		v[video] += task.Video.number()
		v[gpu] += task.Load.number()
		v[vram] += task.Memory.number()
		a[id] = v
	}
	return a
}

// The sampler owns the watcher. Pausing stops NVTOP itself, including
// retries. Keep device identities and history across power changes.
type gpuWatcher struct {
	latest atomic.Pointer[gpuSample]
	stop   func()
}

func (w *gpuWatcher) close() {
	if w.stop != nil {
		w.stop()
		w.stop = nil
		w.latest.Store(nil)
	}
}

func (w *gpuWatcher) enable(ctx context.Context, interval int, enabled bool) {
	if !enabled {
		w.close()
		return
	}
	if w.stop != nil {
		return
	}
	child, cancel := context.WithCancel(ctx)
	done := make(chan struct{})
	go func() {
		defer close(done)
		watchGPU(child, interval, &w.latest)
	}()
	w.stop = func() {
		cancel()
		<-done
	}
}

// Only the latest complete reading crosses into the sampler. Unknown fields
// (including command lines) are discarded by the JSON decoder.
func watchGPU(ctx context.Context, interval int, latest *atomic.Pointer[gpuSample]) {
	for ctx.Err() == nil {
		streamGPU(ctx, interval, latest)
		select {
		case <-ctx.Done():
			return
		case <-time.After(30 * time.Second):
		}
	}
}

// Starting by name lets a later install appear on the next retry.
func streamGPU(ctx context.Context, interval int, latest *atomic.Pointer[gpuSample]) {
	cmd := exec.CommandContext(ctx, "nvtop", "-l", "-d", strconv.Itoa(interval*10))
	out, err := cmd.StdoutPipe()
	if err != nil || cmd.Start() != nil {
		return
	}
	dec := json.NewDecoder(snapshotStream{out})
	for {
		var devices snapshot
		if err := dec.Decode(&devices); err != nil {
			break
		}
		latest.Store(&gpuSample{time.Now(), devices})
	}
	cmd.Process.Kill()
	cmd.Wait()
}

// NVTOP 3.4 emits consecutive arrays. Versioned streams delimit objects
// with RFC 7464 record separators, which Go's JSON decoder won't skip.
type snapshotStream struct{ io.Reader }

func (s snapshotStream) Read(b []byte) (int, error) {
	n, err := s.Reader.Read(b)
	for i, c := range b[:n] {
		if c == 0x1e {
			b[i] = ' '
		}
	}
	return n, err
}

type snapshot []adapter

func (s *snapshot) UnmarshalJSON(data []byte) error {
	if data[0] == '[' {
		return json.Unmarshal(data, (*[]adapter)(s))
	}
	var doc struct {
		Version int       `json:"nvtop_snapshot_format_version"`
		Devices []adapter `json:"devices"`
	}
	if err := json.Unmarshal(data, &doc); err != nil {
		return err
	}
	if doc.Version != 1 {
		return fmt.Errorf("unknown NVTOP format %d", doc.Version)
	}
	for i := range doc.Devices {
		d := &doc.Devices[i]
		if t := d.Temp.value; t != nil {
			*t = round(*t/1000-273.15, 10)
		}
		if w := d.Power.value; w != nil {
			*w = round(*w/1000, 10)
		}
	}
	*s = doc.Devices
	return nil
}

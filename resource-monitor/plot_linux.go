package main

import (
	"context"
	"encoding/binary"
	"fmt"
	"net"
	"os"
	"runtime"
	"sync"
	"syscall"
	"unsafe"

	"resource-monitor/internal/plot"
)

// Noctalia pixel stream v1 requires a shrink-sealed memfd. Go's frozen
// syscall package lacks SYS_MEMFD_CREATE on amd64 and several other ports.
// These are the Linux UAPI syscall numbers, not architecture-independent.
func plotBuffer(size int64) (*os.File, error) {
	nr := map[string]uintptr{
		"amd64": 319, "386": 356, "arm": 385, "arm64": 279, "loong64": 279, "riscv64": 279,
		"ppc64": 360, "ppc64le": 360, "s390x": 350, "mips": 4354, "mipsle": 4354,
		"mips64": 5314, "mips64le": 5314,
	}[runtime.GOARCH]
	if nr == 0 {
		return nil, fmt.Errorf("memfd unavailable on %s", runtime.GOARCH)
	}
	const (
		cloexec      = 1
		allowSealing = 2
		addSeals     = 1033
		sealShrink   = 2
	)
	name, _ := syscall.BytePtrFromString("resource-plot")
	fd, _, errno := syscall.Syscall(nr, uintptr(unsafe.Pointer(name)), cloexec|allowSealing, 0)
	if errno != 0 {
		return nil, errno
	}
	f := os.NewFile(fd, "resource-plot")
	if err := f.Truncate(size); err != nil {
		f.Close()
		return nil, err
	}
	if _, _, errno := syscall.Syscall(syscall.SYS_FCNTL, fd, addSeals, sealShrink); errno != 0 {
		f.Close()
		return nil, errno
	}
	return f, nil
}

type picture struct {
	chart   *plot.Chart
	pointer *plot.Cursor
}

// Each client pulls at its own pace. Intermediate pointer updates can be
// skipped, and an unchanged plot costs no wakeups.
type display struct {
	mu      sync.Mutex
	latest  picture
	changed chan struct{}
}

func (d *display) publish(p picture) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.latest = p
	if d.changed != nil {
		close(d.changed)
	}
	d.changed = make(chan struct{})
}

func (d *display) next(ctx context.Context, previous picture) (picture, bool) {
	for {
		d.mu.Lock()
		if d.changed == nil {
			d.changed = make(chan struct{})
		}
		p, changed := d.latest, d.changed
		d.mu.Unlock()
		if p.chart != nil && p != previous {
			return p, true
		}
		select {
		case <-ctx.Done():
			return picture{}, false
		case <-changed:
			previous = picture{}
		}
	}
}

func packet(words ...uint32) []byte {
	var b []byte
	for _, word := range words {
		b = binary.LittleEndian.AppendUint32(b, word)
	}
	return b
}

// Only the visible stream needs a live chart. The input surface stretches
// one transparent pixel over the plot to receive normalized coordinates.
type pixelStream struct {
	plot *display
}

func (s pixelStream) stream(ctx context.Context, c *net.UnixConn) {
	defer c.Close()
	stop := context.AfterFunc(ctx, func() { c.Close() })
	defer stop()
	var msg [32]byte
	receive := func(kind, version uint32) bool {
		n, err := c.Read(msg[:])
		return err == nil && n == 8 && binary.LittleEndian.Uint32(msg[:]) == kind && binary.LittleEndian.Uint32(msg[4:]) == version
	}
	if !receive(1, 1) {
		return
	}
	w, h := uint32(width), uint32(height)
	if s.plot == nil {
		w, h = 1, 1
	}
	f, err := plotBuffer(int64(w*h) * 4)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return
	}
	defer f.Close()
	if _, _, err = c.WriteMsgUnix(packet(1, 0, w, h), syscall.UnixRights(int(f.Fd())), nil); err != nil {
		return
	}
	if s.plot == nil {
		// A new memfd is already zero-filled RGBA. Send it once and wait
		// for disconnect without producing more frames on subsequent pulls.
		if !receive(2, 0) {
			return
		}
		if _, err := c.Write(packet(2, 0)); err != nil {
			return
		}
		for receive(2, 0) {
			// No change to report.
		}
		return
	}
	buf, err := syscall.Mmap(int(f.Fd()), 0, width*height*4, syscall.PROT_WRITE|syscall.PROT_READ, syscall.MAP_SHARED)
	if err != nil {
		return
	}
	defer syscall.Munmap(buf)
	var previous picture
	for receive(2, 0) {
		p, ok := s.plot.next(ctx, previous)
		if !ok {
			return
		}
		p.chart.Render(buf, p.pointer)
		if _, err := c.Write(packet(2, 0)); err != nil {
			return
		}
		previous = p
	}
}

func (s pixelStream) serve(ctx context.Context, listener *net.UnixListener) {
	var cancel context.CancelFunc
	defer func() {
		if cancel != nil {
			cancel()
		}
	}()
	for {
		c, err := listener.AcceptUnix()
		if err != nil {
			return
		}
		if !sameUser(c) {
			c.Close()
			continue
		}
		if cancel != nil {
			cancel()
		}
		cancel = s.connect(ctx, c)
	}
}

func (s pixelStream) connect(ctx context.Context, c *net.UnixConn) context.CancelFunc {
	client, cancel := context.WithCancel(ctx)
	go func() { defer cancel(); s.stream(client, c) }()
	return cancel
}

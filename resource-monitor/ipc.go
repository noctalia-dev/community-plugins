package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"syscall"
	"time"
)

func sameUser(c *net.UnixConn) bool {
	raw, err := c.SyscallConn()
	if err != nil {
		return false
	}
	ok := false
	err = raw.Control(func(fd uintptr) {
		cred, err := syscall.GetsockoptUcred(int(fd), syscall.SOL_SOCKET, syscall.SO_PEERCRED)
		ok = err == nil && int(cred.Uid) == os.Getuid()
	})
	return err == nil && ok
}

func listen(root, name, network string) (*net.UnixListener, error) {
	path := filepath.Join(root, name)
	listener, err := net.ListenUnix(network, &net.UnixAddr{Name: path, Net: network})
	if err != nil {
		return nil, err
	}
	if err = os.Chmod(path, 0600); err != nil {
		listener.Close()
		return nil, err
	}
	return listener, nil
}

func readQuery(c *net.UnixConn) (query, error) {
	raw, err := bufio.NewReader(io.LimitReader(c, 2049)).ReadBytes('\n')
	if err != nil || len(raw) > 2048 {
		return query{}, errors.New("invalid or oversized report request")
	}
	q := query{Since: "15m", Top: 5}
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	if err = dec.Decode(&q); err != nil {
		return query{}, errors.New("invalid report request")
	}
	return q, nil
}

func serveReports(ctx context.Context, listener *net.UnixListener, h *history) {
	// Limit history snapshots to one export at a time. Reports remain
	// available while a client is receiving a large archive.
	exporting := make(chan struct{}, 1)
	var wg sync.WaitGroup
	defer wg.Wait()
	for {
		c, err := listener.AcceptUnix()
		if err != nil {
			return
		}
		if !sameUser(c) {
			c.Close()
			continue
		}
		stop := context.AfterFunc(ctx, func() { c.Close() })
		c.SetDeadline(time.Now().Add(3 * time.Second))
		q, err := readQuery(c)
		var r report
		if err == nil && q.Export {
			select {
			case exporting <- struct{}{}:
				wg.Add(1)
				go func() {
					defer wg.Done()
					defer c.Close()
					defer stop()
					defer func() { <-exporting }()
					c.SetDeadline(time.Now().Add(2 * time.Minute))
					rows := h.rows()
					if len(rows) == 0 {
						json.NewEncoder(c).Encode(report{Error: "waiting for the first sample"})
						return
					}
					// A broken stream has no gzip trailer. The client
					// verifies the checksum before publishing the file.
					writeArchive(c, rows)
				}()
				continue
			default:
				err = errors.New("a history export is already running")
			}
		} else if err == nil {
			r, err = summarize(h.rows(), q)
		}
		if err != nil {
			r = report{Error: err.Error()}
		}
		json.NewEncoder(c).Encode(r)
		stop()
		c.Close()
	}
}

func dialMonitor(ctx context.Context, runtime, session string) (net.Conn, error) {
	type endpoint struct {
		path     string
		modified time.Time
	}
	var sockets []endpoint
	dirs, _ := os.ReadDir(runtime)
	for _, dir := range dirs {
		if ok, _ := filepath.Match("noctalia-monitor-*", dir.Name()); !ok || !dir.IsDir() {
			continue
		}
		root := filepath.Join(runtime, dir.Name())
		if session != "" && session != root {
			continue
		}
		path := filepath.Join(root, "report.sock")
		info, err := os.Stat(path)
		if err == nil && info.Mode()&os.ModeSocket != 0 {
			sockets = append(sockets, endpoint{path, info.ModTime()})
		}
	}
	slices.SortFunc(sockets, func(a, b endpoint) int { return b.modified.Compare(a.modified) })
	dialer := net.Dialer{Timeout: time.Second}
	for _, s := range sockets {
		conn, err := dialer.DialContext(ctx, "unix", s.path)
		if err != nil {
			continue
		}
		if !sameUser(conn.(*net.UnixConn)) {
			conn.Close()
			continue
		}
		return conn, nil
	}
	return nil, errors.New("no active Resource Monitor sampler found for this session")
}

func fetch(ctx context.Context, runtime string, q query) (report, error) {
	conn, err := dialMonitor(ctx, runtime, "")
	if err != nil {
		return report{}, err
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(5 * time.Second))
	if err = json.NewEncoder(conn).Encode(q); err != nil {
		return report{}, err
	}
	var r report
	if err = json.NewDecoder(conn).Decode(&r); err != nil {
		return report{}, err
	}
	if r.Error != "" {
		return report{}, errors.New(r.Error)
	}
	return r, nil
}

// The service owns the runtime directory. Cancellation closes every listener,
// including when the output pipe shuts down before the desktop session.
func serve(ctx context.Context, fs linux, opt options, runtime string, out io.Writer) error {
	var h history
	var root string
	samples := make(chan struct{}, 1)
	if runtime != "" {
		var err error
		root, err = os.MkdirTemp(runtime, "noctalia-monitor-")
		if err != nil {
			return err
		}
		defer os.RemoveAll(root)
		var wg sync.WaitGroup
		defer wg.Wait()
		plot, err := listen(root, "plot", "unixpacket")
		if err != nil {
			return err
		}
		defer plot.Close()
		input, err := listen(root, "input", "unixpacket")
		if err != nil {
			return err
		}
		defer input.Close()
		reports, err := listen(root, "report.sock", "unix")
		if err != nil {
			return err
		}
		defer reports.Close()
		ctx, cancel := context.WithCancel(ctx)
		defer cancel()
		events, err := controls(ctx, root)
		if err != nil {
			return err
		}
		var d display
		wg.Add(4)
		go func() {
			defer wg.Done()
			pixelStream{plot: &d}.serve(ctx, plot)
		}()
		go func() {
			defer wg.Done()
			pixelStream{}.serve(ctx, input)
		}()
		go func() {
			defer wg.Done()
			serveReports(ctx, reports, &h)
		}()
		go func() {
			defer wg.Done()
			runPanel(ctx, fs, root, &h, &d, events, samples, out)
		}()
	}
	return monitor(ctx, fs, opt, func(s sample) error {
		peak := h.add(s)
		select {
		case samples <- struct{}{}:
		default:
		}
		var path *string
		if root != "" {
			path = &root
		}
		data, err := json.Marshal(map[string]any{"time": s.Time, "interval": s.Interval, "usage": s.Usage, "cpuPeak": peak, "root": path})
		if err != nil {
			return err
		}
		_, err = fmt.Fprintln(out, string(data))
		return err
	})
}

package main

import (
	"bufio"
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// Snapshots hold the original process and device readings. For compacted
// intervals also preserve the statistics calculated before frames expired.
type archiveBlock struct {
	Start     float64  `json:"start"`
	End       float64  `json:"end"`
	Count     int      `json:"count"`
	Rollup    *rollup  `json:"rollup,omitempty"`
	Snapshots []sample `json:"snapshots"`
}

type aggregate struct {
	Sum      float64 `json:"sum"`
	Count    int     `json:"count"`
	Peak     float64 `json:"peak"`
	PeakTime float64 `json:"peakTime"`
}
type appSums map[string][len(appMetrics)]float32
type deviceRollup struct {
	Info    gpuInfo              `json:"info"`
	Metrics map[string]aggregate `json:"metrics"`
	Apps    appSums              `json:"appSums"`
}
type rollup struct {
	NetworkSamples networkCounts        `json:"networkSamples,omitempty"`
	Seconds        float64              `json:"seconds"`
	Volumes        []volume             `json:"transfers,omitempty"`
	Metrics        map[string]aggregate `json:"metrics"`
	CoreSums       []float64            `json:"coreSums"`
	CoreCounts     []int                `json:"coreCounts"`
	Apps           appSums              `json:"appSums"`
	GPUs           map[int]deviceRollup `json:"gpus,omitempty"`
	GroupSums      []groupRate          `json:"groupSums,omitempty"`
	GroupSamples   int                  `json:"groupSamples"`
}

func aggregates(stats map[string]statistic) map[string]aggregate {
	out := make(map[string]aggregate, len(stats))
	for key, s := range stats {
		out[key] = aggregate{s.sum, s.count, s.peak.value, s.peak.stamp}
	}
	return out
}

func appIndex(apps []appTotal) appSums {
	out := make(appSums, len(apps))
	for _, a := range apps {
		out[a.name] = a.sum
	}
	return out
}

func (b *block) archive() archiveBlock {
	out := archiveBlock{Start: b.start, End: b.end, Count: b.count, Snapshots: b.samples()}
	if b.count == 1 {
		return out
	}
	r := &rollup{
		NetworkSamples: b.network, Seconds: b.seconds, Volumes: b.volumes, Metrics: aggregates(b.stats), Apps: appIndex(b.apps),
		GroupSums: b.groups, GroupSamples: b.coverage,
		GPUs: make(map[int]deviceRollup, len(b.gpus)),
	}
	for _, c := range b.cores {
		r.CoreSums = append(r.CoreSums, c.sum)
		r.CoreCounts = append(r.CoreCounts, c.count)
	}
	for i, g := range b.gpus {
		r.GPUs[i] = deviceRollup{g.info, aggregates(g.stats), appIndex(g.apps)}
	}
	out.Rollup = r
	return out
}

// Keep each block on one line inside an ordinary JSON document. A reader
// can process it incrementally even when the inflated file is very large.
func writeArchive(dst io.Writer, rows window) error {
	if len(rows) == 0 {
		return errors.New("waiting for the first sample")
	}
	z, err := gzip.NewWriterLevel(dst, gzip.BestSpeed)
	if err != nil {
		return err
	}
	meta := map[string]any{
		"format": "resource-monitor", "version": 1,
		"from": local(rows[0].start), "to": local(rows.last()), "sampleCount": rows.count(),
		"timeUnit": "Unix seconds", "units": reportUnits, "scope": reportScope,
		"valueColumns": appMetrics,
		"layout":       "Process values and appSums use valueColumns. Threads follow ids. Seconds covers measured intervals. For app network averages use networkSamples by container group, or the empty key for TCP. Rollup transfers give observed bytes per metric and app, or device totals without app. Each rollup summarizes all count readings, including retained snapshots. Do not count those snapshots twice. Averages use sum / count. GPU sums use the reported count for each metric.",
	}
	enc := json.NewEncoder(z)
	if _, err = io.WriteString(z, `{"metadata":`); err != nil {
		return err
	}
	if err = enc.Encode(meta); err != nil {
		return err
	}
	if _, err = io.WriteString(z, ",\"blocks\":[\n"); err != nil {
		return err
	}
	for i, b := range rows {
		if i > 0 {
			if _, err = io.WriteString(z, ","); err != nil {
				return err
			}
		}
		if err = enc.Encode(b.archive()); err != nil {
			return err
		}
	}
	if _, err = io.WriteString(z, "]}\n"); err != nil {
		return err
	}
	return z.Close()
}

// Read the XDG assignment as data, never as shell code.
func downloads() (string, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	if config, err := os.UserConfigDir(); err == nil {
		for _, line := range strings.Split(text(filepath.Join(config, "user-dirs.dirs")), "\n") {
			raw, ok := strings.CutPrefix(strings.TrimSpace(line), "XDG_DOWNLOAD_DIR=")
			if !ok {
				continue
			}
			dir, err := strconv.Unquote(raw)
			if err != nil {
				continue
			}
			if rel, ok := strings.CutPrefix(dir, "$HOME/"); ok {
				return filepath.Join(home, rel), nil
			}
			if filepath.IsAbs(dir) {
				return dir, nil
			}
		}
	}
	return filepath.Join(home, "Downloads"), nil
}

func saveArchive(ctx context.Context, runtime, session, path string) (string, error) {
	if path == "" {
		dir, err := downloads()
		if err != nil {
			return "", err
		}
		if err = os.MkdirAll(dir, 0700); err != nil {
			return "", err
		}
		path = filepath.Join(dir, "resource-monitor-"+time.Now().Format("2006-01-02_15-04-05.000-MST")+".json.gz")
	}
	path, err := filepath.Abs(path)
	if err != nil {
		return "", err
	}
	// Avoid streaming a large archive to an occupied path. The final link
	// still checks atomically in case another writer creates it meanwhile.
	if _, err := os.Lstat(path); err == nil {
		return "", fmt.Errorf("%s: %w", path, os.ErrExist)
	} else if !errors.Is(err, os.ErrNotExist) {
		return "", err
	}
	conn, err := dialMonitor(ctx, runtime, session)
	if err != nil {
		return "", err
	}
	defer conn.Close()
	stop := context.AfterFunc(ctx, func() { conn.Close() })
	defer stop()
	conn.SetDeadline(time.Now().Add(2 * time.Minute))
	if err = json.NewEncoder(conn).Encode(query{Export: true}); err != nil {
		return "", err
	}
	if err = receiveArchive(conn, path); err != nil {
		return "", err
	}
	return path, nil
}

func receiveArchive(src io.Reader, path string) error {
	in := bufio.NewReader(src)
	first, err := in.Peek(1)
	if err != nil {
		return err
	}
	if first[0] == '{' {
		var r report
		if err = json.NewDecoder(in).Decode(&r); err != nil {
			return err
		}
		if r.Error != "" {
			return errors.New(r.Error)
		}
		return errors.New("sampler does not support history export")
	}
	// Verify the gzip checksum during transfer. Only a complete file gets
	// the requested name. A hard link cannot replace an existing destination.
	f, err := os.CreateTemp(filepath.Dir(path), ".resource-monitor-*.part")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	defer f.Close()
	z, err := gzip.NewReader(io.TeeReader(in, f))
	if err != nil {
		return err
	}
	defer z.Close()
	if _, err = io.Copy(io.Discard, z); err != nil {
		return fmt.Errorf("incomplete export: %w", err)
	}
	if err = f.Close(); err != nil {
		return err
	}
	return os.Link(f.Name(), path)
}

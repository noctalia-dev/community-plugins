package main

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"
)

func TestArchivePreservesHistory(t *testing.T) {
	var h history
	for i := 0; i < 30; i++ {
		s := reading(float64(i*2), float64(30-i))
		s.Apps["browser"][0].Role = "web-content"
		s.Usage.Latency = ptr(float64(i))
		s.Drives = []drive{{Name: "ssd", Write: float64(i)}, {Name: "hdd", Read: 5}}
		s.GroupIO = true
		s.Groups = []groupRate{{groupKey{"ssd", "writer"}, 1, 2}}
		s.GPUs = []gpuFrame{
			{Info: gpuInfo{Index: 0, Name: "integrated"}, Usage: gpuUsage{GPU: ptr(20)}},
			{Info: gpuInfo{Index: 1, Name: "discrete"}, Usage: gpuUsage{GPU: ptr(float64(i)), Encode: ptr(8)}, Apps: applications{"render": {{PID: 95, Values: values{gpu: 2}}}}},
		}
		h.add(s)
	}
	h.add(reading(23000, 12))
	rows := h.rows()
	var buf bytes.Buffer
	if err := writeArchive(&buf, rows); err != nil {
		t.Fatal(err)
	}
	z, err := gzip.NewReader(&buf)
	if err != nil {
		t.Fatal(err)
	}
	defer z.Close()
	raw, err := io.ReadAll(z)
	if err != nil {
		t.Fatal(err)
	}
	var archive struct {
		Metadata struct {
			Format               string
			Version, SampleCount int
			ValueColumns         []string
		}
		Blocks []archiveBlock
	}
	if err = json.Unmarshal(raw, &archive); err != nil {
		t.Fatal(err)
	}
	meta := archive.Metadata
	if meta.Format != "resource-monitor" || meta.Version != 1 || meta.SampleCount != 31 || !reflect.DeepEqual(meta.ValueColumns, appMetrics[:]) {
		t.Fatal(meta)
	}
	if len(archive.Blocks) != 2 || archive.Blocks[1].Rollup != nil {
		t.Fatal("expected summarized and raw intervals")
	}
	for i, b := range archive.Blocks {
		r := rows[i]
		if b.Count != r.count || b.Start != r.start || b.End != r.end || !reflect.DeepEqual(b.Snapshots, r.samples()) {
			t.Fatal("lost snapshots", i)
		}
	}
	r := archive.Blocks[0].Rollup
	if r == nil || r.Metrics["cpu"].Peak != 30 || r.Metrics["cpu"].PeakTime != 0 || r.Metrics["write:ssd"].Sum != 435 || r.Metrics["read:hdd"].Count != 30 || r.Apps["browser"][cpu] != 465 || r.CoreSums[0] != 465 || r.CoreCounts[0] != 30 {
		t.Fatal("incomplete system or app data")
	}
	if r.GroupSamples != 30 || r.GroupSums[0].Write != 60 || len(r.GPUs) != 2 || r.GPUs[1].Metrics["gpu"].PeakTime != 58 || r.GPUs[1].Apps["render"][gpu] != 60 {
		t.Fatal("incomplete device data")
	}
}

func TestArchiveFile(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "archive.json.gz")
	var data bytes.Buffer
	var h history
	if err := writeArchive(&data, nil); err == nil {
		t.Fatal("empty archive")
	}
	h.add(reading(20, 1))
	if err := writeArchive(&data, h.rows()); err != nil {
		t.Fatal(err)
	}
	raw := data.Bytes()
	for _, bad := range [][]byte{raw[:len(raw)-3], []byte(`{"error":"busy"}`), []byte("broken")} {
		if receiveArchive(bytes.NewReader(bad), path) == nil {
			t.Fatal("accepted invalid stream")
		}
	}
	if entries, err := os.ReadDir(dir); err != nil || len(entries) != 0 {
		t.Fatal("partial file", err)
	}
	if err := receiveArchive(bytes.NewReader(raw), path); err != nil {
		t.Fatal(err)
	}
	if info, err := os.Stat(path); err != nil || info.Mode().Perm() != 0600 {
		t.Fatal("file permissions", err)
	}
	if receiveArchive(bytes.NewReader(raw), path) == nil {
		t.Fatal("overwrote a previous archive")
	}
	if saved, err := os.ReadFile(path); err != nil || !bytes.Equal(saved, raw) {
		t.Fatal("archive changed", err)
	}
}

func TestExportWhilePanelClosed(t *testing.T) {
	runtime := t.TempDir()
	t.Setenv("HOME", runtime)
	t.Setenv("XDG_CONFIG_HOME", runtime)
	fixture(t, filepath.Join(runtime, "user-dirs.dirs"), `XDG_DOWNLOAD_DIR="$HOME/My Files"`)
	root, err := os.MkdirTemp(runtime, "noctalia-monitor-")
	if err != nil {
		t.Fatal(err)
	}
	l, err := listen(root, "report.sock", "unix")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	var h history
	done := make(chan struct{})
	go func() { defer close(done); serveReports(ctx, l, &h) }()
	defer func() { cancel(); l.Close(); <-done }()
	if _, err = saveArchive(ctx, runtime, root, ""); err == nil {
		t.Fatal("exported before first sample")
	}
	h.add(reading(100, 50))
	path, err := saveArchive(ctx, runtime, root, "")
	if err != nil || filepath.Dir(path) != filepath.Join(runtime, "My Files") || !exists(path) {
		t.Fatal(path, err)
	}
	if _, err = fetch(ctx, runtime, query{Since: "1m", Metric: "cpu"}); err != nil {
		t.Fatal("report failed after export", err)
	}
	if _, err = saveArchive(ctx, runtime, root+"-other", ""); err == nil {
		t.Fatal("silently used another session")
	}
}

package main

import (
	"bytes"
	"compress/flate"
	"encoding/json"
	"math"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"unsafe"
)

const (
	maxHistory = 128 << 20
	day        = 86400
	maxPoints  = 180
)

type peak struct{ value, stamp float64 }
type statistic struct {
	sum   float64
	count int
	peak  peak
}

func (s statistic) plus(t statistic) statistic {
	if t.count == 0 {
		return s
	}
	if s.count == 0 || t.peak.value > s.peak.value || (t.peak.value == s.peak.value && t.peak.stamp > s.peak.stamp) {
		s.peak = t.peak
	}
	s.sum += t.sum
	s.count += t.count
	return s
}

func (s statistic) mean() *float64 {
	if s.count == 0 {
		return nil
	}
	n := round(s.sum/float64(s.count), 100)
	return &n
}

type appTotal struct {
	name string
	// Only the app chart index uses reduced precision. Snapshots and system peaks stay exact.
	sum [len(appMetrics)]float32
}

// Blocks are immutable after publication. Only snapshots at distinct peaks and
// the interval end survive compaction. App sums include every observation.
type block struct {
	seconds    float64
	interval   int
	gaps       [][2]float64
	network    networkCounts
	volumes    []volume
	start, end float64
	count      int
	stats      map[string]statistic
	cores      []statistic
	apps       []appTotal
	gpus       map[int]*gpuBlock
	groups     []groupRate
	coverage   int
	frames     []byte
	stamps     []float64
	// Only compacted blocks with intermittent sensors need a validity index.
	sparse map[string][]float64
}

type window []*block

// Reuse the compressor's buffers across writes. Readers clipping an interval own
// a separate compressor and never modify the history.
type compressor struct {
	buf    bytes.Buffer
	writer *flate.Writer
}

func (c *compressor) pack(frames []sample) []byte {
	c.buf.Reset()
	if c.writer == nil {
		c.writer, _ = flate.NewWriter(&c.buf, flate.BestSpeed)
	} else {
		c.writer.Reset(&c.buf)
	}
	// The only input here is finite, numeric sampler data and plain strings.
	if err := json.NewEncoder(c.writer).Encode(frames); err != nil {
		panic(err)
	}
	if err := c.writer.Close(); err != nil {
		panic(err)
	}
	return bytes.Clone(c.buf.Bytes())
}

func (b *block) samples() []sample {
	r := flate.NewReader(bytes.NewReader(b.frames))
	defer r.Close()
	var frames []sample
	if err := json.NewDecoder(r).Decode(&frames); err != nil {
		panic(err)
	}
	return frames
}

// Estimate retained storage, including backing arrays and map keys. Go's
// allocator rounds requests and maps retain spare buckets, so leave headroom.
// The 128 MiB budget governs history, not process RSS or temporary buffers.
func (b *block) size() int {
	n := int(unsafe.Sizeof(*b)) + 16 + cap(b.frames) + cap(b.stamps)*8
	n += cap(b.cores)*int(unsafe.Sizeof(statistic{})) + statsSize(b.stats) + indexSize(b.apps)
	n += cap(b.groups) * int(unsafe.Sizeof(groupRate{}))
	for name := range b.network {
		n += 64 + len(name)
	}
	n += cap(b.gaps) * 16
	n += cap(b.volumes) * int(unsafe.Sizeof(volume{}))
	for _, item := range b.volumes {
		n += len(item.Metric) + len(item.App)
	}
	for _, g := range b.groups {
		n += len(g.Name) + len(g.Drive)
	}
	for _, g := range b.gpus {
		n += int(unsafe.Sizeof(*g)) + 64 + len(g.info.Name) + len(g.info.PCI) + statsSize(g.stats) + indexSize(g.apps)
	}
	for k, stamps := range b.sparse {
		n += 96 + len(k) + cap(stamps)*8
	}
	return n + (n-cap(b.frames))/4
}

func statsSize(stats map[string]statistic) int {
	n := 64
	for key := range stats {
		n += 2*int(unsafe.Sizeof(key)+unsafe.Sizeof(statistic{})) + len(key)
	}
	return n
}

func indexSize(apps []appTotal) int {
	n := cap(apps) * int(unsafe.Sizeof(appTotal{}))
	for _, app := range apps {
		n += len(app.name)
	}
	return n
}

func sortedTotals(totals map[string]values) []appTotal {
	out := make([]appTotal, 0, len(totals))
	for name, sum := range totals {
		a := appTotal{name: name}
		for i, v := range sum {
			a.sum[i] = float32(v)
		}
		out = append(out, a)
	}
	slices.SortFunc(out, func(a, b appTotal) int { return strings.Compare(a.name, b.name) })
	return out
}

func (apps applications) sums() map[string]values {
	totals := make(map[string]values, len(apps))
	for name, procs := range apps {
		var sum values
		for _, p := range procs {
			for i, v := range p.Values {
				sum[i] += float64(v)
			}
		}
		totals[name] = sum
	}
	return totals
}

func single(s sample, c *compressor) *block {
	b := &block{start: s.Time, end: s.Time, count: 1, stats: map[string]statistic{}, stamps: []float64{s.Time}}
	b.network = s.networkCounts()
	b.interval = s.Interval
	b.seconds = s.Seconds
	if b.seconds <= 0 {
		b.seconds = float64(s.Interval)
	}
	for key, v := range s.readings() {
		b.stats[key] = statistic{v, 1, peak{v, s.Time}}
	}
	loads := map[int]float64{}
	for i, id := range s.IDs {
		loads[id] = s.Threads[i]
	}
	for _, ids := range s.Cores {
		sum := 0.0
		for _, id := range ids {
			sum += loads[id]
		}
		b.cores = append(b.cores, statistic{sum: round(sum/float64(len(ids)), 10), count: 1})
	}
	for _, frame := range s.GPUs {
		b.addGPU(frame, s.Time)
	}
	b.groups = s.Groups
	if s.GroupIO {
		b.coverage = 1
	}
	b.apps = sortedTotals(s.Apps.sums())
	b.frames = c.pack([]sample{s})
	return b
}

func combine(rows window, c *compressor) *block {
	if len(rows) == 1 {
		return rows[0]
	}
	b := &block{start: rows[0].start, end: rows.last(), interval: rows[0].interval, stats: map[string]statistic{}, network: rows.networkCounts()}
	for i, r := range rows {
		if i > 0 && r.start-rows[i-1].end > float64(3*r.interval) {
			b.gaps = append(b.gaps, [2]float64{rows[i-1].end, r.start})
		}
		b.gaps = append(b.gaps, r.gaps...)
		b.seconds += r.seconds
		b.count += r.count
		b.coverage += r.coverage
		for key, stat := range r.stats {
			b.stats[key] = b.stats[key].plus(stat)
		}
		for i, stat := range r.cores {
			if i >= len(b.cores) {
				b.cores = append(b.cores, statistic{})
			}
			b.cores[i] = b.cores[i].plus(stat)
		}
	}
	b.apps = sortedTotals(rows.appSums(nil))
	b.volumes = rows.volumes()
	for _, g := range rows.groupSums() {
		b.groups = append(b.groups, g)
	}
	wanted := map[float64]bool{b.end: true}
	for _, stat := range b.stats {
		wanted[stat.peak.stamp] = true
	}
	b.compactGPUs(rows, wanted)
	var keep []sample
	for _, r := range rows {
		if !slices.ContainsFunc(r.stamps, func(t float64) bool { return wanted[t] }) {
			continue
		}
		for _, f := range r.samples() {
			if wanted[f.Time] {
				b.stamps = append(b.stamps, f.Time)
				keep = append(keep, f)
			}
		}
	}
	b.indexSparse(keep)
	b.frames = c.pack(keep)
	return b
}

// A retained frame can lack a latency reading, a drive or a particular
// GPU counter. Index only metric gaps so hovering never unpacks snapshots.
func (b *block) indexSparse(keep []sample) {
	for _, s := range keep {
		for key := range s.readings() {
			if b.stats[key].count < b.count {
				b.record(key, s.Time)
			}
		}
		for _, frame := range s.GPUs {
			id := frame.Info.Index
			for key, value := range frame.Usage.readings() {
				if value != nil && b.gpus[id].stats[key].count < b.count {
					b.record(key+":"+strconv.Itoa(id), s.Time)
				}
			}
		}
	}
}

func (b *block) record(key string, stamp float64) {
	if b.sparse == nil {
		b.sparse = make(map[string][]float64)
	}
	b.sparse[key] = append(b.sparse[key], stamp)
}

// Pin the closest available observation to the midpoint of an average.
// All valid metrics retain at least their peak when a block is compacted.
func (c gpuSelection) midpoint(group window, key string) float64 {
	center := (group[0].start + group.last()) / 2
	best, distance := group.last(), math.Inf(1)
	index := key
	if gpuMetric(key) && c.SelectedGPU != nil {
		index += ":" + strconv.Itoa(*c.SelectedGPU)
	}
	for _, b := range group {
		stats := b.stats
		if index != key {
			g := b.gpus[*c.SelectedGPU]
			if g == nil {
				continue
			}
			stats = g.stats
		}
		count := stats[key].count
		if count == 0 {
			continue
		}
		stamps := b.stamps
		if count < b.count {
			stamps = b.sparse[index]
		}
		for _, stamp := range stamps {
			if d := math.Abs(stamp - center); d < distance {
				best, distance = stamp, d
			}
		}
	}
	return best
}

type history struct {
	mu    sync.RWMutex
	tiers [3]window // newest full samples, one-minute blocks, five-minute blocks
	used  int
	codec compressor
}

func (h *history) pop(i int) *block {
	r := h.tiers[i][0]
	h.tiers[i][0] = nil
	h.tiers[i] = h.tiers[i][1:]
	h.used -= r.size()
	return r
}

func (h *history) push(i int, b *block) {
	h.tiers[i] = append(h.tiers[i], b)
	h.used += b.size()
}

func (h *history) compact(i int, until, width float64) {
	for len(h.tiers[i]) > 0 && h.tiers[i][0].start+width <= until {
		stop := h.tiers[i][0].start + width
		group := window{h.pop(i)}
		for len(h.tiers[i]) > 0 && h.tiers[i][0].end < stop {
			group = append(group, h.pop(i))
		}
		h.push(i+1, combine(group, &h.codec))
	}
}

// The sampler is the only writer. Snapshots copy just block pointers.
func (h *history) add(s sample) float64 {
	b := single(s, &h.codec)
	h.mu.Lock()
	defer h.mu.Unlock()
	now := s.Time
	if len(h.tiers[0]) > 0 && now <= h.tiers[0].last() {
		h.tiers = [3]window{}
		h.used = 0
	}
	h.push(0, b)
	h.compact(0, now-3600, 60)
	h.compact(1, now-21600, 300)
	for i := len(h.tiers) - 1; i >= 0; i-- {
		for len(h.tiers[i]) > 0 && (i != 0 || len(h.tiers[0]) > 1) {
			if h.tiers[i][0].end >= now-day && h.used <= maxHistory {
				break
			}
			h.pop(i)
		}
	}
	best := s.Usage.CPU
	for i := len(h.tiers[0]) - 1; i >= 0; i-- {
		row := h.tiers[0][i]
		if row.end < now-300 {
			break
		}
		best = max(best, row.stats["cpu"].peak.value)
	}
	return best
}

func (h *history) rows() window {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return slices.Concat(h.tiers[2], h.tiers[1], h.tiers[0])
}

func (w window) last() float64 { return w[len(w)-1].end }
func (w window) count() int {
	n := 0
	for _, b := range w {
		n += b.count
	}
	return n
}

func (w window) groupSums() map[groupKey]groupRate {
	out := map[groupKey]groupRate{}
	for _, b := range w {
		for _, g := range b.groups {
			a := out[g.groupKey]
			a.groupKey = g.groupKey
			a.Read += g.Read
			a.Write += g.Write
			out[g.groupKey] = a
		}
	}
	return out
}

func (w window) appSums(device *int) map[string]values {
	totals := map[string]values{}
	for _, b := range w {
		apps := b.apps
		if device != nil {
			g := b.gpus[*device]
			if g == nil {
				continue
			}
			apps = g.apps
		}
		for _, app := range apps {
			sum := totals[app.name]
			for i, v := range app.sum {
				sum[i] += float64(v)
			}
			totals[app.name] = sum
		}
	}
	return totals
}

func (w window) between(start, end float64) window {
	var result window
	var c compressor
	for _, b := range w {
		if b.end < start || b.start > end {
			continue
		}
		if b.start >= start && b.end <= end {
			result = append(result, b)
			continue
		}
		// Only actual retained frames can represent a partially covered block.
		for _, s := range b.samples() {
			if s.Time >= start && s.Time <= end {
				result = append(result, single(s, &c))
			}
		}
	}
	return result
}

func (w window) nearest(stamp float64) sample {
	i := sort.Search(len(w), func(i int) bool { return w[i].end >= stamp })
	best := math.Inf(1)
	var chosen *block
	var index int
	for _, b := range w[max(0, i-1):min(len(w), i+1)] {
		for j, t := range b.stamps {
			if diff := math.Abs(stamp - t); diff < best {
				best, chosen, index = diff, b, j
			}
		}
	}
	return chosen.samples()[index]
}

func (w window) buckets(start, end float64) []window {
	var groups []window
	previous := -1
	for _, b := range w {
		pos := int(math.Round((b.end - start) * (maxPoints - 1) / max(1, end-start)))
		if pos != previous {
			groups = append(groups, window{})
			previous = pos
		}
		j := len(groups) - 1
		groups[j] = append(groups[j], b)
	}
	return groups
}

func (c gpuSelection) measure(w window, key, app string) statistic {
	var out statistic
	isGPU := gpuMetric(key)
	metric, dev, scoped := strings.Cut(key, ":")
	idx := slices.Index(appMetrics[:], metric)
	if app != "" && idx < 0 {
		return out
	}
	for _, b := range w {
		stats, apps, count := b.stats, b.apps, b.count
		if isGPU {
			if c.SelectedGPU == nil {
				return out
			}
			g := b.gpus[*c.SelectedGPU]
			if g == nil || g.stats[key].count == 0 {
				continue
			}
			stats, apps, count = g.stats, g.apps, g.stats[key].count
		}
		if app == "" {
			out = out.plus(stats[key])
			continue
		}
		var sum float64
		if metric == "down" || metric == "up" {
			count = b.network.samples(app)
			if count == 0 {
				continue
			}
		}
		if scoped {
			count = min(b.coverage, stats[key].count)
			if count == 0 {
				continue
			}
			for _, g := range b.groups {
				if g.Drive == dev && g.Name == app {
					sum = g.value(metric)
					break
				}
			}
		} else if pos, found := slices.BinarySearchFunc(apps, app, func(a appTotal, name string) int { return strings.Compare(a.name, name) }); found {
			sum = float64(apps[pos].sum[idx])
		}
		// Compaction preserves application sums, never individual peaks.
		stat := statistic{sum: sum, count: count}
		if b.count == 1 {
			stat.peak = peak{round(sum, 1000), b.end}
		}
		out = out.plus(stat)
	}
	return out
}

package main

import (
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
)

// "some" measures wall time with at least one stalled task. Take deltas
// of the cumulative microseconds so each value covers the graph interval.
type stalls map[string]uint64

func (fs linux) pressure() stalls {
	out := stalls{}
	for _, name := range []string{"cpu", "memory", "io"} {
		for _, line := range strings.Split(text(fs.proc+"/pressure/"+name), "\n") {
			if strings.HasPrefix(line, "some ") {
				if total, ok := field(line, "total="); ok {
					out[name] = total
				}
			}
		}
	}
	return out
}

func (s stalls) rate(key string, old stalls, seconds float64) *float64 {
	n, ok := s[key]
	p, was := old[key]
	if !ok || !was || n < p || seconds <= 0 {
		return nil
	}
	v := round(min(100, float64(n-p)/seconds/10000), 100)
	return &v
}

// Linux diskstats counts completed reads/writes and milliseconds spent
// on them. Sum both counters before dividing for a weighted machine rate.
type diskTime struct{ ops, ms uint64 }

func (t diskTime) average() *float64 {
	if t.ops == 0 {
		return nil
	}
	avg := round(float64(t.ms)/float64(t.ops), 1000)
	return &avg
}

type groupKey struct {
	Drive string `json:"drive"`
	Name  string `json:"name"`
}
type groupRate struct {
	groupKey
	Read  float64 `json:"read"`
	Write float64 `json:"write"`
}

func (g groupRate) value(direction string) float64 {
	switch direction {
	case "read":
		return g.Read
	case "write":
		return g.Write
	}
	return 0
}

type groupID struct {
	inode       uint64
	drive, unit string
}
type groupCounters map[groupID]counters

// cgroup v2 IO counters include descendants. Use only the deepest service
// or scope in each branch. An inode change starts a fresh baseline.
func (fs linux) groupCounters(devices map[string]string) groupCounters {
	root := fs.sys + "/fs/cgroup"
	if len(devices) == 0 || !exists(root+"/cgroup.controllers") {
		return nil
	}
	var result groupCounters
	var visit func(string) bool
	visit = func(dir string) bool {
		entries, err := os.ReadDir(dir)
		if err != nil {
			return false
		}
		child := false
		for _, e := range entries {
			if e.IsDir() && visit(filepath.Join(dir, e.Name())) {
				child = true
			}
		}
		unit := filepath.Base(dir)
		if child || !(strings.HasSuffix(unit, ".scope") || strings.HasSuffix(unit, ".service")) {
			return child
		}
		info, err := os.Stat(dir)
		if err != nil {
			return true
		}
		data, err := os.ReadFile(dir + "/io.stat")
		if err != nil {
			return true
		}
		if result == nil {
			result = groupCounters{}
		}
		for _, line := range strings.Split(string(data), "\n") {
			id, _, _ := strings.Cut(line, " ")
			drive := devices[id]
			if drive == "" {
				continue
			}
			r, rok := field(line, "rbytes=")
			w, wok := field(line, "wbytes=")
			if rok && wok {
				result[groupID{info.Sys().(*syscall.Stat_t).Ino, drive, unit}] = counters{r, w}
			}
		}
		return true
	}
	visit(root)
	return result
}

var appScope = regexp.MustCompile("^app-(.+)-[0-9]+$")

func groupLabel(unit string, names map[string]string) string {
	base := strings.TrimSuffix(strings.TrimSuffix(unit, ".scope"), ".service")
	if id, ok := strings.CutPrefix(base, "docker-"); ok && len(id) == 64 {
		if name := names[id]; name != "" {
			return clean(name)
		}
		return "Docker " + id[:12]
	}
	if strings.HasPrefix(base, "session-") {
		if _, err := strconv.Atoi(base[8:]); err == nil {
			return "Desktop session"
		}
	}
	return clean(appScope.ReplaceAllString(base, "$1"))
}

// Only active group/device pairs enter history. Never divide the group's
// bytes among its PIDs: the kernel does not provide that split.
func (now groupCounters) rates(old groupCounters, names map[string]string, seconds float64) []groupRate {
	sums := map[groupKey]groupRate{}
	for id, c := range now {
		prev, ok := old[id]
		if !ok || c == prev {
			continue
		}
		r, w := c.rates(prev, seconds)
		if r == 0 && w == 0 {
			continue
		}
		key := groupKey{id.drive, groupLabel(id.unit, names)}
		g := sums[key]
		g.groupKey = key
		g.Read += round(r, 1)
		g.Write += round(w, 1)
		sums[key] = g
	}
	var rows []groupRate
	for _, g := range sums {
		rows = append(rows, g)
	}
	return rows
}

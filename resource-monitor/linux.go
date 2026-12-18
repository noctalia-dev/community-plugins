package main

import (
	"encoding/binary"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
)

// All paths are relative to the mounted Linux filesystems. This also lets
// tests exercise the readers against a small synthetic /proc and /sys.
type linux struct{ proc, sys string }

func text(path string) string {
	data, _ := os.ReadFile(path)
	return strings.TrimSpace(string(data))
}

func exists(path string) bool { _, err := os.Stat(path); return err == nil }
func number(s string) uint64  { n, _ := strconv.ParseUint(s, 10, 64); return n }
func ticksPerSecond() float64 {
	// Linux supplies AT_CLKTCK as native words. No libc or getconf needed.
	data, _ := os.ReadFile("/proc/self/auxv")
	size := strconv.IntSize / 8
	word := func(b []byte) uint64 {
		if size == 4 {
			return uint64(binary.NativeEndian.Uint32(b))
		}
		return binary.NativeEndian.Uint64(b)
	}
	for len(data) >= 2*size {
		if word(data) == 17 && word(data[size:]) > 0 {
			return float64(word(data[size:]))
		}
		data = data[2*size:]
	}
	return 100
}

// Only system batteries count. Wireless peripherals can be discharging
// on a desktop. Some laptops expose AC state but no usable battery status.
func (fs linux) onBattery() bool {
	supplies, _ := filepath.Glob(fs.sys + "/class/power_supply/*")
	var battery, offline, online bool
	for _, dir := range supplies {
		if text(dir+"/scope") == "Device" {
			continue
		}
		if text(dir+"/type") == "Battery" {
			if text(dir+"/present") == "0" {
				continue
			}
			battery = true
			switch text(dir + "/status") {
			case "Discharging":
				return true
			case "Charging":
				online = true
			}
		} else {
			switch text(dir + "/online") {
			case "0":
				offline = true
			case "1", "2":
				online = true
			}
		}
	}
	return battery && offline && !online
}

type cpuTime struct{ total, idle uint64 }
type cpuTimes map[int]cpuTime

func (fs linux) cpus() cpuTimes {
	out := cpuTimes{}
	for _, line := range strings.Split(text(fs.proc+"/stat"), "\n") {
		if !strings.HasPrefix(line, "cpu") {
			break
		}
		f := strings.Fields(line)
		if len(f) < 6 || f[0] == "cpu" {
			continue
		}
		id, err := strconv.Atoi(f[0][3:])
		if err != nil {
			continue
		}
		var c cpuTime
		for _, s := range f[1:min(len(f), 9)] {
			c.total += number(s)
		}
		c.idle = number(f[4]) + number(f[5])
		out[id] = c
	}
	return out
}

func (fs linux) topology(ids []int) [][]int {
	groups := map[string]int{}
	var cores [][]int
	for _, id := range ids {
		mask := text(fmt.Sprintf("%s/devices/system/cpu/cpu%d/topology/thread_siblings_list", fs.sys, id))
		if idx, ok := groups[mask]; ok && mask != "" {
			cores[idx] = append(cores[idx], id)
		} else {
			groups[mask] = len(cores)
			cores = append(cores, []int{id})
		}
	}
	return cores
}

func delta(now, prev uint64) float64 {
	if now < prev {
		return 0
	}
	return float64(now - prev)
}

func (fs linux) memory() (usage, error) {
	m := map[string]float64{}
	for _, line := range strings.Split(text(fs.proc+"/meminfo"), "\n") {
		f := strings.Fields(line)
		if len(f) >= 2 {
			m[f[0]] = float64(number(f[1])) * 1024
		}
	}
	available, ok := m["MemAvailable:"]
	if !ok || m["MemTotal:"] <= 0 {
		return usage{}, fmt.Errorf("missing memory counters")
	}
	return usage{
		Apps: m["AnonPages:"], Cache: max(0, m["Cached:"]+m["SReclaimable:"]+m["Buffers:"]-m["Shmem:"]),
		Available: available, RAMTotal: m["MemTotal:"], RAM: m["MemTotal:"] - available,
		SwapTotal: m["SwapTotal:"], Swap: m["SwapTotal:"] - m["SwapFree:"],
	}, nil
}

func (fs linux) temperature() *float64 {
	var hottest *float64
	paths, _ := filepath.Glob(fs.sys + "/class/hwmon/*/name")
	for _, path := range paths {
		switch text(path) {
		case "k10temp", "zenpower", "coretemp", "cpu_thermal":
			t, err := strconv.Atoi(text(filepath.Dir(path) + "/temp1_input"))
			if err == nil {
				degrees := round(float64(t)/1000, 1)
				if hottest == nil || degrees > *hottest {
					hottest = &degrees
				}
			}
		}
	}
	return hottest
}

type counters struct{ in, out uint64 }

func (c counters) rates(old counters, seconds float64) (float64, float64) {
	return delta(c.in, old.in) / seconds, delta(c.out, old.out) / seconds
}

type devices map[string]counters

func interfaces(path string) devices {
	out := devices{}
	for _, line := range strings.Split(text(path), "\n") {
		name, data, ok := strings.Cut(line, ":")
		if !ok {
			continue
		}
		name = strings.TrimSpace(name)
		f := strings.Fields(data)
		if len(f) >= 9 && name != "lo" {
			out[name] = counters{number(f[0]), number(f[8])}
		}
	}
	return out
}

func (fs linux) network() (devices, map[string]bool) {
	all := interfaces(fs.proc + "/net/dev")
	physical := map[string]bool{}
	for name := range all {
		if exists(fs.sys + "/class/net/" + name + "/device") {
			physical[name] = true
		}
	}
	return all, physical
}

func (fs linux) disks(o *observation) devices {
	o.timing = map[string]diskTime{}
	ids := map[string]string{}
	result := devices{}
	for _, line := range strings.Split(text(fs.proc+"/diskstats"), "\n") {
		f := strings.Fields(line)
		if len(f) >= 11 && exists(fs.sys+"/block/"+f[2]+"/device") {
			ids[f[0]+":"+f[1]] = f[2]
			o.timing[f[2]] = diskTime{number(f[3]) + number(f[7]), number(f[6]) + number(f[10])}
			result[f[2]] = counters{number(f[5]) * 512, number(f[9]) * 512}
		}
	}
	o.groups = fs.groupCounters(ids)
	return result
}

func (h *hardware) transfers(now, old observation, seconds float64) {
	for name, c := range now.network {
		prev, ok := old.network[name]
		if !ok {
			continue
		}
		rx, tx := c.rates(prev, seconds)
		link := linkRate{name, round(rx, 1), round(tx, 1), !now.physical[name]}
		h.Interfaces = append(h.Interfaces, link)
		// Do not count forwarded traffic a second time on bridges, VPNs and veth pairs.
		if !link.Virtual || len(now.physical) == 0 {
			h.Usage.Down += link.Down
			h.Usage.Up += link.Up
		}
	}
	slices.SortFunc(h.Interfaces, func(a, b linkRate) int { return strings.Compare(a.Name, b.Name) })
	var total diskTime
	h.Drives = make([]drive, 0, len(now.disks))
	for name, c := range now.disks {
		d := drive{Name: name, ReadBytes: c.in, Written: c.out}
		if prev, ok := old.disks[name]; ok {
			r, w := c.rates(prev, seconds)
			d.Read, d.Write = round(r, 1), round(w, 1)
			if prev, ok := old.timing[name]; ok {
				cur := now.timing[name]
				if cur.ops >= prev.ops && cur.ms >= prev.ms {
					diff := diskTime{cur.ops - prev.ops, cur.ms - prev.ms}
					d.Latency = diff.average()
					total.ops += diff.ops
					total.ms += diff.ms
				}
			}
		}
		h.Drives = append(h.Drives, d)
		h.Usage.Read += d.Read
		h.Usage.Write += d.Write
	}
	h.Usage.Latency = total.average()
	slices.SortFunc(h.Drives, func(a, b drive) int { return strings.Compare(a.Name, b.Name) })
}

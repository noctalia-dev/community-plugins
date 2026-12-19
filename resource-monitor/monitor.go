package main

import (
	"context"
	"slices"
	"strconv"
	"strings"
	"time"
)

type options struct {
	interval                                int
	noGPU, gpuOnBattery, noTCP, docker, pss bool
}

type observation struct {
	boot           float64
	ids            []int
	cpus           cpuTimes
	procs          processes
	disks, network devices
	physical       map[string]bool
	traffic        traffic
	tcpReady       bool
	pressure       stalls
	timing         map[string]diskTime
	groups         groupCounters
}

func (fs linux) observe(prev processes, pss bool) observation {
	procs := fs.processes(prev, pss)
	cpus := fs.cpus()
	var ids []int
	for id := range cpus {
		ids = append(ids, id)
	}
	slices.Sort(ids)
	// Uptime includes time spent suspended, unlike Go's monotonic clock.
	uptime, _, _ := strings.Cut(text(fs.proc+"/uptime"), " ")
	boot, _ := strconv.ParseFloat(uptime, 64)
	o := observation{boot: boot, ids: ids, cpus: cpus, procs: procs, pressure: fs.pressure()}
	o.network, o.physical = fs.network()
	o.disks = fs.disks(&o)
	return o
}

func (o observation) elapsed(prev observation, interval int) float64 {
	seconds := o.boot - prev.boot
	if prev.boot <= 0 || seconds <= 0 || seconds >= float64(interval*3) || len(o.ids) == 0 || !slices.Equal(o.ids, prev.ids) {
		return 0
	}
	return seconds
}

func (h *hardware) cpuUsage(now, old observation) {
	h.IDs = now.ids
	for _, id := range h.IDs {
		c, p := now.cpus[id], old.cpus[id]
		elapsed := delta(c.total, p.total)
		load := 0.0
		if elapsed > 0 {
			load = round(100*max(0, elapsed-delta(c.idle, p.idle))/elapsed, 10)
		}
		h.Threads = append(h.Threads, load)
		h.Usage.CPU += load
	}
	h.Usage.CPU = round(h.Usage.CPU/float64(len(h.IDs)), 10)
}

func monitor(ctx context.Context, fs linux, opt options, emit func(sample) error) error {
	var tcp, docker helper
	if !opt.noTCP {
		tcp.command = "ss"
	}
	if opt.docker {
		docker.command = "docker"
	}
	var graphics gpuWatcher
	defer graphics.close()
	devices := gpuRegistry{}
	hz := ticksPerSecond()
	ticker := time.NewTicker(time.Duration(opt.interval) * time.Second)
	defer ticker.Stop()
	var old observation
	var groups containers
	var labels map[string]linkLabel
	var refresh time.Time
	var cores [][]int
	for ctx.Err() == nil {
		paused := !opt.noGPU && !opt.gpuOnBattery && fs.onBattery()
		graphics.enable(ctx, opt.interval, !opt.noGPU && !paused)
		if time.Now().After(refresh) {
			if docker.command != "" {
				groups = docker.containers(ctx)
			}
			labels = fs.linkNames(groups.bridges)
			refresh = time.Now().Add(time.Minute)
		}
		now := fs.observe(old.procs, opt.pss)
		now.traffic = parseTCP(tcp.output(ctx, "-tinpHeO"))
		now.tcpReady = tcp.available()
		fs.addContainers(now.traffic, groups.groups)
		if !slices.Equal(now.ids, old.ids) {
			cores = fs.topology(now.ids)
		}
		seconds := now.elapsed(old, opt.interval)
		if mem, err := fs.memory(); err == nil && seconds > 0 {
			h := hardware{LinkNames: labels, PreferPSS: opt.pss, Seconds: round(seconds, 1000), GPUPaused: paused, Interval: opt.interval, Usage: mem, Cores: cores, TCP: now.tcpReady && old.tcpReady, Docker: docker.available()}
			h.cpuUsage(now, old)
			h.Usage.CPUTemp = fs.temperature()
			h.transfers(now, old, seconds)
			a := activity{}
			a.addProcesses(now.procs, old.procs, seconds, hz, old.boot, len(now.ids))
			a.addNetwork(now.traffic, old.traffic, now.procs, seconds)
			h.Usage.CPUPressure = now.pressure.rate("cpu", old.pressure, seconds)
			h.Usage.MemoryPressure = now.pressure.rate("memory", old.pressure, seconds)
			h.Usage.IOPressure = now.pressure.rate("io", old.pressure, seconds)
			h.GroupIO = now.groups != nil && old.groups != nil
			s := sample{hardware: h, Time: float64(time.Now().UnixMilli()) / 1000, Apps: a.group(now.procs, groups.names), Groups: now.groups.rates(old.groups, groups.names, seconds)}
			for id, conn := range now.traffic {
				if _, ok := old.traffic[id]; ok && strings.HasPrefix(id, "docker:") {
					s.NetworkGroups = append(s.NetworkGroups, clean(conn.owner.name))
				}
			}
			slices.Sort(s.NetworkGroups)
			s.GPUs = devices.collect(graphics.latest.Load(), opt.interval, now.procs, groups.names)
			if err := emit(s); err != nil {
				return err
			}
		}
		old = now
		select {
		case <-ctx.Done():
			return nil
		case <-ticker.C:
		}
	}
	return nil
}

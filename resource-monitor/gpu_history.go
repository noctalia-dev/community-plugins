package main

import (
	"cmp"
	"slices"
)

// Device numbers belong to a sampler session. The catalog spans retained
// history, so unplugging a GPU or zooming into a gap cannot change the pin.
type gpuSelection struct {
	GPUs        []gpuInfo `json:"gpus,omitempty"`
	SelectedGPU *int      `json:"selectedGPU,omitempty"`
}

func (w window) selectGPU(want *int) gpuSelection {
	known := map[int]gpuInfo{}
	for _, b := range w {
		for id, g := range b.gpus {
			known[id] = g.info
		}
	}
	var c gpuSelection
	for _, info := range known {
		c.GPUs = append(c.GPUs, info)
	}
	slices.SortFunc(c.GPUs, func(a, b gpuInfo) int { return cmp.Compare(a.Index, b.Index) })
	if len(c.GPUs) > 0 {
		c.SelectedGPU = &c.GPUs[0].Index
		if want != nil {
			if _, ok := known[*want]; ok {
				c.SelectedGPU = want
			}
		}
	}
	return c
}

// Project only the selected readings. Keep the original frames intact so
// switching devices can reuse the same pinned instant.
func (c gpuSelection) project(s sample) sample {
	s.Usage.gpuUsage = gpuUsage{}
	s.gpuApps = nil
	if c.SelectedGPU != nil {
		for _, frame := range s.GPUs {
			if frame.Info.Index == *c.SelectedGPU {
				s.Usage.gpuUsage = frame.Usage
				s.Usage.Adapter = frame.Info.Name
				s.gpuApps = frame.Apps
				break
			}
		}
	}
	return s
}

type gpuBlock struct {
	info  gpuInfo
	stats map[string]statistic
	apps  []appTotal
}

func (b *block) addGPU(frame gpuFrame, t float64) {
	if b.gpus == nil {
		b.gpus = map[int]*gpuBlock{}
	}
	g := &gpuBlock{info: frame.Info, stats: map[string]statistic{}, apps: sortedTotals(frame.Apps.sums())}
	for key, value := range frame.Usage.readings() {
		if value != nil {
			g.stats[key] = statistic{*value, 1, peak{*value, t}}
			continue
		}
		// A driver can report process data without the device counter.
		// Match the valid sample count used for averages after compaction.
		i := slices.Index(appMetrics[:], key)
		for j := range g.apps {
			g.apps[j].sum[i] = 0
		}
	}
	b.gpus[frame.Info.Index] = g
}

func (b *block) compactGPUs(rows window, wanted map[float64]bool) {
	for _, info := range rows.selectGPU(nil).GPUs {
		if b.gpus == nil {
			b.gpus = map[int]*gpuBlock{}
		}
		g := &gpuBlock{info: info, stats: map[string]statistic{}, apps: sortedTotals(rows.appSums(&info.Index))}
		for _, r := range rows {
			if other := r.gpus[info.Index]; other != nil {
				for key, s := range other.stats {
					g.stats[key] = g.stats[key].plus(s)
				}
			}
		}
		for _, s := range g.stats {
			wanted[s.peak.stamp] = true
		}
		b.gpus[info.Index] = g
	}
}

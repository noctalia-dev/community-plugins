package main

import (
	"cmp"
	"errors"
	"math"
	"regexp"
	"slices"
	"time"
)

type query struct {
	Export   bool   `json:"export,omitempty"`
	GPU      *int   `json:"gpu,omitempty"`
	Since    string `json:"since,omitempty"`
	At       string `json:"at,omitempty"`
	Metric   string `json:"metric,omitempty"`
	Drive    string `json:"drive,omitempty"`
	Top      int    `json:"top"`
	Timeline bool   `json:"timeline,omitempty"`
}

var durationPattern = regexp.MustCompile(`^[0-9]{1,5}[smh]$`)

func (q query) validate() (float64, error) {
	duration, err := time.ParseDuration(q.Since)
	switch {
	case !durationPattern.MatchString(q.Since) || err != nil || duration < time.Second || duration > 24*time.Hour || q.Top < 0 || q.Top > 30:
		return 0, errors.New("use 1s through 24h and --top 0 through 30")
	case q.Metric != "" && !slices.Contains(metrics[:], q.Metric):
		return 0, errors.New("unknown metric")
	case q.Drive != "" && q.Metric != "read" && q.Metric != "write" && q.Metric != "latency":
		return 0, errors.New("choose --metric read, write or latency with --drive")
	case q.Timeline && (q.Metric == "" || q.At != ""):
		return 0, errors.New("--timeline requires a range and one --metric")
	}
	return duration.Seconds(), nil
}

func timestamp(t float64) time.Time { return time.UnixMilli(int64(math.Round(t * 1000))) }
func local(t float64) string        { return timestamp(t).Format("2006-01-02T15:04:05.000-07:00") }

type reportSample struct {
	hardware
	Time string `json:"time"`
}

type report struct {
	gpuSelection
	Available       [2]string               `json:"available"`
	Zone            string                  `json:"zone"`
	Units           string                  `json:"units"`
	Scope           string                  `json:"scope"`
	Sample          reportSample            `json:"sample"`
	Requested       string                  `json:"requested,omitempty"`
	OffsetSeconds   *float64                `json:"offsetSeconds,omitempty"`
	Since           string                  `json:"since,omitempty"`
	FromTime        string                  `json:"fromTime,omitempty"`
	Partial         *bool                   `json:"partial,omitempty"`
	IncludesRollups *bool                   `json:"includesRollups,omitempty"`
	Metrics         map[string]metricReport `json:"metrics"`
	Error           string                  `json:"error,omitempty"`
}

type metricReport struct {
	Value *float64  `json:"value,omitempty"`
	Apps  *[]appRow `json:"apps,omitempty"`
	*RangeReport
}

// RangeReport is absent from point-in-time queries. A nil Current means a
// sensor was present during the window but missing at its end.
type RangeReport struct {
	Current  *float64 `json:"current"`
	Peak     *float64 `json:"peak,omitempty"`
	PeakTime string   `json:"peakTime,omitempty"`
	Average  *float64 `json:"average,omitempty"`
	Timeline []period `json:"timeline,omitempty"`

	AppsAtPeak    *[]appRow     `json:"appsAtPeak,omitempty"`
	AppsByAverage *[]averageRow `json:"appsByAverage,omitempty"`
}

type period struct {
	End      string   `json:"end"`
	Average  *float64 `json:"average"`
	Peak     *float64 `json:"peak"`
	PeakTime *string  `json:"peakTime"`
}

type appRow struct {
	Name  string         `json:"name"`
	Value float64        `json:"value"`
	PIDs  []int          `json:"pids,omitempty"`
	Roles map[int]string `json:"roles,omitempty"`
}

type averageRow struct {
	Name    string  `json:"name"`
	Average float64 `json:"average"`
}

func topApps(s sample, key string, n int) []appRow {
	result := []appRow{}
	if n == 0 {
		return result
	}
	for _, r := range s.rankings(key, "") {
		row := appRow{Name: r.Name, Value: r.Value}
		for _, p := range r.Members[:min(10, len(r.Members))] {
			row.PIDs = append(row.PIDs, p.PID)
			if p.Role != "" {
				if row.Roles == nil {
					row.Roles = make(map[int]string)
				}
				row.Roles[p.PID] = p.Role
			}
		}
		result = append(result, row)
		if len(result) == n {
			break
		}
	}
	return result
}

func averages(totals map[string]values, index, n, top int, network networkCounts) []averageRow {
	out := []averageRow{}
	for name, v := range totals {
		if v[index] > 0 {
			count := n
			if index == down || index == up {
				count = network.samples(name)
			}
			if count > 0 {
				out = append(out, averageRow{name, round(v[index]/float64(count), 1000)})
			}
		}
	}
	slices.SortFunc(out, func(a, b averageRow) int {
		return cmp.Or(cmp.Compare(b.Average, a.Average), cmp.Compare(a.Name, b.Name))
	})
	return out[:min(top, len(out))]
}

func summaryPeriod(end float64, stat statistic) period {
	p := period{End: local(end), Average: stat.mean()}
	if stat.count > 0 {
		t := local(stat.peak.stamp)
		p.Peak, p.PeakTime = &stat.peak.value, &t
	}
	return p
}

func (c gpuSelection) timeline(rows window, start, end float64, key string) []period {
	var data []period
	for _, g := range rows.buckets(start, end) {
		data = append(data, summaryPeriod(g.last(), c.measure(g, key, "")))
	}
	return data
}

func summarize(rows window, q query) (report, error) {
	seconds, err := q.validate()
	if err != nil {
		return report{}, err
	}
	if len(rows) == 0 {
		return report{}, errors.New("waiting for the first sample")
	}
	first, end := rows[0].start, rows.last()
	zone, _ := timestamp(end).Zone()
	selection := rows.selectGPU(q.GPU)
	if q.GPU != nil && (selection.SelectedGPU == nil || *q.GPU != *selection.SelectedGPU) {
		return report{}, errors.New("unknown GPU index, check gpus in an unfiltered report")
	}
	r := report{gpuSelection: selection,
		Available: [2]string{local(first), local(end)}, Zone: zone,
		Units:   reportUnits,
		Scope:   reportScope,
		Metrics: map[string]metricReport{},
	}
	start := max(first, end-seconds)
	var chosen sample
	var totals, gpuTotals map[string]values
	var network networkCounts
	if q.At != "" {
		when, err := time.Parse(time.RFC3339Nano, q.At)
		if err != nil || when.Before(timestamp(first)) || when.After(timestamp(end)) {
			return report{}, errors.New("use an ISO timestamp with UTC offset inside the available history")
		}
		stamp := float64(when.Unix()) + float64(when.Nanosecond())/1e9
		chosen = rows.nearest(stamp)
		offset := round(chosen.Time-stamp, 1000)
		r.Requested, r.OffsetSeconds = q.At, &offset
	} else {
		rows = rows.between(start, end)
		chosen = rows.nearest(end)
		partial, coarse := first > end-seconds, rows.count() > len(rows)
		r.Since, r.FromTime, r.Partial, r.IncludesRollups = q.Since, local(start), &partial, &coarse
		if q.Top > 0 && q.Drive != "" {
			totals = map[string]values{}
			for key, g := range rows.groupSums() {
				if key.Drive == q.Drive {
					totals[key.Name] = values{read: g.Read, write: g.Write}
				}
			}
		} else if q.Top > 0 {
			totals = rows.appSums(nil)
			if q.Metric == "" || q.Metric == "down" || q.Metric == "up" {
				network = rows.networkCounts()
			}
			if r.SelectedGPU != nil && (q.Metric == "" || gpuMetric(q.Metric)) {
				gpuTotals = rows.appSums(r.SelectedGPU)
			}
		}
	}
	chosen = r.project(chosen)
	r.Sample = reportSample{chosen.hardware, local(chosen.Time)}
	readings := chosen.readings()
	for i, metric := range metrics {
		if q.Metric != "" && metric != q.Metric {
			continue
		}
		key := metric
		if q.Drive != "" {
			key += ":" + q.Drive
		}
		current, ok := readings[key]
		if q.At != "" {
			if !ok {
				continue
			}
			apps := topApps(chosen, key, q.Top)
			r.Metrics[key] = metricReport{Value: &current, Apps: &apps}
			continue
		}
		stat := r.measure(rows, key, "")
		if stat.count == 0 {
			continue
		}
		var value *float64
		if ok {
			value = &current
		}
		entry := metricReport{RangeReport: &RangeReport{
			Current: value, Peak: &stat.peak.value,
			PeakTime: local(stat.peak.stamp), Average: stat.mean(),
		}}
		if q.Timeline {
			entry.Timeline = r.timeline(rows, start, end, key)
		}
		apps := []appRow{}
		if q.Top > 0 && i < len(appMetrics) {
			apps = topApps(r.project(rows.nearest(stat.peak.stamp)), key, q.Top)
			count := rows.count()
			if q.Drive != "" {
				count = 0
				for _, b := range rows {
					count += min(b.coverage, b.stats[key].count)
				}
			}
			sums := totals
			if gpuMetric(metric) {
				sums, count = gpuTotals, stat.count
			}
			avg := averages(sums, i, max(1, count), q.Top, network)
			entry.AppsByAverage = &avg
		}
		entry.AppsAtPeak = &apps
		r.Metrics[key] = entry
	}
	if len(r.Metrics) == 0 {
		return report{}, errors.New("no matching readings, check available drives and sensors")
	}
	return r, nil
}

const reportUnits = "CPU, GPU, video and pressure in %. Pressure measures time with at least one stalled task. Latency in ms per completed read or write, averaged per sampling interval. Memory in bytes, transfers in bytes/s. Drive readBytes and written count bytes since boot or attachment."

const reportScope = "Period totals are estimated bytes over observed intervals. Process memory uses RSS unless preferPSS is set, in which case readable PSS replaces RSS. Network app rankings cover all interfaces. Process I/O covers all drives. Device-specific read and write rankings estimate cgroup v2 activity, with no PID split. Coverage can be partial. Caching, permissions and child I/O affect attribution. Use device counters for totals."

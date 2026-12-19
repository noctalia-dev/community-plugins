package main

import (
	"cmp"
	"encoding/json"
)

// Freeze the report alongside the rendered view. Copying is then a local
// clipboard action, even if a pinned frame has since aged out of history.
type panelReport struct {
	DiskBytes  map[string]float64 `json:"diskBytesInRange,omitempty"`
	Snapped    bool               `json:"snapped,omitempty"`
	Period     string             `json:"rankingPeriod,omitempty"`
	PeriodApps []ranking          `json:"periodApps,omitempty"`
	gpuSelection
	From            string              `json:"from"`
	To              string              `json:"to"`
	Mode            mode                `json:"mode"`
	Partial         bool                `json:"partial"`
	AveragesOnly    bool                `json:"averagesOnly,omitempty"`
	IncludesRollups bool                `json:"includesRollups"`
	Units           string              `json:"units"`
	Scope           string              `json:"scope"`
	Focus           string              `json:"focus"`
	App             string              `json:"app,omitempty"`
	Selection       period              `json:"selection"`
	AppValue        *float64            `json:"appValueAtSample,omitempty"`
	Sample          reportSample        `json:"sample"`
	Apps            map[string][]appRow `json:"appsAtSample"`
	Ranking         string              `json:"rankingMetric"`
	AtPeak          []appRow            `json:"appsAtSelectionPeak,omitempty"`
	System          map[string]period   `json:"system"`
}

func (v view) reportJSON(rows window, chosen sample, selected statistic, totals map[string]statistic) string {
	r := panelReport{gpuSelection: v.gpuSelection, DiskBytes: v.DiskBytes, Snapped: v.Snapped,
		From: local(v.Start), To: local(v.End), Mode: v.Mode, IncludesRollups: v.Coarse, Partial: v.Partial, AveragesOnly: v.AveragesOnly,
		Ranking: v.Rank, Units: reportUnits, Scope: reportScope, Focus: cmp.Or(v.Focus, v.Metric), App: v.App,
		Selection: summaryPeriod(rows.last(), selected),
		Sample:    reportSample{chosen.hardware, local(chosen.Time)},
		Apps:      map[string][]appRow{}, System: map[string]period{},
	}
	if v.Period != "" {
		r.Period = v.Period
		r.PeriodApps = v.Rows[:min(5, len(v.Rows))]
	}
	if v.AveragesOnly {
		r.Selection.Peak, r.Selection.PeakTime = nil, nil
	}
	if v.App != "" {
		r.AppValue = &v.AppValue
	}
	for _, key := range metrics {
		stat := totals[key]
		if stat.count == 0 {
			continue
		}
		r.System[key] = summaryPeriod(rows.last(), stat)
		if apps := topApps(chosen, key, 5); len(apps) > 0 {
			r.Apps[key] = apps
		}
	}
	for _, d := range chosen.Drives {
		for _, metric := range []string{"read", "write", "latency"} {
			key := metric + ":" + d.Name
			stat, cached := totals[key]
			if !cached {
				stat = v.measure(rows, key, "")
			}
			if stat.count > 0 {
				r.System[key] = summaryPeriod(rows.last(), stat)
			}
			if apps := topApps(chosen, key, 5); len(apps) > 0 {
				r.Apps[key] = apps
			}
		}
	}
	if selected.count > 0 && selected.peak.stamp != chosen.Time && v.App == "" {
		r.AtPeak = topApps(v.project(rows.nearest(selected.peak.stamp)), v.Rank, 5)
	}
	data, err := json.Marshal(r)
	if err != nil {
		return ""
	}
	return string(data)
}

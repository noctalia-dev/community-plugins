package main

import (
	"cmp"
	"math"
	"slices"
	"strings"
	"unicode"
)

// The panel and reports use names. History exports describe the order of
// process values and app sums in metadata.valueColumns.
const (
	cpu = iota
	ram
	swap
	gpu
	vram
	down
	up
	read
	write
	encode
	decode
	video
)

var appMetrics = [...]string{"cpu", "ram", "swap", "gpu", "vram", "down", "up", "read", "write", "encode", "decode", "video"}
var metrics = append(appMetrics[:], "cpuPressure", "memoryPressure", "ioPressure", "latency")

type values [len(appMetrics)]float64
type process struct {
	PSS    bool   `json:"pss,omitempty"`
	PID    int    `json:"pid"`
	Values values `json:"values"`
	Role   string `json:"role,omitempty"`
}

type applications map[string][]process

type gpuUsage struct {
	Encode    *float64 `json:"encode,omitempty"`
	Decode    *float64 `json:"decode,omitempty"`
	Video     *float64 `json:"video,omitempty"`
	GPU       *float64 `json:"gpu,omitempty"`
	Adapter   string   `json:"adapter,omitempty"`
	GPUTemp   *float64 `json:"gpuTemp,omitempty"`
	Watts     *float64 `json:"watts,omitempty"`
	VRAM      *float64 `json:"vram,omitempty"`
	VRAMTotal *float64 `json:"vramTotal,omitempty"`
}

type usage struct {
	gpuUsage
	CPUPressure    *float64 `json:"cpuPressure,omitempty"`
	MemoryPressure *float64 `json:"memoryPressure,omitempty"`
	IOPressure     *float64 `json:"ioPressure,omitempty"`
	Latency        *float64 `json:"latency,omitempty"`
	CPU            float64  `json:"cpu"`
	CPUTemp        *float64 `json:"cpuTemp,omitempty"`
	RAM            float64  `json:"ram"`
	RAMTotal       float64  `json:"ramTotal"`
	Swap           float64  `json:"swap"`
	SwapTotal      float64  `json:"swapTotal"`
	Apps           float64  `json:"apps"`
	Cache          float64  `json:"cache"`
	Available      float64  `json:"available"`
	Down           float64  `json:"down"`
	Up             float64  `json:"up"`
	Read           float64  `json:"read"`
	Write          float64  `json:"write"`
}

type gpuInfo struct {
	Index int    `json:"index"`
	Name  string `json:"name"`
	PCI   string `json:"pci,omitempty"`
}

type gpuFrame struct {
	Info  gpuInfo      `json:"info"`
	Usage gpuUsage     `json:"usage"`
	Apps  applications `json:"apps"`
}

func gpuMetric(key string) bool {
	switch key {
	case "gpu", "vram", "encode", "decode", "video":
		return true
	}
	return false
}

func (u gpuUsage) readings() map[string]*float64 {
	return map[string]*float64{"gpu": u.GPU, "vram": u.VRAM, "encode": u.Encode, "decode": u.Decode, "video": u.Video}
}

type drive struct {
	Latency   *float64 `json:"latency,omitempty"`
	Name      string   `json:"name"`
	Read      float64  `json:"read"`
	Write     float64  `json:"write"`
	ReadBytes uint64   `json:"readBytes"`
	Written   uint64   `json:"written"`
	*driveInfo
}

type linkRate struct {
	Name    string  `json:"name"`
	Down    float64 `json:"down"`
	Up      float64 `json:"up"`
	Virtual bool    `json:"virtual,omitempty"`
}

type hardware struct {
	LinkNames  map[string]linkLabel `json:"linkNames,omitempty"`
	PreferPSS  bool                 `json:"preferPSS,omitempty"`
	Seconds    float64              `json:"seconds,omitempty"`
	Interfaces []linkRate           `json:"interfaces,omitempty"`
	GPUPaused  bool                 `json:"gpuPaused,omitempty"`
	GroupIO    bool                 `json:"groupIO,omitempty"`
	Interval   int                  `json:"interval"`
	Usage      usage                `json:"usage"`
	IDs        []int                `json:"ids"`
	Cores      [][]int              `json:"cores"`
	Threads    []float64            `json:"threads"`
	Drives     []drive              `json:"drives"`
	TCP        bool                 `json:"tcp"`
	Docker     bool                 `json:"docker"`
}

type sample struct {
	NetworkGroups []string     `json:"networkGroups,omitempty"`
	GPUs          []gpuFrame   `json:"gpus,omitempty"`
	gpuApps       applications // selected only when presenting a retained frame
	hardware
	Time   float64      `json:"time"`
	Apps   applications `json:"apps"`
	Groups []groupRate  `json:"groups,omitempty"`
}

func (s sample) readings() map[string]float64 {
	u := s.Usage
	m := map[string]float64{"cpu": u.CPU, "ram": u.RAM, "swap": u.Swap, "down": u.Down, "up": u.Up, "read": u.Read, "write": u.Write}
	optional := u.gpuUsage.readings()
	optional["cpuPressure"], optional["memoryPressure"], optional["ioPressure"], optional["latency"] = u.CPUPressure, u.MemoryPressure, u.IOPressure, u.Latency
	for key, val := range optional {
		if val != nil {
			m[key] = *val
		}
	}
	for _, link := range s.Interfaces {
		m["down:"+link.Name] = link.Down
		m["up:"+link.Name] = link.Up
	}
	for _, d := range s.Drives {
		m["read:"+d.Name] = d.Read
		m["write:"+d.Name] = d.Write
		if d.Latency != nil {
			m["latency:"+d.Name] = *d.Latency
		}
	}
	return m
}

func round(n, factor float64) float64 { return math.Round(n*factor) / factor }

func clean(s string) string {
	var b strings.Builder
	for i, r := range []rune(s) {
		if i >= 48 {
			break
		}
		if unicode.IsPrint(r) {
			b.WriteRune(r)
		}
	}
	return b.String()
}

type member struct {
	PID   int     `json:"pid"`
	Value float64 `json:"value"`
	Role  string  `json:"role,omitempty"`
}

type ranking struct {
	Name    string   `json:"name"`
	Value   float64  `json:"value"`
	Members []member `json:"members"`
}

func (s sample) rankings(metric, app string) []ranking {
	direction, device, scoped := strings.Cut(metric, ":")
	if scoped {
		rows := []ranking{}
		for _, g := range s.Groups {
			if g.Drive != device || app != "" && app != g.Name {
				continue
			}
			if value := g.value(direction); value > 0 {
				rows = append(rows, ranking{Name: g.Name, Value: value})
			}
		}
		sortRows(rows)
		return rows
	}
	i := slices.Index(appMetrics[:], metric)
	rows := make([]ranking, 0)
	if i < 0 {
		return rows
	}
	apps := s.Apps
	if gpuMetric(metric) {
		apps = s.gpuApps
	}
	for name, procs := range apps {
		if app != "" && app != name {
			continue
		}
		row := ranking{Name: name}
		for _, p := range procs {
			row.Value += p.Values[i]
			row.Members = append(row.Members, member{PID: p.PID, Value: p.Values[i], Role: p.Role})
		}
		row.Value = round(row.Value, 100)
		if row.Value == 0 && app == "" {
			continue
		}
		slices.SortFunc(row.Members, func(a, b member) int {
			return cmp.Or(cmp.Compare(b.Value, a.Value), cmp.Compare(a.PID, b.PID))
		})
		rows = append(rows, row)
	}
	sortRows(rows)
	return rows
}

func sortRows(rows []ranking) {
	slices.SortFunc(rows, func(a, b ranking) int {
		return cmp.Or(cmp.Compare(b.Value, a.Value), cmp.Compare(a.Name, b.Name))
	})
}

package main

import (
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

type procStat struct {
	pss                   bool
	name, unit, role      string
	start, cpu, ram, swap uint64
	io                    *counters
}

type processes map[int]procStat

func interpreter(name string) bool {
	for _, prefix := range []string{"python", "node", "bash", "sh", "ruby", "perl", "java"} {
		if strings.HasPrefix(name, prefix) {
			return true
		}
	}
	return false
}

func identity(dir, comm string) (string, string) {
	name := comm
	if path, err := os.Readlink(dir + "/exe"); err == nil {
		name = strings.TrimSuffix(filepath.Base(path), " (deleted)")
		if interpreter(name) {
			switch comm {
			case "python", "python3", "node", "bash", "sh", "java":
			default:
				name = comm
			}
		}
	}
	unit := filepath.Base(text(dir + "/cgroup"))
	return clean(name), unit
}

// Firefox names its workers in comm, which Linux limits to 15 bytes.
// Only retain known roles, never arbitrary process titles or command lines.
var firefoxRoles = map[string]string{
	"firefox": "browser", "firefox-bin": "browser", "firefox-esr": "browser",
	"RDD Process":     "media-decoder",
	"Isolated Web Co": "isolated-web",
	"WebCOOP+COEP Co": "isolated-web",
	"Web Content":     "web-content",
	"WebExtensions":   "extensions",
	"Isolated Servic": "service-worker",
	"Privileged Cont": "internal-pages",
	"Privileged Mozi": "mozilla-content",
	"file:// Content": "local-file",
	"forkserver":      "fork-server",
	"Utility Process": "utility",
	"Socket Process":  "network",
	"GPU Process":     "graphics",
	"GMP Process":     "media-plugin",
	"Inference":       "inference",
}

func (p procStat) label(pid int, names map[string]string) string {
	id := strings.TrimSuffix(strings.TrimPrefix(p.unit, "docker-"), ".scope")
	if name := names[id]; name != "" {
		return clean(name)
	}
	if strings.HasSuffix(p.unit, ".service") && interpreter(p.name) {
		return clean(strings.TrimSuffix(p.unit, ".service"))
	}
	if p.name == "" {
		return strconv.Itoa(pid)
	}
	return p.name
}

func field(data, key string) (uint64, bool) {
	_, after, ok := strings.Cut(data, key)
	if !ok {
		return 0, false
	}
	line, _, _ := strings.Cut(after, "\n")
	f := strings.Fields(line)
	if len(f) == 0 {
		return 0, false
	}
	v, err := strconv.ParseUint(f[0], 10, 64)
	return v, err == nil
}

func (fs linux) processes(previous processes, proportional bool) processes {
	entries, _ := os.ReadDir(fs.proc)
	out := make(processes, len(previous))
	for _, entry := range entries {
		pid, err := strconv.Atoi(entry.Name())
		if err != nil {
			continue
		}
		path := fs.proc + "/" + entry.Name()
		stat := text(path + "/stat")
		a, b := strings.IndexByte(stat, '('), strings.LastIndexByte(stat, ')')
		if a < 0 || b <= a {
			continue
		}
		f := strings.Fields(stat[b+1:])
		if len(f) < 22 {
			continue
		}
		p := procStat{start: number(f[19]), cpu: number(f[11]) + number(f[12])}
		comm := stat[a+1 : b]
		if old, ok := previous[pid]; ok && p.start == old.start {
			p.name, p.unit = old.name, old.unit
		} else {
			p.name, p.unit = identity(path, comm)
		}
		// A preallocated worker can change roles without changing PID.
		switch p.name {
		case "firefox", "firefox-bin", "firefox-esr":
			p.role = firefoxRoles[comm]
		}
		const kernelThread = 0x00200000
		if number(f[6])&kernelThread == 0 {
			p.ram = number(f[21]) * uint64(os.Getpagesize())
			if proportional && p.ram > 0 {
				// Use the rollup only when permitted. RSS is still available for
				// protected processes or kernels without smaps_rollup.
				if kb, ok := field(text(path+"/smaps_rollup"), "\nPss:"); ok {
					p.ram, p.pss = kb*1024, true
				}
			}
			kb, _ := field(text(path+"/status"), "VmSwap:")
			p.swap = kb * 1024
			data := text(path + "/io")
			r, rok := field(data, "read_bytes:")
			w, wok := field(data, "write_bytes:")
			if rok && wok {
				p.io = &counters{r, w}
			}
		}
		out[pid] = p
	}
	return out
}

type owner struct {
	pid  int
	name string
}

type activity map[owner]values

func (a activity) addProcesses(now, old processes, seconds, hz, previousBoot float64, threads int) {
	for pid, p := range now {
		v := values{ram: float64(p.ram), swap: float64(p.swap)}
		prev, ok := old[pid]
		same := ok && p.start == prev.start
		// Only charge lifetime counters for tasks born inside the sample window.
		if !same && float64(p.start) > previousBoot*hz {
			prev = procStat{io: &counters{}}
			same = true
		}
		if same {
			v[cpu] = delta(p.cpu, prev.cpu) * 100 / (hz * seconds * float64(threads))
			if p.io != nil && prev.io != nil {
				v[read], v[write] = p.io.rates(*prev.io, seconds)
			}
		}
		if v != (values{}) {
			a[owner{pid: pid}] = v
		}
	}
}

func (a activity) group(procs processes, names map[string]string) applications {
	out := applications{}
	for id, v := range a {
		name := clean(id.name)
		p, ok := procs[id.pid]
		if ok {
			name = p.label(id.pid, names)
		}
		if name == "" || v == (values{}) {
			continue
		}
		for i, n := range v {
			v[i] = round(n, 1000)
		}
		out[name] = append(out[name], process{PID: id.pid, Values: v, Role: p.role, PSS: p.pss})
	}
	return out
}

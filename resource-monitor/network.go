package main

import (
	"context"
	"os/exec"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

// A failing optional helper must not consume the sampling budget every tick.
type helper struct {
	command string
	retry   time.Time
}

func (h *helper) available() bool {
	return h.command != "" && h.retry.IsZero()
}

func (h *helper) output(ctx context.Context, args ...string) string {
	if h.command == "" || time.Now().Before(h.retry) {
		return ""
	}
	ctx, cancel := context.WithTimeout(ctx, 300*time.Millisecond)
	defer cancel()
	cmd := exec.CommandContext(ctx, h.command, args...)
	cmd.WaitDelay = 50 * time.Millisecond
	data, err := cmd.Output()
	if err != nil {
		h.retry = time.Now().Add(30 * time.Second)
		return ""
	}
	h.retry = time.Time{}
	return string(data)
}

type connection struct {
	owner owner
	counters
}

type traffic map[string]connection

var (
	socketOwner = regexp.MustCompile(`users:\(\("([^"]+)",pid=(\d+)`)
	socketID    = regexp.MustCompile(` sk:([0-9a-f]+)`)
	ethernet    = regexp.MustCompile(`^eth[0-9]+$`)
)

func loopback(address string) bool {
	return strings.HasPrefix(address, "127.") || strings.HasPrefix(address, "[::1]:") || strings.HasPrefix(address, "[::ffff:127.")
}

func parseTCP(output string) traffic {
	result := traffic{}
	for _, line := range strings.Split(output, "\n") {
		f := strings.Fields(line)
		if len(f) < 6 || loopback(f[3]) || loopback(f[4]) {
			continue
		}
		m, id := socketOwner.FindStringSubmatch(line), socketID.FindStringSubmatch(line)
		if m == nil || id == nil {
			continue
		}
		pid, err := strconv.Atoi(m[2])
		if err != nil {
			continue
		}
		rx, _ := field(line, "bytes_received:")
		tx, _ := field(line, "bytes_sent:")
		result["tcp:"+id[1]] = connection{owner{pid, clean(m[1])}, counters{rx, tx}}
	}
	return result
}

func (a activity) addNetwork(now, old traffic, procs processes, seconds float64) {
	for key, c := range now {
		prev, ok := old[key]
		if !ok {
			continue
		}
		id := c.owner
		if _, ok := procs[id.pid]; ok {
			id.name = ""
		}
		v := a[id]
		rx, tx := c.rates(prev.counters, seconds)
		v[down] += rx
		v[up] += tx
		a[id] = v
	}
}

type containers struct {
	names  map[string]string
	groups map[string][]owner
}

func (h *helper) containers(ctx context.Context) containers {
	const host = "unix:///var/run/docker.sock"
	ids := strings.Fields(h.output(ctx, "--host", host, "ps", "-q"))
	if len(ids) == 0 {
		return containers{}
	}
	args := []string{"--host", host, "inspect", "--format", "{{.Id}} {{.Name}} {{.State.Pid}} {{.HostConfig.NetworkMode}}"}
	return parseContainers(h.output(ctx, append(args, ids...)...))
}

func parseContainers(data string) containers {
	type container struct {
		pid  int
		mode string
	}
	all := map[string]container{}
	names := map[string]string{}
	byName := map[string]string{}
	for _, line := range strings.Split(data, "\n") {
		f := strings.Fields(line)
		if len(f) != 4 {
			continue
		}
		id, name := f[0], strings.TrimPrefix(f[1], "/")
		names[id], byName[name] = name, id
		if pid, err := strconv.Atoi(f[2]); err == nil && pid > 0 {
			all[id] = container{pid, f[3]}
		}
	}
	resolve := func(ref string) string {
		if id, ok := byName[ref]; ok {
			return id
		}
		if _, ok := all[ref]; ok {
			return ref
		}
		var match string
		for id := range all {
			if strings.HasPrefix(id, ref) {
				if match != "" {
					return ""
				}
				match = id
			}
		}
		return match
	}
	groups := map[string][]owner{}
	for id, c := range all {
		// Follow container:name, short ID or full ID. Bound alias cycles.
		key := id
		for range len(all) {
			parent, ok := all[key]
			if !ok || parent.mode == "none" || parent.mode == "host" {
				break
			}
			ref, shared := strings.CutPrefix(parent.mode, "container:")
			if !shared {
				groups[key] = append(groups[key], owner{c.pid, names[id]})
				break
			}
			key = resolve(strings.TrimPrefix(ref, "/"))
		}
	}
	return containers{names, groups}
}

func (fs linux) addContainers(t traffic, groups map[string][]owner) {
	for key, members := range groups {
		var names []string
		for _, m := range members {
			names = append(names, m.name)
		}
		slices.Sort(names)
		for _, m := range members {
			devs := interfaces(fs.proc + "/" + strconv.Itoa(m.pid) + "/net/dev")
			// Count a shared namespace once, excluding VPN tunnels.
			var total counters
			found := false
			for name, c := range devs {
				if ethernet.MatchString(name) {
					total.in += c.in
					total.out += c.out
					found = true
				}
			}
			if found {
				t["docker:"+key] = connection{owner{name: strings.Join(names, " + ")}, total}
				break
			}
		}
	}
}

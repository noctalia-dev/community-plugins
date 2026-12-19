package main

import (
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

type linkLabel struct {
	Name    string `json:"name,omitempty"`
	Network string `json:"network,omitempty"`
}

type dockerBridge struct {
	name    string
	members map[string]string // MAC address to container name
}

// Linux bridge forwarding entries (struct __fdb_entry in linux/if_bridge.h)
// associate learned MAC addresses with local bridge ports. A missing or
// ambiguous match is not evidence that a port belongs to a given container.
func (br *dockerBridge) ports(path string) map[int]string {
	data, _ := os.ReadFile(path + "/brforward")
	ports := map[int]string{}
	for len(data) >= 16 {
		entry := data[:16]
		data = data[16:]
		if entry[7] != 0 {
			continue
		}
		name := br.members[net.HardwareAddr(entry[:6]).String()]
		if name == "" {
			continue
		}
		port := int(entry[6]) | int(entry[12])<<8
		if old, ok := ports[port]; ok && old != name {
			name = ""
		}
		ports[port] = name
	}
	return ports
}

// Refresh with the existing Docker inventory. No extra commands or privileges.
func (fs linux) linkNames(bridges map[string]*dockerBridge) map[string]linkLabel {
	root := fs.sys + "/class/net/"
	entries, _ := os.ReadDir(root)
	labels := map[string]linkLabel{}
	for _, entry := range entries {
		name := entry.Name()
		if alias := clean(text(root + name + "/ifalias")); alias != "" {
			labels[name] = linkLabel{Name: alias}
		}
	}
	for _, entry := range entries {
		name := entry.Name()
		br := bridges[name]
		if br == nil {
			continue
		}
		path := root + name
		members, err := os.ReadDir(path + "/brif")
		if err != nil {
			continue
		}
		labels[name] = linkLabel{br.name, br.name}
		ports := br.ports(path)
		for _, member := range members {
			id := member.Name()
			if !strings.HasPrefix(id, "veth") {
				continue
			}
			port, _ := strconv.ParseInt(text(filepath.Join(path, "brif", id, "port_no")), 0, 32)
			label := labels[id]
			label.Network = br.name
			if label.Name == "" {
				label.Name = ports[int(port)]
			}
			labels[id] = label
		}
	}
	return labels
}

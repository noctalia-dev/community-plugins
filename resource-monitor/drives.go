package main

import (
	"cmp"
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

type driveInfo struct {
	Label  string `json:"label"`
	Model  string `json:"model"`
	Detail string `json:"detail"`
}

type properties map[string]string

var hexEscape = regexp.MustCompile(`\\x[0-9a-fA-F]{2}`)

func (p properties) decoded(key string) string {
	encoded := p[key+"_ENC"]
	if encoded == "" {
		return strings.TrimSpace(p[key])
	}
	// udev escapes individual UTF-8 bytes, not Unicode code points.
	s := hexEscape.ReplaceAllStringFunc(encoded, func(seq string) string {
		b, _ := strconv.ParseUint(seq[2:], 16, 8)
		return string([]byte{byte(b)})
	})
	return strings.TrimSpace(strings.ToValidUTF8(s, "�"))
}

func udev(ctx context.Context, paths []string) map[string]properties {
	if len(paths) == 0 {
		return nil
	}
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	args := append([]string{"info", "--query=property"}, paths...)
	data, _ := exec.CommandContext(ctx, "udevadm", args...).Output()
	result := map[string]properties{}
	var props properties
	for _, line := range strings.Split(string(data), "\n") {
		k, v, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		if k == "DEVPATH" {
			props = properties{}
			result[filepath.Base(v)] = props
		} else if props != nil {
			props[k] = v
		}
	}
	return result
}

func describe(dir string, parts []string, props map[string]properties) *driveInfo {
	name := filepath.Base(dir)
	disk := props[name]
	model := text(dir + "/device/model")
	if disk["ID_MODEL_ENC"] != "" || model == "" {
		if decoded := disk.decoded("ID_MODEL"); decoded != "" {
			model = decoded
		}
	}
	label := strings.TrimSpace(disk["UDISKS_NAME"])
	if label == "" {
		labels := map[string]bool{}
		for _, p := range parts {
			meta := props[filepath.Base(p)]
			if kind := meta["ID_FS_USAGE"]; kind != "" && kind != "filesystem" {
				continue
			}
			if value := meta.decoded("ID_FS_LABEL"); value != "" {
				labels[value] = true
			}
		}
		if len(labels) == 1 {
			for value := range labels {
				label = value
			}
		}
	}
	label = cmp.Or(label, model, name)
	var size, kind string
	if sectors, err := strconv.ParseUint(text(dir+"/size"), 10, 64); err == nil {
		gb := float64(sectors) * 512 / 1e9
		if gb >= 1000 {
			size = fmt.Sprintf("%.3g TB", gb/1000)
		} else {
			size = fmt.Sprintf("%.3g GB", gb)
		}
	}
	if text(dir+"/removable") == "1" {
		if disk["ID_BUS"] == "usb" {
			kind = "USB"
		}
	} else {
		switch text(dir + "/queue/rotational") {
		case "0":
			kind = "SSD"
		case "1":
			kind = "HDD"
		}
	}
	return &driveInfo{label, model, strings.TrimSpace(size + " " + kind)}
}

// Labels describe currently attached hardware. Keep them out of history.
func (fs linux) identify(ctx context.Context) map[string]*driveInfo {
	disks, _ := os.ReadDir(fs.sys + "/block")
	paths := []string{}
	parts := map[string][]string{}
	for _, d := range disks {
		dir := fs.sys + "/block/" + d.Name()
		if !exists(dir + "/device") {
			continue
		}
		parts[dir] = []string{dir}
		files, _ := filepath.Glob(dir + "/*/partition")
		for _, file := range files {
			parts[dir] = append(parts[dir], filepath.Dir(file))
		}
		paths = append(paths, parts[dir]...)
	}
	props := udev(ctx, paths)
	result := map[string]*driveInfo{}
	for dir, devices := range parts {
		result[filepath.Base(dir)] = describe(dir, devices, props)
	}
	return result
}

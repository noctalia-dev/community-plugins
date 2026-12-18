package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"runtime/debug"
	"slices"
	"strconv"
	"strings"
	"syscall"
)

func runtimeDir(dir string) string {
	if dir == "" {
		return "/run/user/" + strconv.Itoa(os.Getuid())
	}
	return dir
}

func run(ctx context.Context, args []string) error {
	fs := linux{"/proc", "/sys"}
	runtime := os.Getenv("XDG_RUNTIME_DIR")
	if len(args) == 0 {
		return errors.New("usage: resource-monitor {sample|report|export|drives} [options]")
	}
	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	switch args[0] {
	case "sample":
		var opt options
		flags := flag.NewFlagSet("sample", flag.ContinueOnError)
		flags.IntVar(&opt.interval, "interval", 2, "seconds between samples (1 to 10)")
		flags.BoolVar(&opt.pss, "pss", false, "prefer proportional process memory when readable")
		flags.BoolVar(&opt.noTCP, "no-tcp", false, "disable TCP attribution")
		flags.BoolVar(&opt.noGPU, "no-gpu", false, "disable GPU monitoring")
		flags.BoolVar(&opt.gpuOnBattery, "gpu-on-battery", false, "keep monitoring GPUs on battery power")
		flags.BoolVar(&opt.docker, "docker", false, "group local Docker workloads")
		if err := flags.Parse(args[1:]); err != nil {
			return err
		}
		if flags.NArg() != 0 || opt.interval < 1 || opt.interval > 10 {
			return errors.New("expected an interval of 1 through 10 seconds")
		}
		// Leave room for the live plot and temporary frames above the history
		// budget. Respect a user-specified Go memory limit.
		if os.Getenv("GOMEMLIMIT") == "" {
			debug.SetMemoryLimit(maxHistory + (32 << 20))
		}
		return serve(ctx, fs, opt, runtime, os.Stdout)
	case "export":
		flags := flag.NewFlagSet("resource-export", flag.ContinueOnError)
		output := flags.String("output", "", "new .json.gz file (defaults to Downloads)")
		session := flags.String("session", "", "specific sampler runtime directory")
		if err := flags.Parse(args[1:]); err != nil {
			return err
		}
		if flags.NArg() != 0 {
			return errors.New("usage: export [--output FILE]")
		}
		path, err := saveArchive(ctx, runtimeDir(runtime), *session, *output)
		if err == nil {
			fmt.Println(path)
		}
		return err
	case "drives":
		return enc.Encode(fs.identify(ctx))
	case "report":
		var q query
		flags := flag.NewFlagSet("resource-report", flag.ContinueOnError)
		flags.StringVar(&q.Since, "since", "15m", "look back from the latest sample, e.g. 1h or 24h")
		flags.StringVar(&q.At, "at", "", "nearest retained sample at a peakTime with UTC offset")
		flags.StringVar(&q.Metric, "metric", "", strings.Join(metrics, ", "))
		flags.StringVar(&q.Drive, "drive", "", "kernel device name for read, write or latency, e.g. nvme0n1")
		gpuID := flags.Int("gpu", 0, "GPU index from the report’s gpus list")
		flags.IntVar(&q.Top, "top", 5, "applications per metric (0 to 30)")
		flags.BoolVar(&q.Timeline, "timeline", false, "include up to 180 intervals for one metric")
		if err := flags.Parse(args[1:]); err != nil {
			return err
		}
		var set []string
		flags.Visit(func(f *flag.Flag) { set = append(set, f.Name) })
		if slices.Contains(set, "gpu") {
			q.GPU = gpuID
		}
		if flags.NArg() != 0 || (slices.Contains(set, "at") && (q.At == "" || slices.Contains(set, "since"))) {
			return errors.New("choose --since or --at with a timestamp")
		}
		if _, err := q.validate(); err != nil {
			return err
		}
		r, err := fetch(ctx, runtimeDir(runtime), q)
		if err != nil {
			return err
		}
		names := fs.identify(ctx)
		for i := range r.Sample.Drives {
			d := &r.Sample.Drives[i]
			d.driveInfo = names[d.Name]
		}
		return enc.Encode(r)
	default:
		return errors.New("expected sample, report, export or drives")
	}
}

func main() {
	signal.Ignore(syscall.SIGPIPE)
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	err := run(ctx, os.Args[1:])
	stop()
	if err != nil && !errors.Is(err, flag.ErrHelp) {
		if len(os.Args) > 1 && os.Args[1] == "sample" {
			fmt.Println("failed")
		}
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

import subprocess
import os
import sys
import errno
import json
import traceback

self_pid = os.getpid()
g_process = None

# The following exits cleanly on Ctrl-C or EPIPE
# while treating other exceptions as before.
def std_exceptions(etype, value, tb):
    sys.excepthook = sys.__excepthook__
    save_path = os.environ.get("XDG_RUNTIME_DIR", "/dev/shm")
    if os.path.exists(f"{save_path}/noctalia_tordex_nvtop.json"):
        os.remove(f"{save_path}/noctalia_tordex_nvtop.json")

    if g_process is not None:
        g_process.terminate()
    if issubclass(etype, KeyboardInterrupt) or issubclass(etype, IOError) and value.errno == errno.EPIPE:
        print("tordex/nvtop:done:" + json.dumps({"status": "ok", "message": "Interrupted by user"}))
    else:
        tb_lines = traceback.format_exception(value)
        print("tordex/nvtop:done:" + json.dumps({"status": "error", "message": "".join(tb_lines)}))


sys.excepthook = std_exceptions


def nofollow_opener(path, flags):
    return os.open(path, flags | os.O_NOFOLLOW)


g_params_file = os.environ.get("XDG_RUNTIME_DIR", "/dev/shm") + "/noctalia_tordex_nvtop_params"
g_selected_gpu = 1


def read_params():
    global g_params_file, g_selected_gpu

    try:
        with open(g_params_file, "r") as f:
            g_selected_gpu = int(f.readline().strip())
    except FileNotFoundError:
        g_selected_gpu = 1

def to_int(value, default=0):
    try:
        return int(value)
    except (ValueError, TypeError):
        return default

def process_buffer(buffer):
    global g_selected_gpu

    save_path = os.environ.get("XDG_RUNTIME_DIR", "/dev/shm")
    output_path = os.path.join(save_path, "noctalia_tordex_nvtop.json")

    read_params()
    data = json.loads("".join(buffer))

    with open(output_path, "w", opener=nofollow_opener) as output_file:
        output_file.writelines(buffer)

    out = {
        "data": output_path,
    }

    print(f"tordex/nvtop:ready:{json.dumps(out)}", flush=True)


def run_process(command):
    try:
        proc = subprocess.Popen(
            command,
            stdout=subprocess.PIPE,
            text=True
        )
        stdout, _ = proc.communicate()
        return stdout.splitlines()
    except Exception as e:
        return []


def main():
    global g_process

    interval = (int)(sys.argv[1]) if len(sys.argv) > 1 else 5

    # First run to get the initial state
    buffer = run_process(["nvtop", "-s"])
    process_buffer(buffer)

    g_process = subprocess.Popen(
        ["nvtop", "-l", "-d", str(interval)],
        stdout=subprocess.PIPE,
        text=True,
        bufsize=1,
    )

    buffer = None
    for line in g_process.stdout:
        if line == "[\n":
            buffer = [line]
        elif buffer is not None:
            buffer.append(line)
            if line == "]\n":
                process_buffer(buffer)
                buffer = None

    g_process.wait()

if __name__ == '__main__':
    print(f"tordex/nvtop:pid:{self_pid}")
    main()
    print("tordex/nvtop:done:" + json.dumps({"status": "ok", "message": "Finished"}))

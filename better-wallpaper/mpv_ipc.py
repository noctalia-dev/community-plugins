"""Read the current media path from an mpv JSON IPC socket."""
import json
import socket
import sys


def current_path(socket_path):
    with socket.socket(socket.AF_UNIX) as connection:
        connection.settimeout(0.4)
        connection.connect(socket_path)
        connection.sendall(b'{"command":["get_property","path"],"request_id":1}\n')
        with connection.makefile("rb") as stream:
            for line in stream:
                reply = json.loads(line)
                if reply.get("request_id") == 1:
                    return reply.get("data")
    return None


if __name__ == "__main__":
    try:
        print(json.dumps(current_path(sys.argv[1])))
    except (OSError, ValueError):
        sys.exit(1)

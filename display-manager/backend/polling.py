"""Output change notifications for polling and subscribed backends."""
import os
import select
import sys
import time


class OutputNotifications:
    def __init__(self):
        self.previous = None

    def publish(self, inventory):
        if inventory != self.previous:
            print("outputs", flush=True)
            self.previous = inventory


def watch_inventory(read, stream=None):
    """Treat subscription bytes as hints and always reread the owning backend."""
    pipe = select.poll()
    pipe.register(sys.stdout, select.POLLERR | select.POLLHUP)
    if stream is not None:
        pipe.register(stream, select.POLLIN)
    changes = OutputNotifications()
    while True:
        changes.publish(read())
        # Periodic checks cover lid changes, resume and missed notifications.
        for fd, flags in pipe.poll(2000):
            if flags & (select.POLLERR | select.POLLHUP | select.POLLNVAL):
                return
            if not os.read(fd, 65536):
                return


class PollingOutputReader:
    def events(self):
        changes = OutputNotifications()
        while True:
            changes.publish(self.outputs())
            time.sleep(5)

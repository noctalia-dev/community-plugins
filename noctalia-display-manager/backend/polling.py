"""Lightweight change notifications for inventory CLIs without a watch mode."""
import time


class PollingOutputReader:
    def events(self):
        previous = None
        while True:
            inventory = self.outputs()
            if inventory != previous:
                print("outputs", flush=True)
                previous = inventory
            time.sleep(5)

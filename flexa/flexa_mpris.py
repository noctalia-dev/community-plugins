"""MPRIS2 D-Bus bridge for Flexa.

Exposes Flexa's headless mpv/Python playback over the standard
org.mpris.MediaPlayer2.Player interface so Noctalia's media keys, OSD,
MediaCard, playerctl and any other MPRIS client can control it.

All playback commands are dispatched into FlexaBackend.handle_command so that
Flexa's own queue, shuffle and repeat logic stays authoritative.
"""

from __future__ import annotations

import hashlib
import logging
import threading
from pathlib import Path
from typing import Any, Callable

try:
    import dbus
    import dbus.mainloop.glib
    import dbus.service
    from gi.repository import GLib

    MPRIS_AVAILABLE = True
except ImportError:
    # MPRIS is optional: Flexa keeps working if python-dbus or python-gobject
    # are not installed (the Python modules, not shell commands).
    dbus = None
    GLib = None
    MPRIS_AVAILABLE = False

MPRIS_NAME = "org.mpris.MediaPlayer2.Flexa"
MPRIS_PATH = "/org/mpris/MediaPlayer2"
ROOT_IFACE = "org.mpris.MediaPlayer2"
PLAYER_IFACE = "org.mpris.MediaPlayer2.Player"
PROPS_IFACE = "org.freedesktop.DBus.Properties"

if MPRIS_AVAILABLE:
    INTROSPECTION_XML = """<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
<node>
  <interface name="org.freedesktop.DBus.Introspectable">
    <method name="Introspect"><arg name="xml" type="s" direction="out"/></method>
  </interface>
  <interface name="org.freedesktop.DBus.Peer">
    <method name="Ping"/>
    <method name="GetMachineId"><arg name="machine_uuid" type="s" direction="out"/></method>
  </interface>
  <interface name="org.freedesktop.DBus.Properties">
    <method name="Get">
      <arg name="interface_name" type="s" direction="in"/>
      <arg name="property_name" type="s" direction="in"/>
      <arg name="value" type="v" direction="out"/>
    </method>
    <method name="GetAll">
      <arg name="interface_name" type="s" direction="in"/>
      <arg name="properties" type="a{sv}" direction="out"/>
    </method>
    <method name="Set">
      <arg name="interface_name" type="s" direction="in"/>
      <arg name="property_name" type="s" direction="in"/>
      <arg name="value" type="v" direction="in"/>
    </method>
    <signal name="PropertiesChanged">
      <arg name="interface_name" type="s"/>
      <arg name="changed_properties" type="a{sv}"/>
      <arg name="invalidated_properties" type="as"/>
    </signal>
  </interface>
  <interface name="org.mpris.MediaPlayer2">
    <method name="Raise"/>
    <method name="Quit"/>
    <property name="CanQuit" type="b" access="read"/>
    <property name="Fullscreen" type="b" access="readwrite"/>
    <property name="CanSetFullscreen" type="b" access="read"/>
    <property name="CanRaise" type="b" access="read"/>
    <property name="HasTrackList" type="b" access="read"/>
    <property name="Identity" type="s" access="read"/>
    <property name="DesktopEntry" type="s" access="read"/>
    <property name="SupportedUriSchemes" type="as" access="read"/>
    <property name="SupportedMimeTypes" type="as" access="read"/>
  </interface>
  <interface name="org.mpris.MediaPlayer2.Player">
    <method name="Next"/>
    <method name="Previous"/>
    <method name="Pause"/>
    <method name="PlayPause"/>
    <method name="Stop"/>
    <method name="Play"/>
    <method name="Seek"><arg name="Offset" type="x" direction="in"/></method>
    <method name="SetPosition">
      <arg name="TrackId" type="o" direction="in"/>
      <arg name="Position" type="x" direction="in"/>
    </method>
    <method name="OpenUri"><arg name="Uri" type="s" direction="in"/></method>
    <property name="PlaybackStatus" type="s" access="read"/>
    <property name="LoopStatus" type="s" access="readwrite"/>
    <property name="Rate" type="d" access="read"/>
    <property name="Shuffle" type="b" access="readwrite"/>
    <property name="Metadata" type="a{sv}" access="read"/>
    <property name="Volume" type="d" access="readwrite"/>
    <property name="Position" type="x" access="read"/>
    <property name="MinimumRate" type="d" access="read"/>
    <property name="MaximumRate" type="d" access="read"/>
    <property name="CanGoNext" type="b" access="read"/>
    <property name="CanGoPrevious" type="b" access="read"/>
    <property name="CanPlay" type="b" access="read"/>
    <property name="CanPause" type="b" access="read"/>
    <property name="CanSeek" type="b" access="read"/>
    <property name="CanControl" type="b" access="read"/>
  </interface>
</node>
"""

    ROOT_PROPS = {
        "CanQuit": ("b", False),
        "Fullscreen": ("b", False),
        "CanSetFullscreen": ("b", False),
        "CanRaise": ("b", False),
        "HasTrackList": ("b", False),
        "Identity": ("s", "Flexa"),
        "DesktopEntry": ("s", "noctalia"),
        "SupportedUriSchemes": ("as", dbus.Array(["file"], signature="s")),
        "SupportedMimeTypes": ("as", dbus.Array([], signature="s")),
    }

    LOOP_MAP = {"off": "None", "one": "Track", "all": "Playlist"}
    LOOP_REVERSE = {v: k for k, v in LOOP_MAP.items()}
    NO_TRACK = dbus.ObjectPath("/org/mpris/MediaPlayer2/Track/NoTrack")


    def track_path(track_id: str) -> dbus.ObjectPath:
        digest = hashlib.sha1(track_id.encode("utf-8", errors="replace")).hexdigest()[:24]
        return dbus.ObjectPath(f"/org/mpris/MediaPlayer2/Track/{digest}")


    class MprisObject(dbus.service.Object):
        def __init__(self, bus: dbus.BusConnection, bridge: "FlexaMpris") -> None:
            super().__init__(bus, MPRIS_PATH)
            self.bridge = bridge

        def Introspect(self, *args: Any, **kwargs: Any) -> str:  # noqa: N802 - D-Bus method
            return INTROSPECTION_XML

        @dbus.service.method(PROPS_IFACE, in_signature="ss", out_signature="v")
        def Get(self, interface_name: str, property_name: str) -> Any:
            props = self.bridge.properties_for(interface_name)
            if property_name not in props:
                raise dbus.exceptions.DBusException(
                    f"Unknown property {property_name}",
                    name="org.freedesktop.DBus.Error.UnknownProperty",
                )
            return props[property_name][1]

        @dbus.service.method(PROPS_IFACE, in_signature="s", out_signature="a{sv}")
        def GetAll(self, interface_name: str) -> dbus.Dictionary:
            return dbus.Dictionary(
                {k: v for k, (_, v) in self.bridge.properties_for(interface_name).items()},
                signature="sv",
            )

        @dbus.service.method(PROPS_IFACE, in_signature="ssv")
        def Set(self, interface_name: str, property_name: str, value: Any) -> None:
            if interface_name != PLAYER_IFACE:
                raise dbus.exceptions.DBusException(
                    "Property is read-only", name="org.freedesktop.DBus.Error.PropertyReadOnly"
                )
            self.bridge.set_property(property_name, value)

        @dbus.service.signal(PROPS_IFACE, signature="sa{sv}as")
        def PropertiesChanged(
            self, interface_name: str, changed_properties: dict[str, Any], invalidated_properties: list[str]
        ) -> None:
            pass

        # org.mpris.MediaPlayer2
        @dbus.service.method(ROOT_IFACE)
        def Raise(self) -> None:
            pass

        @dbus.service.method(ROOT_IFACE)
        def Quit(self) -> None:
            pass

        # org.mpris.MediaPlayer2.Player
        @dbus.service.method(PLAYER_IFACE)
        def Next(self) -> None:
            self.bridge.command({"action": "next"})

        @dbus.service.method(PLAYER_IFACE)
        def Previous(self) -> None:
            self.bridge.command({"action": "prev"})

        @dbus.service.method(PLAYER_IFACE)
        def Pause(self) -> None:
            state = self.bridge.state
            if state.get("playing") and not state.get("paused"):
                self.bridge.command({"action": "play-pause"})

        @dbus.service.method(PLAYER_IFACE)
        def PlayPause(self) -> None:
            self.bridge.command({"action": "play-pause"})

        @dbus.service.method(PLAYER_IFACE)
        def Stop(self) -> None:
            self.bridge.command({"action": "stop"})

        @dbus.service.method(PLAYER_IFACE)
        def Play(self) -> None:
            state = self.bridge.state
            if not state.get("playing") or state.get("paused"):
                self.bridge.command({"action": "play-pause"})

        @dbus.service.method(PLAYER_IFACE, in_signature="x")
        def Seek(self, offset: int) -> None:
            pos = float(self.bridge.state.get("pos") or 0.0)
            self.bridge.command({"action": "seek", "seconds": max(0.0, pos + int(offset) / 1_000_000.0)})

        @dbus.service.method(PLAYER_IFACE, in_signature="ox")
        def SetPosition(self, track_id: dbus.ObjectPath, position: int) -> None:
            cur = self.bridge.state.get("trackId")
            if cur and track_path(cur) != track_id:
                return
            self.bridge.command({"action": "seek", "seconds": max(0.0, int(position) / 1_000_000.0)})

        @dbus.service.method(PLAYER_IFACE, in_signature="s")
        def OpenUri(self, uri: str) -> None:
            pass


    class FlexaMpris:
        """Thread-safe MPRIS2 publisher for FlexaBackend."""

        def __init__(
            self,
            get_state: Callable[[], dict[str, Any]],
            on_command: Callable[[dict[str, Any]], None],
        ) -> None:
            self._get_state = get_state
            self._on_command = on_command
            self._state: dict[str, Any] = {}
            self._last_player_props: dict[str, Any] = {}
            self._obj: MprisObject | None = None
            self._bus: dbus.BusConnection | None = None
            self._bus_name: dbus.service.BusName | None = None
            self._loop: GLib.MainLoop | None = None
            self._thread: threading.Thread | None = None
            self._ready = threading.Event()
            self._stopping = False

        @property
        def state(self) -> dict[str, Any]:
            return self._state

        @property
        def registered(self) -> bool:
            return self._bus_name is not None

        def start(self) -> None:
            if self._thread and self._thread.is_alive():
                if self._bus_name is None and self._loop:
                    self._ready.clear()
                    GLib.idle_add(self._acquire_name)
                    self._ready.wait(timeout=2.0)
                return
            self._stopping = False
            self._ready.clear()
            self._thread = threading.Thread(target=self._run, name="flexa-mpris", daemon=True)
            self._thread.start()
            self._ready.wait(timeout=2.0)

        def _acquire_name(self) -> bool:
            if self._bus is None or self._stopping:
                self._ready.set()
                return False
            try:
                self._bus_name = dbus.service.BusName(
                    MPRIS_NAME, bus=self._bus, do_not_queue=True
                )
            except dbus.NameExistsException:
                logging.warning("flexa-mpris: bus name %s already owned", MPRIS_NAME)
            if self._bus_name is not None:
                GLib.idle_add(self._publish, dict(self._get_state() or {}))
            self._ready.set()
            return False

        def _release_name(self) -> bool:
            # BusName releases the well-known name when its last reference drops.
            self._bus_name = None
            self._last_player_props = {}
            self._ready.set()
            return False

        def unregister(self) -> None:
            """Stop advertising the player while keeping the bridge ready to resume."""
            if not self._thread or not self._thread.is_alive() or not self._loop:
                return
            if self._bus_name is None:
                return
            self._ready.clear()
            GLib.idle_add(self._release_name)
            self._ready.wait(timeout=2.0)

        def _run(self) -> None:
            try:
                dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
                self._loop = GLib.MainLoop()
                self._bus = dbus.SessionBus(private=True)
                self._obj = MprisObject(self._bus, self)
                self._acquire_name()
                self._loop.run()
            except Exception as exc:
                logging.warning("flexa-mpris: MPRIS unavailable: %s", exc)
            finally:
                self._ready.set()
                self._obj = None
                self._bus_name = None
                bus = self._bus
                self._bus = None
                self._loop = None
                if bus is not None:
                    try:
                        bus.close()
                    except Exception:
                        pass

        def shutdown(self) -> None:
            self._stopping = True
            if self._loop and self._thread and self._thread.is_alive():
                self._ready.clear()
                GLib.idle_add(self._release_name)
                self._ready.wait(timeout=2.0)
                self._loop.quit()
                if threading.current_thread() is not self._thread:
                    self._thread.join(timeout=1.0)
            self._thread = None
            self._loop = None
            self._obj = None
            self._last_player_props = {}

        def update(self, state: dict[str, Any]) -> None:
            """Call from any thread with a fresh Flexa state snapshot."""
            if self._stopping or not self._loop or not self._thread or not self._thread.is_alive():
                return
            GLib.idle_add(self._publish, dict(state))

        def command(self, cmd: dict[str, Any]) -> None:
            # Keep backend commands off the GLib/D-Bus thread so unregistration
            # and playback actions cannot block incoming bus requests.
            threading.Thread(
                target=self._dispatch_command,
                args=(dict(cmd),),
                name="flexa-mpris-command",
                daemon=True,
            ).start()

        def _dispatch_command(self, cmd: dict[str, Any]) -> None:
            try:
                self._on_command(cmd)
            except Exception as exc:
                logging.warning("flexa-mpris: command %s failed: %s", cmd.get("action"), exc)

        def set_property(self, name: str, value: Any) -> None:
            if name == "Volume":
                try:
                    vol = max(0, min(100, int(round(float(value) * 100))))
                except (TypeError, ValueError):
                    return
                self.command({"action": "volume", "value": vol})
            elif name == "Shuffle":
                if bool(value) != bool(self._state.get("shuffle")):
                    self.command({"action": "shuffle-toggle"})
            elif name == "LoopStatus":
                mode = LOOP_REVERSE.get(str(value))
                if mode:
                    self.command({"action": "repeat-set", "mode": mode})
            elif name == "Fullscreen":
                return
            else:
                raise dbus.exceptions.DBusException(
                    f"Unknown or read-only property {name}",
                    name="org.freedesktop.DBus.Error.UnknownProperty",
                )

        def _player_properties(self) -> dict[str, tuple[str, Any]]:
            s = self._state
            playing = bool(s.get("playing"))
            paused = bool(s.get("paused"))
            track_id = s.get("trackId") or ""
            duration = float(s.get("duration") or 0.0)
            status = "Playing" if playing and not paused else "Paused" if playing and paused else "Stopped"

            meta: dict[str, Any] = dbus.Dictionary(signature="sv")
            if track_id:
                meta["mpris:trackid"] = track_path(track_id)
                if duration > 0:
                    meta["mpris:length"] = dbus.Int64(int(duration * 1_000_000))
                title = s.get("title") or ""
                artist = s.get("artist") or ""
                album = s.get("album") or ""
                if title:
                    meta["xesam:title"] = title
                if artist:
                    meta["xesam:artist"] = dbus.Array([artist], signature="s")
                if album:
                    meta["xesam:album"] = album
                cover = s.get("coverPath") or ""
                if cover and Path(cover).is_file():
                    meta["mpris:artUrl"] = Path(cover).resolve().as_uri()
            else:
                meta["mpris:trackid"] = NO_TRACK

            return {
                "PlaybackStatus": ("s", status),
                "LoopStatus": ("s", LOOP_MAP.get(s.get("repeatMode") or "off", "None")),
                "Rate": ("d", 1.0),
                "Shuffle": ("b", bool(s.get("shuffle"))),
                "Metadata": ("a{sv}", meta),
                "Volume": ("d", float(s.get("volume") or 0) / 100.0),
                "Position": ("x", dbus.Int64(max(0, int(float(s.get("pos") or 0.0) * 1_000_000)))),
                "MinimumRate": ("d", 1.0),
                "MaximumRate": ("d", 1.0),
                "CanGoNext": ("b", True),
                "CanGoPrevious": ("b", True),
                "CanPlay": ("b", True),
                "CanPause": ("b", playing),
                "CanSeek": ("b", playing),
                "CanControl": ("b", True),
            }

        def properties_for(self, interface_name: str) -> dict[str, tuple[str, Any]]:
            if interface_name == ROOT_IFACE:
                return dict(ROOT_PROPS)
            if interface_name == PLAYER_IFACE:
                return self._player_properties()
            return {}

        def _publish(self, state: dict[str, Any]) -> bool:
            """Runs on the D-Bus/GLib thread."""
            if self._stopping or self._obj is None:
                return False
            self._state = state
            props = self._player_properties()
            changed = {
                name: value for name, (_, value) in props.items()
                if name not in self._last_player_props or self._last_player_props[name] != value
            }
            self._last_player_props = {name: value for name, (_, value) in props.items()}
            if changed:
                try:
                    self._obj.PropertiesChanged(
                        PLAYER_IFACE,
                        dbus.Dictionary(changed, signature="sv"),
                        dbus.Array([], signature="s"),
                    )
                except Exception as exc:
                    logging.warning("flexa-mpris: PropertiesChanged failed: %s", exc)
            return False

else:
    class FlexaMpris:
        """No-op stand-in when MPRIS2 D-Bus bindings are unavailable."""

        def __init__(self, get_state, on_command) -> None:
            self._state: dict = {}

        @property
        def state(self) -> dict:
            return self._state

        @property
        def registered(self) -> bool:
            return False

        def start(self) -> None:
            pass

        def shutdown(self) -> None:
            pass

        def update(self, state: dict) -> None:
            self._state = state

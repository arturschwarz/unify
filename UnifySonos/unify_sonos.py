"""Plays Unify's songs on Sonos speakers.

Unify's apps know the accounts, the queue and where each song's audio comes from. This server knows the
speakers: an app hands it a song's file and says what to play in which room; the speakers read the file
from here. It needs Python's standard library and ffmpeg, no account and no password.

See README.md for the HTTP interface.
"""

import hashlib
import json
import logging
import os
import re
import shutil
import signal
import socket
import struct
import subprocess
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from xml.sax.saxutils import escape, quoteattr

VERSION = 1
log = logging.getLogger("unify-sonos")

ID = re.compile(r"[A-Za-z0-9_-]{1,80}\Z")
AUDIO_KEY = re.compile(r"[A-Za-z0-9_-]{1,120}\Z")
MAX_UPLOAD = 2 * 1024**3
MAX_JSON = 256 * 1024
TYPES = {".m4a": "audio/mp4", ".mp3": "audio/mpeg"}


class Failure(Exception):
    """An answer other than success, with what an app can show."""

    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


# --- Speakers ---------------------------------------------------------------------------------------


class SoapFailure(Exception):
    def __init__(self, code, action):
        super().__init__(f"{action}: UPnP error {code}")
        self.code = code


AV = ("AVTransport", "/MediaRenderer/AVTransport/Control")
VOLUME = ("GroupRenderingControl", "/MediaRenderer/GroupRenderingControl/Control")
TOPOLOGY = ("ZoneGroupTopology", "/ZoneGroupTopology/Control")


def soap(host, service, action, arguments=None, timeout=5):
    """Calls one of a speaker's UPnP actions and gives its answer's values by name."""
    name, path = service
    kind = f"urn:schemas-upnp-org:service:{name}:1"
    values = {} if service is TOPOLOGY else {"InstanceID": 0}
    values.update(arguments or {})
    inner = "".join(f"<{key}>{escape(str(value))}</{key}>" for key, value in values.items())
    body = (
        '<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>'
        f'<u:{action} xmlns:u="{kind}">{inner}</u:{action}></s:Body></s:Envelope>'
    )
    request = urllib.request.Request(
        f"http://{host}:1400{path}", body.encode(),
        {"Content-Type": 'text/xml; charset="utf-8"', "SOAPACTION": f'"{kind}#{action}"'},
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout) as answer:
            root = ET.fromstring(answer.read())
    except urllib.error.HTTPError as error:
        code = re.search(rb"<errorCode>(\d+)</errorCode>", error.read())
        raise SoapFailure(int(code[1]) if code else error.code, action) from None
    return {child.tag: child.text or "" for answer in root.iter(f"{{{kind}}}{action}Response") for child in answer}


def parse_topology(state):
    """The rooms in a ZoneGroupState document: each group of speakers that plays as one."""
    rooms = []
    for group in ET.fromstring(state).iter("ZoneGroup"):
        # The second speaker of a stereo pair and surrounds are invisible: they belong to another one.
        members = [m for m in group.findall("ZoneGroupMember") if m.get("Invisible") != "1"]
        coordinator = group.get("Coordinator")
        lead = next((m for m in group.findall("ZoneGroupMember") if m.get("UUID") == coordinator), None)
        if not members or lead is None:
            continue
        names = [lead.get("ZoneName", "")] + sorted({m.get("ZoneName", "") for m in members} - {lead.get("ZoneName", "")})
        rooms.append({
            "id": coordinator,
            "name": " + ".join(name for name in names if name),
            "host": urllib.parse.urlsplit(lead.get("Location", "")).hostname,
            "members": [m.get("UUID") for m in members],
        })
    return sorted(rooms, key=lambda room: room["name"].casefold())


class Speakers:
    """The Sonos rooms in the house. One speaker found is enough: it knows all the others."""

    def __init__(self, folder, fixed=()):
        self.file = folder / "speakers.json"
        self.lock = threading.Lock()
        self.fixed = [host for host in fixed if host]
        self.hosts = []
        self.found = []
        self.read_at = 0.0
        try:
            self.hosts = [host for host in json.loads(self.file.read_text()) if isinstance(host, str)]
        except (OSError, ValueError):
            pass

    def rooms(self, max_age=5.0):
        with self.lock:
            if self.found and time.monotonic() - self.read_at < max_age:
                return self.found
            for hosts in (lambda: self.fixed + self.hosts, self.search):
                for host in dict.fromkeys(hosts()):
                    try:
                        state = soap(host, TOPOLOGY, "GetZoneGroupState", timeout=3)["ZoneGroupState"]
                        found = parse_topology(state)
                    except (OSError, SoapFailure, KeyError, ET.ParseError):
                        continue
                    if not found:
                        continue
                    if self.found and [room["members"] for room in found] != [room["members"] for room in self.found]:
                        log.info("rooms now: %s", ", ".join(room["name"] for room in found))
                    self.found, self.read_at = found, time.monotonic()
                    known = [room["host"] for room in found]
                    if known != self.hosts:
                        self.hosts = known
                        try:
                            self.file.write_text(json.dumps(known))
                        except OSError as error:
                            log.warning("speakers not kept: %s", error)
                    return found
            # The network can be gone for a moment: the rooms are not.
            if time.monotonic() - self.read_at > 60:
                self.found = []
            return self.found

    def listing(self, known=None, patience=25.0):
        """The rooms as the apps see them, with a version. Asked with the version the app has, it waits for another."""
        end = time.monotonic() + patience
        while True:
            rooms = [{key: room[key] for key in ("id", "name", "members")} for room in self.rooms(1.5)]
            version = hashlib.sha256(json.dumps(rooms).encode()).hexdigest()[:16]
            if version != known or time.monotonic() >= end:
                return {"version": version, "rooms": rooms}
            time.sleep(1.5)

    def room(self, identity, max_age=5.0):
        """The group a speaker plays in now, by the id of any of its speakers."""
        for room in self.rooms(max_age):
            if identity == room["id"] or identity in room["members"]:
                return room
        raise Failure(404, "This Sonos room is not there any more.")

    @staticmethod
    def search():
        """Asks the network for Sonos speakers (SSDP)."""
        question = (
            "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\n"
            "ST: urn:schemas-upnp-org:device:ZonePlayer:1\r\n\r\n"
        ).encode()
        hosts = []
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 4)
            sock.settimeout(0.5)
            try:
                for _ in range(2):
                    sock.sendto(question, ("239.255.255.250", 1900))
            except OSError as error:
                log.warning("search: %s", error)
                return hosts
            end = time.monotonic() + 2.5
            while time.monotonic() < end:
                try:
                    answer, (host, _) = sock.recvfrom(4096)
                except OSError:
                    continue
                if b"Sonos" in answer and host not in hosts:
                    hosts.append(host)
        return hosts


# --- Being found ------------------------------------------------------------------------------------

MDNS = ("224.0.0.251", 5353)
SERVICE = "_unify-sonos._tcp.local"
PTR, A, TXT, SRV, ANY = 12, 1, 16, 33, 255


def own_address(host):
    """The address this computer has towards [host]; None without a network."""
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        try:
            sock.connect((host, 1400))
            address = sock.getsockname()[0]
        except OSError:
            return None
    # One it gave itself, for want of a network: nobody reaches it there.
    return None if address.startswith(("169.254.", "0.")) else address


def dns_name(labels):
    return b"".join(bytes([len(label)]) + label for label in (text.encode()[:63] for text in labels)) + b"\0"


def dns_questions(packet):
    """What a DNS query asks: names in lower case, with their types. Empty for an answer or nonsense."""
    try:
        _, flags, count = struct.unpack_from("!HHH", packet)
        if flags & 0x8000:
            return []
        found, at = [], 12
        for _ in range(min(count, 50)):
            labels, back, jumps = [], None, 0
            while packet[at]:
                if packet[at] & 0xC0:
                    jumps += 1
                    if jumps > 20:
                        return []
                    back = back or at + 2
                    at = struct.unpack_from("!H", packet, at)[0] & 0x3FFF
                else:
                    labels.append(packet[at + 1 : at + 1 + packet[at]].decode(errors="replace"))
                    at += 1 + packet[at]
            at = back or at + 1
            kind = struct.unpack_from("!H", packet, at)[0]
            at += 4
            found.append((".".join(labels).lower(), kind))
        return found
    except (struct.error, IndexError):
        return []


class Announcer:
    """Tells the apps where the server is (DNS-SD over multicast DNS), so that nobody types an address."""

    def __init__(self, port, name=None):
        self.port = port
        host = name or socket.gethostname().split(".")[0]
        service = SERVICE.split(".")
        self.service, self.instance = service, [f"Unify Sonos on {host}", *service]
        self.host = [re.sub(r"[^A-Za-z0-9-]", "-", f"unify-sonos-{host}"), "local"]
        self.sock = self.address = None

    def answer(self, address, query=None, ttl=120):
        """Everything an app needs, in one packet; [query] is the plain DNS query it answers, if it is one."""
        # A plain query's asker keeps no cache to be flushed, and wants its question back.
        unique, ttl = (0x8001, ttl) if query is None else (1, min(ttl, 10))

        def record(name, kind, kind_class, data):
            return dns_name(name) + struct.pack("!HHIH", kind, kind_class, ttl, len(data)) + data

        text = f"address={address}:{self.port}".encode()
        records = [
            record(self.service, PTR, 1, dns_name(self.instance)),
            record(self.instance, SRV, unique, struct.pack("!HHH", 0, 0, self.port) + dns_name(self.host)),
            record(self.instance, TXT, unique, bytes([len(text)]) + text),
            record(self.host, A, unique, socket.inet_aton(address)),
        ]
        question = b"" if query is None else dns_name(self.service) + struct.pack("!HH", PTR, 1)
        number = 0 if query is None else struct.unpack_from("!H", query)[0]
        return struct.pack("!HHHHHH", number, 0x8400, 1 if question else 0, len(records), 0, 0) + question + b"".join(records)

    def asks_for_us(self, packet):
        ours = {
            SERVICE: (PTR, ANY),
            ".".join(self.instance).lower(): (SRV, TXT, ANY),
            ".".join(self.host).lower(): (A, ANY),
        }
        return any(kind in ours.get(name, ()) for name, kind in dns_questions(packet))

    def open(self, address):
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            # Another responder on this computer may have the port too.
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.bind(("", MDNS[1]))
            own = socket.inet_aton(address)
            sock.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, socket.inet_aton(MDNS[0]) + own)
            sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, own)
            sock.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 255)
            sock.settimeout(10)
        except OSError:
            sock.close()
            raise
        return sock

    def run(self, stopped):
        checked = 0
        while not stopped.is_set():
            try:
                # At start the network may not be there yet, and the router can give another address.
                if self.sock is None or time.monotonic() - checked > 30:
                    checked = time.monotonic()
                    address = own_address(MDNS[0])
                    if address != self.address or self.sock is None:
                        self.close()
                        if address is None:
                            stopped.wait(5)
                            continue
                        self.sock, self.address = self.open(address), address
                        log.info("apps find this server at %s", address)
                        for _ in range(2):
                            self.sock.sendto(self.answer(address), MDNS)
                            stopped.wait(1)
                packet, asker = self.sock.recvfrom(9000)
                if self.asks_for_us(packet):
                    if asker[1] == MDNS[1]:
                        self.sock.sendto(self.answer(self.address), MDNS)
                    else:
                        self.sock.sendto(self.answer(self.address, packet), asker)
            except TimeoutError:
                continue
            except OSError as error:
                log.warning("being found: %s", error)
                self.close()
                stopped.wait(10)

    def goodbye(self):
        if self.sock:
            try:
                self.sock.sendto(self.answer(self.address, ttl=0), MDNS)
            except OSError:
                pass

    def close(self):
        if self.sock:
            self.sock.close()
        self.sock = self.address = None


# --- Songs ------------------------------------------------------------------------------------------


def probe(path):
    """The codec and sample rate of a file's first audio stream."""
    answer = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries", "stream=codec_name,sample_rate,channels",
         "-of", "json", "-protocol_whitelist", "file", str(path)],
        capture_output=True, timeout=60, check=False,
    )
    streams = json.loads(answer.stdout or b"{}").get("streams") or []
    if not streams:
        raise Failure(415, "This file has no sound the speakers can play.")
    return streams[0]["codec_name"], int(streams[0].get("sample_rate") or 0), int(streams[0].get("channels") or 2)


def conversion(codec, rate, channels):
    """How to make a file the speakers read: its ending, and ffmpeg's arguments for the sound."""
    plain = rate <= 48000 and channels <= 2
    if plain and codec == "mp3":
        return ".mp3", ["-c:a", "copy"]
    if plain and codec in ("aac", "alac"):
        # YouTube's files are fragmented, which Sonos does not read: one index at the front instead.
        return ".m4a", ["-c:a", "copy", "-movflags", "+faststart"]
    # Lossless as ALAC, FLAC files too: after a seek near a FLAC's end, a Play:1 tells a wrong position.
    return ".m4a", ["-c:a", "alac", "-movflags", "+faststart", "-ac", str(min(channels, 2)), "-ar", str(min(rate or 48000, 48000))]


def length_of(path):
    """How long a file plays, in seconds; 0 when it does not say."""
    answer = subprocess.run(
        ["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", "-protocol_whitelist", "file", str(path)],
        capture_output=True, text=True, timeout=60, check=False,
    )
    try:
        return max(0.0, float(answer.stdout.strip()))
    except ValueError:
        return 0.0


class Songs:
    """The songs handed over, ready for the speakers. The ones longest unused go when space runs out."""

    def __init__(self, folder, limit):
        self.folder = folder
        self.limit = limit
        self.lock = threading.Lock()
        self.lengths = {}
        folder.mkdir(parents=True, exist_ok=True)
        for left in folder.glob("incoming-*"):
            left.unlink(missing_ok=True)

    def find(self, key):
        for ending in TYPES:
            path = self.folder / (key + ending)
            if path.is_file():
                return path
        return None

    def length(self, path):
        """How long the song in a file really is: a service's own figure can be that of another recording."""
        if path.name not in self.lengths:
            self.lengths[path.name] = length_of(path)
        return self.lengths[path.name]

    def add(self, key, source, length, in_use=lambda: set()):
        """Keeps what [source] sends as the song [key]."""
        if length > MAX_UPLOAD:
            raise Failure(413, "This song is too large.")
        if shutil.disk_usage(self.folder).free < length * 2 + 500 * 1024**2:
            raise Failure(507, "The Sonos server has no space left.")
        handle, name = tempfile.mkstemp(prefix="incoming-", dir=self.folder)
        raw, ready = Path(name), None
        try:
            with os.fdopen(handle, "wb") as file:
                left = length
                while left:
                    part = source.read(min(left, 256 * 1024))
                    if not part:
                        raise Failure(400, "The song did not arrive whole.")
                    file.write(part)
                    left -= len(part)
            ending, arguments = conversion(*probe(raw))
            ready = raw.with_name(raw.name + ending)
            done = subprocess.run(
                ["ffmpeg", "-nostdin", "-v", "error", "-y", "-protocol_whitelist", "file", "-i", str(raw), "-map", "0:a:0",
                 "-map_metadata", "-1", *arguments, str(ready)],
                capture_output=True, timeout=900, check=False,
            )
            if done.returncode != 0:
                log.warning("ffmpeg: %s", done.stderr.decode(errors="replace")[-500:])
                raise Failure(415, "This song could not be prepared for the speakers.")
            with self.lock:
                for other in TYPES:
                    if other != ending:
                        (self.folder / (key + other)).unlink(missing_ok=True)
                ready.replace(self.folder / (key + ending))
                self.lengths.pop(key + ending, None)
                self.make_room({key} | in_use())
        finally:
            raw.unlink(missing_ok=True)
            if ready:
                ready.unlink(missing_ok=True)

    def make_room(self, keep):
        files = []
        for path in self.folder.iterdir():
            if path.suffix in TYPES and not path.name.startswith("incoming-"):
                state = path.stat()
                files.append((state.st_mtime, state.st_size, path))
        total = sum(size for _, size, _ in files)
        for _, size, path in sorted(files):
            if total <= self.limit:
                return
            if path.stem not in keep:
                path.unlink(missing_ok=True)
                self.lengths.pop(path.name, None)
                total -= size


# --- Playing ----------------------------------------------------------------------------------------


def clock(seconds):
    seconds = max(0, int(seconds))
    return f"{seconds // 3600}:{seconds // 60 % 60:02}:{seconds % 60:02}"


def seconds_of(text):
    parts = text.split(":")
    try:
        return sum(float(part) * 60**place for place, part in enumerate(reversed(parts)))
    except ValueError:
        return 0.0


def clean(text, limit=500):
    """Text that can stand in XML."""
    return re.sub(r"[^\t\n\r\x20-\ud7ff\ue000-\ufffd\U00010000-\U0010ffff]", "", str(text))[:limit]


def read_items(values):
    """The songs an app names, checked."""
    if not isinstance(values, list) or len(values) > 50:
        raise Failure(400, "items: a list of up to 50 songs.")
    items = []
    for value in values:
        if not isinstance(value, dict) or not ID.match(str(value.get("id", ""))) or not AUDIO_KEY.match(str(value.get("audio", ""))):
            raise Failure(400, "items: each needs an id and its audio.")
        artwork = str(value.get("artwork") or "")
        items.append({
            "id": str(value["id"]), "audio": str(value["audio"]),
            "title": clean(value.get("title") or ""), "artist": clean(value.get("artist") or ""),
            "album": clean(value.get("album") or ""),
            "artwork": clean(artwork, 2000) if re.match(r"https?://", artwork) else "",
            "duration": max(0, float(value.get("duration") or 0)),
        })
    return items


def didl(item, address, mime):
    """A song as the speakers and the Sonos app show it."""
    artwork = f"<upnp:albumArtURI>{escape(item['artwork'])}</upnp:albumArtURI>" if item["artwork"] else ""
    length = f" duration={quoteattr(clock(item['duration']))}" if item["duration"] else ""
    return (
        '<DIDL-Lite xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/" '
        'xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/">'
        f'<item id="unify-{item["id"]}" parentID="-1" restricted="1"><dc:title>{escape(item["title"])}</dc:title>'
        f'<dc:creator>{escape(item["artist"])}</dc:creator><upnp:album>{escape(item["album"])}</upnp:album>{artwork}'
        "<upnp:class>object.item.audioItem.musicTrack</upnp:class>"
        f'<res protocolInfo="http-get:*:{mime}:*"{length}>{escape(address)}</res></item></DIDL-Lite>'
    )


class Session:
    """What one app plays in one room: the song on now, and those handed over to follow it."""

    def __init__(self, identity, room, items, server):
        self.id = identity
        self.room = room
        self.items = items
        self.server = server
        self.lock = threading.RLock()
        self.state = "loading"  # loading, playing, paused, ended, failed, or released: something else plays there now
        self.position = 0.0
        self.measured = time.monotonic()
        self.duration = items[0]["duration"]
        self.started = False  # whether the song on now has been heard playing
        self.handed = None  # the id of the song the speaker was told to play next
        self.since = time.monotonic()  # when the speaker was last told to play

    def call(self, action, **arguments):
        return soap(self.room["host"], AV, action, arguments)

    def address(self, item):
        path = self.server.songs.find(item["audio"])
        if path is None:
            raise Failure(409, "A song was not handed over yet.")
        os.utime(path)
        # The speaker repeats the length it is told, and `stopped` tells an end from a stop by it.
        item["duration"] = self.server.songs.length(path) or item["duration"]
        # The address the speaker can reach this server at.
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.connect((self.room["host"], 1400))
            own = sock.getsockname()[0]
        return f"http://{own}:{self.server.port}/stream/{item['audio']}/{item['id']}{path.suffix}", TYPES[path.suffix]

    def start(self, position=0.0, playing=True):
        """Puts the first song on, from [position]."""
        item = self.items[0]
        address, mime = self.address(item)
        self.started, self.handed = False, None
        self.state, self.duration = "loading", item["duration"]
        self.move(position)
        self.since = time.monotonic()
        self.call("SetAVTransportURI", CurrentURI=address, CurrentURIMetaData=didl(item, address, mime))
        if position >= 1:
            try:
                self.call("Seek", Unit="REL_TIME", Target=clock(position))
            except SoapFailure as error:
                log.info("starting at the beginning: %s", error)
                self.move(0.0)
        if playing:
            self.call("Play", Speed=1)
        else:
            self.state = "paused"
        self.line_up()

    def line_up(self):
        """Tells the speaker which song follows, so it goes over to it without a gap."""
        following = self.items[1] if len(self.items) > 1 else None
        if (following and following["id"]) == self.handed:
            return
        try:
            if following:
                address, mime = self.address(following)
                self.call("SetNextAVTransportURI", NextURI=address, NextURIMetaData=didl(following, address, mime))
            else:
                self.call("SetNextAVTransportURI", NextURI="", NextURIMetaData="")
            self.handed = following and following["id"]
        except SoapFailure as error:
            # `watch` starts the next song itself when the speaker stops.
            log.info("next song not lined up: %s", error)

    def move(self, position):
        self.position, self.measured = position, time.monotonic()

    def now(self):
        """Where the song is. Speakers tell whole seconds only; the clock fills in between."""
        if self.state != "playing":
            return self.position
        return self.position + time.monotonic() - self.measured

    def watch(self):
        """Reads what the speaker does, and follows it on to the next song."""
        with self.lock:
            if self.state in ("ended", "failed", "released"):
                return
            transport = self.call("GetTransportInfo")
            info = self.call("GetPositionInfo")
            doing = transport.get("CurrentTransportState", "")
            address = info.get("TrackURI", "")
            playing_id = re.search(r"/stream/[^/]+/([^/.]+)\.", address)
            place = next((n for n, item in enumerate(self.items) if playing_id and item["id"] == playing_id[1]), None)
            fresh = time.monotonic() - self.since < 8
            if place is None:
                if address and not (fresh and not self.started):
                    self.state = "released"
                    log.info("%s: something else plays there now", self.room["name"])
                    return
                if doing != "STOPPED" or (fresh and not self.started):
                    return
                place = 0
            told = seconds_of(info.get("RelTime", ""))
            if place > 0:
                self.items = self.items[place:]
                self.duration = self.items[0]["duration"]
                self.started, self.handed = False, None
                self.move(told)
                self.line_up()
            length = seconds_of(info.get("TrackDuration", ""))
            if length > 0:
                self.duration = length
            if doing == "PLAYING":
                at = self.now()
                self.state, self.started = "playing", True
                # Within the second the speaker tells, the clock's own count is the better one.
                self.move(min(max(at, told), told + 1))
            elif doing == "PAUSED_PLAYBACK":
                if self.state == "playing" or abs(told - self.position) > 1:
                    self.move(told)
                self.state = "paused"
            elif doing == "STOPPED":
                self.stopped(fresh)

    def stopped(self, fresh):
        at = self.now()
        if not self.started:
            if not fresh and self.state != "paused":
                self.state = "failed"
                log.warning("%s: the speaker did not play the song", self.room["name"])
        elif self.duration and at < self.duration - 4:
            # Stopped from elsewhere, in the middle: it waits there.
            self.move(at)
            self.state = "paused"
        elif len(self.items) > 1:
            self.items = self.items[1:]
            self.start()
        else:
            self.move(self.duration or at)
            self.state = "ended"

    def resume(self):
        if self.call("GetTransportInfo").get("CurrentTransportState") == "STOPPED":
            self.start(self.position if self.state != "ended" else 0)
        else:
            self.call("Play", Speed=1)
            self.move(self.position)
            self.state = "playing"

    def pause(self):
        at = self.now()
        try:
            self.call("Pause")
        except SoapFailure as error:
            if error.code != 701:  # not playing (yet)
                raise
            self.call("Stop")
        self.move(at)
        self.state = "paused"

    def seek(self, position):
        if self.state == "ended":
            return self.start(position)
        self.call("Seek", Unit="REL_TIME", Target=clock(position))
        self.move(float(int(position)))

    def stop(self):
        try:
            self.call("Stop")
        except SoapFailure:
            pass
        self.state = "released"


class Server:
    def __init__(self, folder, port, limit, speakers=()):
        folder.mkdir(parents=True, exist_ok=True)
        self.port = port
        self.speakers = Speakers(folder, speakers)
        self.songs = Songs(folder / "songs", limit)
        self.sessions = {}
        self.lock = threading.Lock()

    def in_use(self):
        with self.lock:
            sessions = list(self.sessions.values())
        return {item["audio"] for session in sessions if session.state != "released" for item in list(session.items)}

    def watch(self):
        """Follows every room something of Unify's plays in."""
        while True:
            time.sleep(1)
            with self.lock:
                sessions = list(self.sessions.values())
            for session in sessions:
                try:
                    session.watch()
                except (OSError, SoapFailure, Failure, ET.ParseError) as error:
                    log.info("%s: %s", session.room["name"], error)
                except Exception:  # The watcher must outlive any one session.
                    log.exception("%s", session.room["name"])

    def session(self, room, identity):
        with self.lock:
            session = self.sessions.get(room["id"])
        if session is None or session.id != identity:
            raise Failure(409, "Something else plays in this room now.")
        return session

    def volume(self, room):
        return int(soap(room["host"], VOLUME, "GetGroupVolume").get("CurrentVolume") or 0)

    def describe(self, room):
        with self.lock:
            session = self.sessions.get(room["id"])
        answer = {"id": room["id"], "name": room["name"], "volume": self.volume(room)}
        if session:
            with session.lock:
                answer.update(
                    session=session.id, item=session.items[0]["id"], state=session.state,
                    position=round(max(0.0, session.now()), 2), duration=round(session.duration, 2),
                )
        return answer

    def command(self, room, name, body):
        if name == "volume":
            level = min(max(int(body.get("volume", -1)), 0), 100)
            soap(room["host"], VOLUME, "SnapshotGroupVolume")
            soap(room["host"], VOLUME, "SetGroupVolume", {"DesiredVolume": level})
            return
        identity = str(body.get("session", ""))
        if not ID.match(identity):
            raise Failure(400, "session: missing.")
        position = max(0.0, float(body.get("position") or 0))
        if name == "play":
            items = read_items(body.get("items"))
            if not items:
                raise Failure(400, "items: nothing to play.")
            session = Session(identity, room, items, self)
            session.address(items[0])
            with self.lock:
                before = self.sessions.get(room["id"])
            # One after the other: a watch of the session before must not act on the new one's speaker.
            with before.lock if before else threading.Lock():
                if before:
                    before.state = "released"
                with session.lock:
                    with self.lock:
                        self.sessions[room["id"]] = session
                    session.start(position)
            return
        session = self.session(room, identity)
        with session.lock:
            if session.state == "released":
                raise Failure(409, "Something else plays in this room now.")
            if name == "upcoming":
                session.items = session.items[:1] + read_items(body.get("items"))
                session.line_up()
            elif name == "pause":
                session.pause()
            elif name == "resume":
                session.resume()
            elif name == "seek":
                session.seek(position)
            elif name == "stop":
                session.stop()
            else:
                raise Failure(404, "Unknown command.")


# --- HTTP -------------------------------------------------------------------------------------------


def byte_range(header, size):
    """The first and last byte a Range header asks for; None for the whole file."""
    match = re.match(r"bytes=(\d*)-(\d*)\Z", header or "")
    if not match or match[0] == "bytes=-":
        return None
    if match[1]:
        first, last = int(match[1]), min(int(match[2]) if match[2] else size - 1, size - 1)
    else:
        first, last = max(size - int(match[2]), 0), size - 1
    if first > last:
        raise Failure(416, "No such part of the song.")
    return first, last


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    timeout = 60
    server_version = f"UnifySonos/{VERSION}"
    sys_version = ""
    app = None

    def log_message(self, format, *arguments):
        log.debug(format, *arguments)

    def do_GET(self):
        self.answer(self.read)

    def do_HEAD(self):
        self.answer(self.read)

    def do_PUT(self):
        self.answer(self.upload)

    def do_POST(self):
        self.answer(self.control)

    def answer(self, action):
        try:
            # Web pages have no business here; browsers always say so for anything that changes something.
            if self.headers.get("Origin"):
                raise Failure(403, "Not for web pages.")
            action(urllib.parse.urlsplit(self.path).path.strip("/").split("/"))
        except Failure as error:
            self.fail(error.status, str(error))
        except (BrokenPipeError, ConnectionResetError, TimeoutError):
            self.close_connection = True
        except (ValueError, TypeError) as error:
            self.fail(400, f"Not understood: {error}")
        except (OSError, SoapFailure, ET.ParseError, subprocess.TimeoutExpired) as error:
            log.warning("%s: %s", self.path, error)
            self.fail(502, "The speaker did not do that.")

    def fail(self, status, message):
        # The request's body may not have been read: the connection cannot be used again.
        self.close_connection = True
        try:
            self.send(status, {"error": message})
        except OSError:
            pass

    def send(self, status, value=None):
        body = b"" if value is None else json.dumps(value, ensure_ascii=False).encode()
        self.send_response(status)
        if body:
            self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        if self.close_connection:
            self.send_header("Connection", "close")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def length(self, most):
        length = int(self.headers.get("Content-Length") or -1)
        if length < 0:
            raise Failure(411, "Content-Length is missing.")
        if length > most:
            raise Failure(413, "Too much.")
        return length

    def read(self, path):
        match path:
            case ["v1"]:
                self.send(200, {"name": "Unify Sonos", "version": VERSION})
            case ["v1", "rooms"]:
                query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
                self.send(200, self.app.speakers.listing(query.get("known", [None])[0]))
            case ["v1", "rooms", identity]:
                self.send(200, self.app.describe(self.app.speakers.room(identity)))
            case ["v1", "audio", key] if AUDIO_KEY.match(key):
                if not self.app.songs.find(key):
                    raise Failure(404, "Not handed over.")
                self.send(200)
            case ["stream", key, name] if AUDIO_KEY.match(key):
                self.stream(key)
            case _:
                raise Failure(404, "Nothing here.")

    def upload(self, path):
        match path:
            case ["v1", "audio", key] if AUDIO_KEY.match(key):
                started = time.monotonic()
                length = self.length(MAX_UPLOAD)
                self.app.songs.add(key, self.rfile, length, self.app.in_use)
                log.info("%s: %.1f MB in %.1f s", key, length / 1e6, time.monotonic() - started)
                self.send(201)
            case _:
                raise Failure(404, "Nothing here.")

    def control(self, path):
        body = json.loads(self.rfile.read(self.length(MAX_JSON)) or b"{}")
        if not isinstance(body, dict):
            raise Failure(400, "Not understood.")
        match path:
            case ["v1", "rooms", identity, command]:
                room = self.app.speakers.room(identity)
                self.app.command(room, command, body)
                self.send(200, self.app.describe(room))
            case _:
                raise Failure(404, "Nothing here.")

    def stream(self, key):
        path = self.app.songs.find(key)
        if path is None:
            raise Failure(404, "Not handed over.")
        with path.open("rb") as file:
            size = os.fstat(file.fileno()).st_size
            part = byte_range(self.headers.get("Range"), size)
            first, last = part or (0, size - 1)
            self.send_response(206 if part else 200)
            self.send_header("Content-Type", TYPES[path.suffix])
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(last - first + 1))
            if part:
                self.send_header("Content-Range", f"bytes {first}-{last}/{size}")
            self.end_headers()
            if self.command == "HEAD":
                return
            # A speaker reads as it plays: between two reads it may be quiet for a long while (a pause).
            self.connection.settimeout(3600)
            file.seek(first)
            left = last - first + 1
            while left:
                data = file.read(min(left, 128 * 1024))
                if not data:
                    break
                self.wfile.write(data)
                left -= len(data)


class Http(ThreadingHTTPServer):
    def handle_error(self, request, client_address):
        # Apps and speakers drop connections they no longer need.
        log.debug("connection of %s ended", client_address[0], exc_info=True)


def make_http(app, address="0.0.0.0"):
    handler = type("UnifyHandler", (Handler,), {"app": app})
    http = Http((address, app.port), handler)
    http.daemon_threads = True
    app.port = http.server_address[1]
    return http


def main():
    logging.basicConfig(level=os.environ.get("LOG_LEVEL", "INFO"), format="%(levelname)s %(message)s")
    app = Server(
        Path(os.environ.get("DATA_FOLDER", "/data")),
        int(os.environ.get("PORT", "8674")),
        int(float(os.environ.get("CACHE_GB", "4")) * 1024**3),
        re.split(r"[,\s]+", os.environ.get("SONOS_SPEAKERS", "").strip()),
    )
    http = make_http(app)
    signal.signal(signal.SIGTERM, lambda *_: threading.Thread(target=http.shutdown).start())
    threading.Thread(target=app.watch, daemon=True).start()
    announcer, stopped = Announcer(app.port), threading.Event()
    threading.Thread(target=announcer.run, args=(stopped,), daemon=True).start()
    log.info("rooms: %s", ", ".join(room["name"] for room in app.speakers.rooms()) or "none found yet")
    log.info("listening on port %s", app.port)
    http.serve_forever()
    stopped.set()
    announcer.goodbye()


if __name__ == "__main__":
    main()

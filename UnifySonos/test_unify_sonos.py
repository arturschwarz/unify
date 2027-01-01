"""The server against a made-up speaker: `python3 -m unittest` here. Needs ffmpeg."""

import json
import os
import re
import struct
import subprocess
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path
from unittest import mock

import unify_sonos as sonos

TOPOLOGY = """<ZoneGroupState><ZoneGroups>
<ZoneGroup Coordinator="RINCON_A" ID="RINCON_A:1">
  <ZoneGroupMember UUID="RINCON_A" Location="http://127.0.0.1:1400/xml/device_description.xml" ZoneName="Kitchen"/>
  <ZoneGroupMember UUID="RINCON_A2" Location="http://127.0.0.2:1400/xml/device_description.xml" ZoneName="Kitchen" Invisible="1"/>
  <ZoneGroupMember UUID="RINCON_B" Location="http://127.0.0.3:1400/xml/device_description.xml" ZoneName="Bath &amp; Hall"/>
</ZoneGroup>
<ZoneGroup Coordinator="RINCON_C" ID="RINCON_C:1">
  <ZoneGroupMember UUID="RINCON_C" Location="http://127.0.0.4:1400/xml/device_description.xml" ZoneName="Attic"/>
</ZoneGroup>
</ZoneGroups></ZoneGroupState>"""


class Speaker:
    """Does what a Sonos speaker does when told, at once, and plays only when `play` moves it on."""

    def __init__(self):
        self.uri = self.next = self.metadata = ""
        self.state, self.at, self.volume = "STOPPED", 0, 20
        self.calls = []

    def __call__(self, host, service, action, arguments=None, timeout=5):
        arguments = arguments or {}
        self.calls.append(action)
        if action == "GetZoneGroupState":
            return {"ZoneGroupState": TOPOLOGY}
        if action == "SetAVTransportURI":
            self.uri, self.metadata, self.at, self.next, self.state = arguments["CurrentURI"], arguments["CurrentURIMetaData"], 0, "", "STOPPED"
        elif action == "SetNextAVTransportURI":
            self.next = arguments["NextURI"]
        elif action == "Play":
            self.state = "PLAYING"
        elif action == "Pause":
            if self.state != "PLAYING":
                raise sonos.SoapFailure(701, action)
            self.state = "PAUSED_PLAYBACK"
        elif action == "Stop":
            self.state, self.at = "STOPPED", 0
        elif action == "Seek":
            self.at = sonos.seconds_of(arguments["Target"])
        elif action == "GetTransportInfo":
            return {"CurrentTransportState": self.state}
        elif action == "GetPositionInfo":
            return {"TrackURI": self.uri, "RelTime": sonos.clock(self.at), "TrackDuration": ""}
        elif action == "GetGroupVolume":
            return {"CurrentVolume": str(self.volume)}
        elif action == "SetGroupVolume":
            self.volume = arguments["DesiredVolume"]
        return {}

    def go_over(self):
        """The song ends: on to the next one, or nothing."""
        self.uri, self.next, self.at = self.next or self.uri, "", 0
        if not self.uri.startswith("http") or not self.calls:
            self.state = "STOPPED"


def tone(folder, name, *arguments, seconds=12):
    path = Path(folder) / name
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", f"sine=440:duration={seconds}", *arguments, str(path)], check=True)
    return path.read_bytes()


class ServerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.files = tempfile.TemporaryDirectory()
        # As YouTube sends it: an index in pieces, which Sonos does not read.
        cls.song = tone(cls.files.name, "a.m4a", "-c:a", "aac", "-movflags", "frag_keyframe+empty_moov+default_base_moof")

    @classmethod
    def tearDownClass(cls):
        cls.files.cleanup()

    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.speaker = Speaker()
        patch = mock.patch.object(sonos, "soap", self.speaker)
        patch.start()
        self.addCleanup(patch.stop)
        self.app = sonos.Server(Path(self.folder.name), 0, 10 * 1024**2, ["127.0.0.1"])
        self.http = sonos.make_http(self.app, "127.0.0.1")
        threading.Thread(target=self.http.serve_forever, daemon=True).start()
        self.addCleanup(self.folder.cleanup)
        self.addCleanup(self.http.server_close)
        self.addCleanup(self.http.shutdown)

    def ask(self, method, path, body=None, headers=None):
        data = body if isinstance(body, bytes) else None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(f"http://127.0.0.1:{self.app.port}/{path}", data, headers or {}, method=method)
        try:
            with urllib.request.urlopen(request, timeout=30) as answer:
                return answer.status, answer.read(), answer.headers
        except urllib.error.HTTPError as error:
            with error:
                return error.code, error.read(), error.headers

    def tell(self, command, room="RINCON_A", expected=200, **body):
        status, answer, _ = self.ask("POST", f"v1/rooms/{room}/{command}", body)
        self.assertEqual(status, expected, answer)
        return json.loads(answer)

    def state(self):
        self.session().watch()
        return json.loads(self.ask("GET", "v1/rooms/RINCON_A")[1])

    def session(self):
        return self.app.sessions["RINCON_A"]

    def hand_over(self, *keys):
        for key in keys:
            self.assertEqual(self.ask("PUT", f"v1/audio/{key}", self.song)[0], 201)

    @staticmethod
    def item(identity, audio="song", **more):
        return {"id": identity, "audio": audio, "title": f"Song <{identity}>", "artist": "A & B", "duration": 99, **more}

    def test_rooms_are_groups_without_their_invisible_speakers(self):
        rooms = json.loads(self.ask("GET", "v1/rooms")[1])["rooms"]
        self.assertEqual(rooms, [
            {"id": "RINCON_C", "name": "Attic", "members": ["RINCON_C"]},
            {"id": "RINCON_A", "name": "Kitchen + Bath & Hall", "members": ["RINCON_A", "RINCON_B"]},
        ])
        # A room is found by any speaker of its group.
        self.assertEqual(self.app.speakers.room("RINCON_B")["id"], "RINCON_A")
        self.assertEqual(self.ask("GET", "v1/rooms/RINCON_X")[0], 404)

    def test_a_song_is_kept_with_one_index_at_its_front(self):
        self.assertEqual(self.ask("HEAD", "v1/audio/song")[0], 404)
        self.hand_over("song")
        self.assertEqual(self.ask("HEAD", "v1/audio/song")[0], 200)
        status, data, headers = self.ask("GET", "stream/song/x.m4a")
        self.assertEqual((status, headers["Content-Type"]), (200, "audio/mp4"))
        self.assertNotIn(b"moof", data)
        self.assertLess(data.index(b"moov"), data.index(b"mdat"))
        status, part, headers = self.ask("GET", "stream/song/x.m4a", headers={"Range": "bytes=10-19"})
        self.assertEqual((status, part, headers["Content-Range"]), (206, data[10:20], f"bytes 10-19/{len(data)}"))
        self.assertEqual(self.ask("GET", "stream/song/x.m4a", headers={"Range": f"bytes={len(data)}-"})[0], 416)

    def test_what_sonos_cannot_play_is_converted(self):
        self.ask("PUT", "v1/audio/studio", tone(self.files.name, "a.wav", "-ar", "96000", "-c:a", "pcm_s24le"))
        self.assertEqual(sonos.probe(self.app.songs.find("studio"))[:2], ("alac", 48000))
        self.ask("PUT", "v1/audio/flac", tone(self.files.name, "a.flac"))
        self.assertEqual(sonos.probe(self.app.songs.find("flac"))[0], "alac")
        self.ask("PUT", "v1/audio/mp3", tone(self.files.name, "a.mp3"))
        self.assertEqual(self.app.songs.find("mp3").suffix, ".mp3")
        self.assertEqual(self.ask("PUT", "v1/audio/text", b"no sound in here")[0], 415)
        self.assertEqual(list(self.app.songs.folder.glob("incoming-*")), [])

    def test_playing_goes_over_to_the_songs_handed_over(self):
        self.hand_over("song", "other")
        answer = self.tell("play", session="s", items=[self.item("one"), self.item("two", "other"), self.item("three")])
        self.assertEqual(answer["state"], "loading")
        # The file's own length, not the one told.
        self.assertAlmostEqual(answer["duration"], 12, delta=0.2)
        self.assertIn("Song &lt;one&gt;", self.speaker.metadata)
        self.assertIn("/stream/other/two.m4a", self.speaker.next)
        self.speaker.at = 3
        state = self.state()
        self.assertEqual((state["item"], state["state"]), ("one", "playing"))
        self.assertAlmostEqual(state["position"], 3, delta=0.5)
        self.speaker.go_over()
        self.assertEqual(self.state()["item"], "two")
        self.assertIn("/stream/song/three.m4a", self.speaker.next)
        # What follows can change at any time.
        self.tell("upcoming", session="s", items=[])
        self.assertEqual(self.speaker.next, "")

    def test_the_end_a_stop_and_a_song_not_taken_in_time(self):
        self.hand_over("song")
        self.tell("play", session="s", items=[self.item("one"), self.item("two")])
        self.speaker.at = 11
        self.state()
        self.speaker.state = "STOPPED"
        # The speaker did not go over by itself: the server puts the next song on.
        self.assertEqual(self.state()["item"], "two")
        self.assertEqual(self.speaker.state, "PLAYING")
        self.speaker.at = 5
        self.state()
        self.speaker.state = "STOPPED"
        stopped = self.state()
        self.assertEqual(stopped["state"], "paused")
        # It goes on from there.
        self.tell("resume", session="s")
        self.assertEqual((self.speaker.state, self.speaker.at), ("PLAYING", 5))
        self.speaker.at = 11
        self.state()
        self.speaker.state = "STOPPED"
        self.assertEqual(self.state()["state"], "ended")

    def test_controls(self):
        self.hand_over("song")
        self.tell("play", session="s", items=[self.item("one")], position=4)
        self.assertEqual(self.speaker.at, 4)
        self.state()
        self.assertEqual(self.tell("pause", session="s")["state"], "paused")
        self.assertEqual(self.tell("seek", session="s", position=8)["position"], 8)
        self.assertEqual(self.tell("resume", session="s")["state"], "playing")
        self.assertEqual(self.tell("volume", volume=130)["volume"], 100)
        self.tell("stop", session="s")
        self.tell("resume", session="s", expected=409)

    def test_only_one_app_plays_in_a_room(self):
        self.hand_over("song")
        self.tell("play", session="first", items=[self.item("one")])
        self.tell("play", session="second", items=[self.item("two")])
        self.tell("pause", session="first", expected=409)
        self.assertEqual(self.speaker.state, "PLAYING")
        # Something played from the Sonos app takes the room from Unify.
        self.state()
        self.speaker.uri = "x-sonos-spotify:else"
        self.assertEqual(self.state()["state"], "released")
        self.tell("pause", session="second", expected=409)
        self.assertEqual(self.speaker.state, "PLAYING")

    def test_requests_that_are_refused(self):
        self.hand_over("song")
        self.tell("play", session="s", items=[self.item("one", "missing")], expected=409)
        self.tell("play", session="s", items=[], expected=400)
        self.tell("play", session="s", items=[{"id": "../x", "audio": "song"}], expected=400)
        self.assertEqual(self.ask("GET", "stream/..%2f..%2fetc/x.m4a")[0], 404)
        self.assertEqual(self.ask("PUT", "v1/audio/song", self.song, {"Origin": "http://evil.example"})[0], 403)
        self.assertEqual(self.ask("POST", "v1/rooms/RINCON_A/pause", b"not json")[0], 400)

    def test_the_songs_longest_unused_make_room(self):
        self.hand_over("old", "new")
        old = self.app.songs.find("old")
        os.utime(old, (time.time() - 1000,) * 2)
        self.app.songs.limit = int(old.stat().st_size * 2.5)
        self.hand_over("newest")
        self.assertEqual([bool(self.app.songs.find(key)) for key in ("old", "new", "newest")], [False, True, True])

    def test_a_new_grouping_is_told_at_once(self):
        first = json.loads(self.ask("GET", "v1/rooms")[1])
        # Nothing new: the answer waits.
        speakers, began = self.app.speakers, time.monotonic()
        self.assertEqual(speakers.listing(first["version"], patience=1), first)
        self.assertGreaterEqual(time.monotonic() - began, 1)
        apart = TOPOLOGY.replace("""
  <ZoneGroupMember UUID="RINCON_B\"""", """</ZoneGroup><ZoneGroup Coordinator="RINCON_B" ID="RINCON_B:2">
  <ZoneGroupMember UUID="RINCON_B\"""")
        self.assertNotEqual(apart, TOPOLOGY)

        def ungroup():
            global TOPOLOGY
            TOPOLOGY = apart

        self.addCleanup(globals().__setitem__, "TOPOLOGY", TOPOLOGY)
        threading.Timer(1, ungroup).start()
        began = time.monotonic()
        answer = json.loads(self.ask("GET", f"v1/rooms?known={first['version']}")[1])
        self.assertLess(time.monotonic() - began, 6)
        self.assertEqual([room["name"] for room in answer["rooms"]], ["Attic", "Bath & Hall", "Kitchen"])
        # A moment without any speaker does not empty the list; a longer one does.
        with mock.patch.object(sonos, "soap", side_effect=OSError), mock.patch.object(speakers, "search", return_value=[]):
            self.assertEqual(len(speakers.rooms(0)), 3)
            speakers.read_at -= 61
            self.assertEqual(speakers.rooms(0), [])

    def test_being_found(self):
        announcer = sonos.Announcer(8674, "pi")

        def query(name, kind):
            return struct.pack("!HHHHHH", 7, 0, 1, 0, 0, 0) + sonos.dns_name(name.split(".")) + struct.pack("!HH", kind, 0x8001)

        self.assertTrue(announcer.asks_for_us(query("_Unify-Sonos._tcp.local", sonos.PTR)))
        self.assertTrue(announcer.asks_for_us(query("unify-sonos-pi.local", sonos.A)))
        self.assertFalse(announcer.asks_for_us(query("_airplay._tcp.local", sonos.PTR)))
        self.assertFalse(announcer.asks_for_us(announcer.answer("192.168.1.20")))
        # A name that points at itself, and cut packets, end.
        loop = struct.pack("!HHHHHH", 0, 0, 1, 0, 0, 0) + b"\xc0\x0c" + b"\0\x0c\0\x01"
        for packet in (loop, b"", b"\0" * 5, query(sonos.SERVICE, sonos.PTR)[:20]):
            self.assertFalse(announcer.asks_for_us(packet))
        plain = announcer.answer("192.168.1.20", query(sonos.SERVICE, sonos.PTR))
        self.assertEqual(struct.unpack_from("!HHHH", plain), (7, 0x8400, 1, 4))
        self.assertIn(b"address=192.168.1.20:8674", plain)

    def test_times(self):
        self.assertEqual(sonos.clock(3725.9), "1:02:05")
        self.assertEqual(sonos.seconds_of("1:02:05"), 3725)
        self.assertEqual(sonos.seconds_of("NOT_IMPLEMENTED"), 0)
        self.assertIsNone(re.search("[\x00-\x08]", sonos.clean("a\x00b")))


if __name__ == "__main__":
    unittest.main()

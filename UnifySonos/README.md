# UnifySonos

A small server that lets Unify play on Sonos speakers. It runs on a computer at home that is always
on, such as a Raspberry Pi. Unify's apps on the Mac, iPhone, Android and Windows hand it songs; it
passes them to the speakers.

## Setting it up

You need a 64-bit Raspberry Pi (or any other Linux computer) on the same network as the speakers, with
[Docker](https://docs.docker.com/engine/install/).

1. Copy this folder onto it and start the server there:

   ```sh
   git clone --depth 1 https://github.com/arturschwarz/unify.git
   cd unify/UnifySonos
   docker compose up -d --build
   ```

2. Open Unify on a device in the same network. It finds the server by itself. A Mac or an iPhone asks once
   whether Unify may find devices on your local network: allow it.
3. Choose a room with the speaker button in the player.

If no rooms appear, check that the device is on the same network as the server and not in a guest Wi-Fi,
which keeps devices from finding each other. On a Mac or an iPhone, check that Unify is allowed under
**Privacy & Security › Local Network** in the system's settings. To update the server, run `git pull` and the
last command again.

Rooms are grouped and ungrouped in the Sonos app; a group shows as one room in Unify, within
a few seconds.

### Settings

Put these in a file named `.env` next to `compose.yaml`, if you need them:

| Name | Default | |
| --- | --- | --- |
| `PORT` | `8674` | Where the server listens. Unify finds another one too. |
| `CACHE_GB` | `4` | How much of the disk songs may take. The ones not played for longest go first. |
| `SONOS_SPEAKERS` | | The address of one or more speakers, if they are not found by themselves. |

### Only for your home network

The server has no password: anyone on your network can play on the speakers through it, as they can with
the Sonos app. Do not open its port to the internet. It never receives your sign-ins: the apps fetch each
song themselves and send the server only the audio, with the title, artist, album and cover address.

## How it works

The apps keep the queue, shuffle and repeat, and hand over the current song and the next three. The server
makes each file one that Sonos plays and seeks in (`ffmpeg`), lines up the next song so that it follows
without a gap, and watches the speakers once a second. It uses the speakers' own UPnP interface on the local
network and no Sonos account.

## Being found

The server answers multicast DNS queries for `_unify-sonos._tcp.local`. The TXT record's `address` is where
the HTTP interface is, as `192.168.1.20:8674`; the apps accept only private IPv4 addresses there.

## HTTP interface

JSON over HTTP. Errors are `{"error": "..."}`; requests from web pages (with an `Origin`) are refused.

| Request | |
| --- | --- |
| `GET /v1/rooms` | `{"version", "rooms": [{"id", "name", "members"}]}`; `members` are the speakers of a group |
| `GET /v1/rooms?known={version}` | The same, once the rooms are others than in that version, or after 25 seconds |
| `GET /v1/rooms/{room}` | The room's state: `id`, `name`, `volume` (0–100) and, for what Unify plays there, `session`, `item`, `state`, `position`, `duration` (seconds) |
| `HEAD /v1/audio/{key}` | 200 when the server has the song, 404 when not |
| `PUT /v1/audio/{key}` | Hands over a song's file |
| `POST /v1/rooms/{room}/play` | `{"session", "items", "position"}`: plays the items from a position in the first |
| `POST /v1/rooms/{room}/upcoming` | `{"session", "items"}`: replaces what follows the current item |
| `POST /v1/rooms/{room}/pause`, `resume`, `stop` | `{"session"}` |
| `POST /v1/rooms/{room}/seek` | `{"session", "position"}` |
| `POST /v1/rooms/{room}/volume` | `{"volume"}` |

An item is `{"id", "audio", "title", "artist", "album", "artwork", "duration"}`, with `audio` the key of a
song handed over. `state` is `loading`, `playing`, `paused`, `ended`, `failed` or `released` (something else
plays in the room now). The client makes up the `session` with each `play`; a command for one that no longer
plays is refused with 409. Every `POST` answers with the room's state.

Keys are `yt-` with a YouTube video's ID, `sc-` with a SoundCloud track's, or `file-` with a hash for the
user's own files, so that a song one device handed over is not sent again by another.

## Working on it

`python3 -m unittest` in this folder runs the tests against a made-up speaker; they need `ffmpeg`.

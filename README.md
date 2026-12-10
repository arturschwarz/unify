# Unify

A native macOS port of [Melo](https://github.com/aarush-io/melo), the Android music app, at MVP
scope: Spotify, YouTube Music and SoundCloud in one SwiftUI player. It shares no code with the
Android app and does not use Kotlin Multiplatform. It re-implements the same protocols in Swift,
using Melo's code and its [`protocol/`](https://github.com/aarush-io/melo/tree/main/protocol) notes
as the reference. Wherever this README says "the Android app", it means Melo.

> Unify is an independent project. It is not affiliated with, endorsed by or connected to Spotify,
> YouTube, Google or SoundCloud.

## What the MVP does

| | Sign-in | Library | Search | Playback |
| --- | --- | --- | --- | --- |
| **Spotify** | Login5 with an email code or a password (ClientToken + Hashcash first) | Rootlist playlists, Liked Songs (Collection v2), playlist contents (Playlist4), hydrated through Extended Metadata | `searchview/v3` | Through the track's YouTube Music match (`TrackMatcher`) |
| **YouTube Music** | Google's own sign-in page in a web view; the cookies are kept | Library playlists (incl. Liked Music) | Anonymous InnerTube | Player endpoint with client fallback, AAC (itag 139/140) read in 900 kB ranges |
| **SoundCloud** | soundcloud.com's own sign-in page in a web view (`oauth_token` + `oauth_refresh_token`) | Likes, library playlists | `api-v2` with the website's client id | HLS (AAC, then MP3) through AVPlayer |

The app also has a queue, Now Playing, media keys and a playback menu (⌘Space, ⌘←, ⌘→, ⌘R to
refresh the library), and:

- **Header:** the window buttons, search and the account button stay on top of every page, the full
  screen player included. The account button (or ⌘,) opens Settings, which leads to Account Settings.
- **Home:** lists to jump back into, recently played, Spotify's mixes made for you, your top artists
  and most played playlists, new music for you, and YouTube Music's suggestions (personal when signed
  in to Google). The rankings come from a listening history kept on this Mac only.
- **New music for you:** this year's and last year's releases of the artists you play and keep (a
  play weighs three songs kept in a playlist or among likes), then of the artists their YouTube
  Music pages relate most often, the nearest sign of genre YouTube gives, and the new releases
  everyone sees only where they credit one of those artists. With nothing new from anyone you like,
  Home shows YouTube Music's own new releases.
- **Playlists:** double-click one in the sidebar to play it. The magnifier on a list's page (or ⌘F)
  narrows it to the songs whose title, artist or album hold what is typed; Play and Shuffle then
  play those. Sort it by playlist order, recently
  added or reverse order; the choice is remembered per list. "Recently added" uses the add dates of
  Spotify and of SoundCloud likes. YouTube Music, SoundCloud playlists and imported ones give none,
  so there it goes by where new songs are put.
- **Import:** playlists exported from the Android app with "Export as CSV" (⌘⇧I). They are kept on
  this Mac. The phone's own files and add-on tracks are left out. Right-click songs in any list
  (search included) to add them to such a playlist or take them out; this changes the Mac's copy
  only, not the account playlists or the phone.
- **Music videos:** the full screen player (opened with the mini player's expand button) has a
  button that switches to the video of a YouTube track that has one, including a Spotify track whose
  YouTube Music match is a video. With "Show video by default for YouTube Music" on in Settings,
  those tracks open on the video, which is loaded from the moment they start (and uses that much
  more data). A second, muted player follows the audio, so a picture that fails only brings the
  cover back. It reads the file as a playlist of the byte ranges in its segment index: given the
  file itself, AVPlayer reads through all of it before showing a frame.

- **Local audio files:** the "Local Audio Files" section of the sidebar lists folders from this Mac.
  Its "+" (or a local playlist's) takes folders and songs: a folder is searched for audio files,
  subfolders included, and listed as a folder of its own, searched again at launch and whenever
  its page opens (new files appear, deleted ones drop out; a folder that cannot be found, such as
  one on a disk not connected, keeps its songs). Songs chosen on their own go to "Added Files". The
  files stay where they are; Unify keeps a bookmark, so a moved file is found again. Title, artist,
  album and cover come from the files' tags. The search in the header finds them too: first among
  "All", or alone with "Local Files". Anything AVFoundation plays works (MP3, AAC/M4A, ALAC,
  WAV, AIFF, FLAC); other files are named and left out. Files can be added to local playlists from
  any list. A file always shows as downloaded and plays without a connection; downloading a
  playlist never fetches it. Removing a folder, or a song from Added Files, takes it out of the
  local playlists too, never off the disk.
- **Menu bar:** the Unify "U" in the menu bar opens a mini player (song, position, controls and
  volume) with Open Unify and Quit Unify. While it is open, the song's music video (if it has one)
  plays behind the controls, cropped to fill the panel. Black bars baked into the video (a 4:3 or
  widescreen picture in a 16:9 file) are found in the decoded frames and cut off too; the setting is not needed, and choosing the
  cover for a track in the large player keeps the cover here too. Closing the window, or Quit in the Dock, leaves Unify
  playing in the menu bar without a Dock icon; opening the window brings the icon back. ⌘Q and Quit
  in the menu bar player quit.
- **Picking up where you stopped:** on quitting, the song playing (or paused), where it stopped and
  the rest of its queue are kept in `~/Library/Caches/in.unify.mac/Playback`. The next launch shows
  that song paused at that point; Play (or the play key) loads it and starts there, or wherever the
  slider was moved to first.
- **Equalizer** (Settings): ten bands an octave apart from 32 Hz to 16 kHz, with presets. It runs in
  the audio tap of every item AVPlayer plays, with as much headroom as the largest boost so nothing
  clips. AVFoundation runs no tap on HLS, so SoundCloud tracks streamed that way are not shaped;
  downloaded ones are.
- **Overlap songs** (Settings): up to 12 seconds. The next song is made ready in a second player 20
  seconds before the end, and the two cross with equal-power curves. A seek, a pause or a skip ends
  the fade. Not with Repeat One.
- **Downloads:** the download button on a playlist's or a list of likes' page keeps its songs in
  Application Support, two at a time: YouTube Music tracks (and Spotify tracks, through their match)
  read as playback reads them, SoundCloud MP3 files copied and HLS joined into one file. Downloaded
  songs play from their files. A downloaded list follows its playlist while online (new songs are
  fetched, removed ones deleted): a local playlist as it changes, a service's whenever the library
  is refreshed (at launch and with ⌘R) or its page opens. A song taken out of a playlist is deleted
  from this Mac once no downloaded list holds it. The sidebar's playlists are kept between
  launches, so downloaded ones open without a connection. Settings shows the room they take.
- **Cover art:** kept on disk by its content (the hash of its bytes), so a picture reached through
  several addresses is stored once and covers show at once after a restart, and offline. Decoded
  pictures are shared in memory by every view, and a four-picture cover is composed once from its
  parts.

Not ported yet: playlist writes, likes, album and artist pages, lyrics, Discord, Android Auto,
add-ons and playlist export.

## Layout

```
Unify/Core        Protobuf reader/writer, JSON helpers, HTTP, keychain, the Music model, sorting,
                 CSV import, local playlists, listening history, the cover art store
Unify/Spotify     ClientToken, Hashcash, Login5, spclient requests and decoders
Unify/YouTube     InnerTube clients, catalogue, Home and new releases, stream resolution, decipher
                 (JavaScriptCore), yt-dlp's solver (Solver/), BotGuard proof-of-origin tokens (web
                 view), account, TrackMatcher
Unify/SoundCloud  api-v2 client, session renewal, parsers
Unify/Playback    AVPlayer queue and crossfade, the YouTube resource loader, the music video follower,
                 the audio tap (equalizer and signal meter), downloads
Unify/UI          SwiftUI views and the web sign-in sheet
UnifyTests        Unit tests with doubles, and opt-in live tests
scripts          potoken-check: the token web page against a stand-in for BotGuard
```

| Android app | Unify |
| --- | --- |
| `SpotifySession`, `Login5`, `Hashcash`, `Proto` | `Spotify/SpotifySession.swift`, `Spotify/Hashcash.swift`, `Core/Proto.swift` |
| `SpotifyLibrary`, `SpotifyCatalog`, `SpotifySearch` | `Spotify/SpotifyCatalog.swift` |
| `YouTubeMusic`, `YouTubeClients`, `YouTubeDecipher` (WebView) | `YouTube/YouTubeMusic.swift`, `YouTubeClients.swift`, `YouTubeDecipher.swift` (JavaScriptCore) |
| `YouTubeAccount`, `YouTubeLibrary`, `GoogleSignInScreen` | `YouTube/YouTubeAccount.swift`, `UI/WebSignInView.swift` |
| `TrackMatcher` | `YouTube/TrackMatcher.swift` |
| `SoundCloud`, `SoundCloudAccount`, `SoundCloudSignInScreen` | `SoundCloud/SoundCloud.swift`, `UI/WebSignInView.swift` |
| `YouTubeDataSource` (ExoPlayer) | `Playback/YouTubeResourceLoader.swift` (`AVAssetResourceLoaderDelegate`) |
| `SoundCloudMediaSource` | AVPlayer's own HLS |
| `PlaylistCsv`, `ListeningHistoryStore` | `Core/PlaylistCSV.swift`, `Core/ListeningHistory.swift` |
| `VideoPlayback` (merged media source) | `Playback/MusicVideo.swift` (second player) |
| `YouTubePages.homePage` | `YouTube/YouTubeHome.swift` |
| Android Keystore + SharedPreferences | macOS keychain (secrets) + UserDefaults (device id, matches, visitor id) + Application Support (history, imported playlists) |

## When YouTube asks to confirm you are not a bot

YouTube sometimes refuses anonymous playback from a connection. Signed in to YouTube Music, Unify
then plays through your account, as the Android app does: the first anonymous client is tried, then YouTube
Music's web client with your session (then the embedded and creator web clients), its address
unscrambled by yt-dlp's solver, with a proof-of-origin token appended and your cookie sent to
YouTube's media servers only. A track that needed the account is asked that way first next time.
Unlike the Android app, which only asks for pictures anonymously, such a track's music video also comes from
the account's answer. Google may restrict an account it sees used
by other apps. Without an account Unify says why and stops, rather than skipping through the queue.

It can also mint proof-of-origin tokens as the Android app does. This is **off by default**: tried on a refused
connection, BotGuard ran and issued its integrity token, but the mobile web and web clients were
still refused, so it does not lift this check. Turn it on with

```sh
defaults write in.unify.mac youtube.poTokens -bool true
```

A hidden web view, which can load nothing itself, runs YouTube's BotGuard challenge, and the stream
is asked from the mobile web or web client with a token for the anonymous identity, its address
carrying a token for the video (the bindings of the Android app's InnerTubeX). Web addresses are scrambled by
YouTube's player script, which `YouTubeDecipher` unscrambles; YouTube changes that script often.

## Build and run

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
xcodegen generate
xcodebuild -project Unify.xcodeproj -scheme Unify -derivedDataPath build build
open build/Build/Products/Debug/Unify.app   # or open Unify.xcodeproj and run
```

The app icon is Unify's own: the PNGs in `Unify/Assets.xcassets/AppIcon.appiconset`, one per size
macOS asks for. Replace them all together to change it.

The project is generated from `project.yml`, and `Unify.xcodeproj` is not committed. Builds are
signed ad hoc. Because the signature changes with every build, macOS may ask once per build before
it lets Unify read the keychain.

## Tests

The suites keep three things apart:

- **Contracts checked with doubles** (`SpotifyTests`, `YouTubeSoundCloudTests`, `LibraryTests`,
  `HomeAndVideoTests`, `PoTokenTests`, `AccountPlaybackTests`, `ArtworkStoreTests`, `EqualizerTests`,
  `DownloadsTests`, `NewMusicTests`). These use hand-built Protobuf, JSON and CSV and no network.
  The equalizer's filters are measured on sine waves; `DownloadsTests` also plays two AAC files made
  in the test as downloads, and measures the decoded signal after a seek and across the transition.
  The token web page has its own check with a stand-in for BotGuard, also without network (the test
  runner cannot host a web view); the command is at the top of `scripts/potoken-check/main.swift`.

  ```sh
  xcodebuild test -project Unify.xcodeproj -scheme Unify
  ```

- **Live, without accounts** (`LiveServiceTests`). These are opt-in and run against the real
  services:

  ```sh
  TEST_RUNNER_UNIFY_LIVE=1 xcodebuild test -project Unify.xcodeproj -scheme Unify -only-testing:UnifyTests/LiveServiceTests
  ```

  They cover the following. The player runs at volume 0 during these tests.
  - **Spotify ClientToken:** a token with Hashcash, without an account.
  - **Track matching:** a Spotify track resolves to its YouTube Music match.
  - **YouTube Music playback:** the decoded signal AVPlayer renders is measured through an
    `MTAudioProcessingTap`, after a seek to 45 s and again after the transition to the next track.
  - **SoundCloud playback:** AVFoundation runs no audio tap on HLS items, so this test checks
    playback differently. It confirms that the player moves on after a seek to 30 s, then decodes
    the HLS segment at that point separately. The player's own output for SoundCloud is not
    measured.
  - **Music video:** frames are decoded from the picture and checked against the audio's position
    (within 0.2 s) at the start, after a seek, after a pause and in the next track, with the audio's
    decoded signal measured as above.
  - **Home:** the anonymous Home page and new releases, and a new album opened as a playlist.
  - **Equalizer:** a YouTube Music track with a preset on, its signal measured after the equalizer,
    from the start and after a seek.
  - **Overlap:** with 4 s of overlap the next song takes over about 4 s before the first one's end,
    with sound while both play and after the first has faded out.
  - **Downloads:** a YouTube Music track and a SoundCloud HLS track are downloaded; each file is as
    long as its song and plays from disk with sound, from the start and after a seek.
  - **New music:** artists' pages are found by name and give dated releases and related artists, and
    a release opens as its songs.

- **Live with an account:** nothing in this category has been run yet. These parts are still
  unverified against the real services: the Spotify sign-in and library reads (including the
  playlists' add dates), the YouTube Music library and personal Home through a Google sign-in, and
  the SoundCloud likes (including their dates) and playlists through a SoundCloud sign-in.

A moving position, the playing state or a full buffer does not prove there is sound. New playback
tests must check the decoded signal.

## Client identity

The Spotify requests use the client constants of the analysed Android package (9.2.0.26), as the Android app
does. They are not a developer app registration. The ClientToken device description
(`NativeAndroidData`) is filled with this Mac's screen, OS version and model identifier.

## Credits

Unify is a modified version of [Melo](https://github.com/aarush-io/melo), the Android music app by
Aarush Sagar ([aarush-io](https://github.com/aarush-io)) and the Melo contributors. Starting on
8 December 2026, Melo's logic was translated from Kotlin for Android into Swift for macOS. Unify
uses its own interface, and some features are added or left out. All credit for the original
design and for working out the services' protocols goes to Melo's authors.

## License

GPL-3.0, like Melo (see [LICENSE](LICENSE)). As a translation of Melo's logic, Unify is a modified
version of Melo under section 5 of the license. The YouTube client list and decipher
transforms come from the Android app's ports of Resona (MIT) and yt-dlp-android (MIT). `Unify/YouTube/Solver/`
is [yt-dlp's EJS solver](https://github.com/yt-dlp/ejs) (Unlicense, bundling meriyah, ISC, and
astring, MIT), as shipped with InnerTubeX; the files keep their notices.

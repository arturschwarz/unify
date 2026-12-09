# Unify

A native macOS port of an Android music app, at MVP scope: Spotify, YouTube Music and SoundCloud
in one SwiftUI player. It shares no code with the Android app and does not use Kotlin Multiplatform.
It re-implements the same protocols in Swift, using the Android app's code and its `protocol/` notes
as the reference.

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
  and most played playlists, and YouTube Music's new releases and suggestions (personal when signed
  in to Google). The rankings come from a listening history kept on this Mac only.
- **Playlists:** double-click one in the sidebar to play it. Sort it by playlist order, recently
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

Not ported yet: playlist writes, likes, album and artist pages, lyrics, downloads, the equalizer,
Discord, Android Auto, add-ons and playlist export.

## Layout

```
Unify/Core        Protobuf reader/writer, JSON helpers, HTTP, keychain, the Music model, sorting,
                 CSV import, local playlists, listening history
Unify/Spotify     ClientToken, Hashcash, Login5, spclient requests and decoders
Unify/YouTube     InnerTube clients, catalogue, Home and new releases, stream resolution, decipher
                 (JavaScriptCore), yt-dlp's solver (Solver/), BotGuard proof-of-origin tokens (web
                 view), account, TrackMatcher
Unify/SoundCloud  api-v2 client, session renewal, parsers
Unify/Playback    AVPlayer queue, the YouTube resource loader, the music video follower, the audio-tap
                 signal meter
Unify/UI          SwiftUI views and the web sign-in sheet
UnifyTests        Unit tests with doubles, and opt-in live tests
scripts          make-app-icon.swift: regenerates the app icon from the Android app's launcher icon;
                 potoken-check: the token web page against a stand-in for BotGuard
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

The app icon is the Android app's launcher icon (the part the launcher mask shows, in macOS's rounded
square). After changing the Android icon, run `swift scripts/make-app-icon.swift` with the path to its
`ic_launcher_foreground.png` to regenerate it.

The project is generated from `project.yml`, and `Unify.xcodeproj` is not committed. Builds are
signed ad hoc. Because the signature changes with every build, macOS may ask once per build before
it lets Unify read the keychain.

## Tests

The suites keep three things apart:

- **Contracts checked with doubles** (`SpotifyTests`, `YouTubeSoundCloudTests`, `LibraryTests`,
  `HomeAndVideoTests`, `PoTokenTests`, `AccountPlaybackTests`). These use hand-built Protobuf, JSON and CSV and no network.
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

## License

GPL-3.0, like the Android app. This app is a translation of the Android app's logic. The YouTube client list and decipher
transforms come from the Android app's ports of Resona (MIT) and yt-dlp-android (MIT). `Unify/YouTube/Solver/`
is [yt-dlp's EJS solver](https://github.com/yt-dlp/ejs) (Unlicense, bundling meriyah, ISC, and
astring, MIT), as shipped with InnerTubeX; the files keep their notices.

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
refresh the library).

Not ported yet: playlist writes, likes, albums and artist pages, lyrics, downloads, the equalizer,
Discord, Android Auto, add-ons, music videos and Google sign-in to Spotify.

## Layout

```
Unify/Core        Protobuf reader/writer, JSON helpers, HTTP, keychain, the Music model
Unify/Spotify     ClientToken, Hashcash, Login5, spclient requests and decoders
Unify/YouTube     InnerTube clients, catalogue, stream resolution, decipher (JavaScriptCore), account, TrackMatcher
Unify/SoundCloud  api-v2 client, session renewal, parsers
Unify/Playback    AVPlayer queue, the YouTube resource loader, the audio-tap signal meter
Unify/UI          SwiftUI views and the web sign-in sheet
UnifyTests        Unit tests with doubles, and opt-in live tests
scripts          make-app-icon.swift: regenerates the app icon from the Android app's launcher icon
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
| Android Keystore + SharedPreferences | macOS keychain (secrets) + UserDefaults (device id, matches, visitor id) |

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

- **Contracts checked with doubles** (`SpotifyTests`, `YouTubeSoundCloudTests`). These use
  hand-built Protobuf and JSON answers and no network.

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

- **Live with an account:** nothing in this category has been run yet. These parts are still
  unverified against the real services: the Spotify sign-in and library reads, the YouTube Music
  library through a Google sign-in, and the SoundCloud likes and playlists through a SoundCloud
  sign-in.

A moving position, the playing state or a full buffer does not prove there is sound. New playback
tests must check the decoded signal.

## Client identity

The Spotify requests use the client constants of the analysed Android package (9.2.0.26), as the Android app
does. They are not a developer app registration. The ClientToken device description
(`NativeAndroidData`) is filled with this Mac's screen, OS version and model identifier.

## License

GPL-3.0, like the Android app. This app is a translation of the Android app's logic. The YouTube client list and decipher
transforms come from the Android app's ports of Resona (MIT) and yt-dlp-android (MIT).

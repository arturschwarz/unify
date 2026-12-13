# Working in this repository

- Unify is a native SwiftUI app for macOS, with an iPhone app (`UnifyiOS`) that compiles the same services, playback, library and `AppModel`, plus the views in `Unify/UI/Shared`; its own interface is in `UnifyiOS`. Mac-only code stays behind `#if os(macOS)`. It shares no code with the Android app it is ported from, [Melo](https://github.com/aarush-io/melo), and must not introduce Kotlin Multiplatform; Melo and its [`protocol/`](https://github.com/aarush-io/melo/tree/main/protocol) notes are the reference for how each service works.
- CarPlay (`UnifyiOS/CarPlay`) needs the `com.apple.developer.carplay-audio` entitlement, which Apple grants per team on request. Only simulator builds carry it (`CODE_SIGN_ENTITLEMENTS[sdk=iphonesimulator*]`); a device build must stay signable without it. Keep what the car lists in `CarPlayContent.swift`, testable without CarPlay, and the templates in `CarPlayScene.swift`.
- The project file is generated: edit `project.yml`, then run `xcodegen generate`. `Unify.xcodeproj` is not committed.
- The bundle identifier is `de.arturschwarz.unify`, in `project.yml` and as `appIdentifier` in `Core/AppFiles.swift`. Do not change it: installed copies keep their preferences, keychain items and caches under it.
- Spotify is the metadata source (library, playlists, search) over the Android client's own protocols: ClientToken, Login5, spclient (Playlist4, Collection v2, Extended Metadata, searchview). Do not substitute Spotify for Developers OAuth, the Web API or a playback web view. The client constants are those of the analysed Android package, not a developer registration.
- Every Spotify track plays through its YouTube Music match (`TrackMatcher`). There is no Spotify audio path.
- YouTube Music audio is AAC in MP4 only (AVFoundation does not play WebM/Opus). `YouTubeResourceLoader` reads it in bounded ranges with the user agent of the client that resolved the address, and re-resolves through another client when the CDN refuses it.
- SoundCloud serves HLS; AVPlayer plays it directly. Encrypted or preview-only transcodings are never used. A SoundCloud account is signed out only when its refresh token is refused (400/401), never on a network failure.
- Secrets (Spotify stored credential, Google cookies, SoundCloud tokens) go in the keychain only, never in UserDefaults or logs.
- A moving position, the playing state or a full buffer does not prove there is sound. New playback tests must check the decoded signal after seeks and across track transitions (`SignalMeter`).
- Keep three things apart: contracts checked with doubles, live tests without an account (`UNIFY_LIVE=1`), and successes against a real account. Call a feature working against the services only after the matching kind of run.
- Everything in the repository is written in English.
- The README is for users: keep it free of implementation details. Its screenshots must show made-up data, never a real account.

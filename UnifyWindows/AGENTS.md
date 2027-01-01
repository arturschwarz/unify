# Working in this repository

- Unify for Windows: C# and Avalonia, .NET 10. It is a translation of the Mac app in `../Unify` (Swift), whose
  behaviour and design are the reference: 1:1, except for what is listed under "Differences". The two share no code.
- `src/Unify`: `Core` (files, settings, state), `Playback`, `Spotify`, `SoundCloud`, `YouTube`, `App` (model, tray, media
  keys), `UI` (views in code, no XAML). `State<T>` and `Reaction` in `Core/Reactive.cs` do what `@Observable` does on the
  Mac: `control.Track(…)` runs again when a state it read changes. States belong to the UI thread.
- It targets `net10.0` (runs on a Mac, for development and tests) and `net10.0-windows10.0.19041.0` (the app). Windows-only
  code stands behind `#if WINDOWS` or `OperatingSystem.IsWindows()`; build both before calling a change done.
- `scripts/build.sh [project]`, `scripts/test.sh [name]`, `scripts/publish.sh` (the folder for the PC). Tests and
  development runs on a Mac need Homebrew's `ffmpeg`, of the same major version as the DLLs in `publish.sh`.
  `../scripts/release-windows.sh` makes the zip for a GitHub release and prints the SHA-256 line its notes need.
- Updates (`App/Updater.cs`): the new version's own `Unify.exe --install <process> <folder>` puts it in place. Installed
  versions call it that way and look for `Unify-<version>-windows.zip`, holding a `Unify` folder: neither may change.
  Where the app's folder needs an administrator, the update goes to `%LOCALAPPDATA%\Programs\Unify` and the old copy
  opens that one.
- `tools/Screens` draws every screen with made-up data, without a display. `tools/TokenCheck` makes YouTube's tokens in
  the hidden web page, which the tests cannot do.
- The identifier `de.arturschwarz.unify` and the data folder `%LOCALAPPDATA%\Unify` stay as they are.
- Spotify is the metadata source over the Android client's own protocols (ClientToken, Login5, spclient). No Spotify for
  Developers OAuth, Web API or playback web view. Every Spotify track plays through its YouTube Music match.
- YouTube audio is AAC in MP4, read in bounded ranges with the user agent of the client that resolved the address, and
  resolved again through another client when refused.
- SoundCloud: encrypted or preview-only transcodings are never used. An account is signed out only when its refresh token
  is refused (400/401), never on a network failure.
- Secrets go through `Secrets` (DPAPI) only, never into settings or logs.
- A moving position does not prove there is sound: playback tests measure the decoded signal (`SignalMeter`) after seeks
  and across transitions.
- Keep three things apart: contracts checked with doubles, live tests without an account (`UNIFY_LIVE=1`), and successes
  against a real account. Say which one was run, and on which system.
- Everything in the repository is written in English. The README, in the repository's root, is for users; it has no
  Windows screenshots.

## Differences from the Mac app

Windows' window buttons; the system tray instead of the menu bar; updates are checked by the release's
SHA-256 only, as the app is not signed; no AirPlay button; Inter and Material
Symbols instead of San Francisco and SF Symbols; adding folders and adding files are two menu entries; the equalizer
also shapes SoundCloud streams; the pointer is a hand over everything that can be clicked.

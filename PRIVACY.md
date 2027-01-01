# Privacy

**The short version:** Unify has no servers and collects nothing. It runs on your Mac, Windows PC,
iPhone or Android phone and talks only to the music services you use, and, except on the iPhone, to
GitHub to look for updates. There is no
Unify account, no analytics, no crash reporting, no advertising and no tracking. Nothing you do in
Unify is sent to its developer.

## What stays on your Mac

Everything Unify keeps is stored on your Mac, in these places:

| What | Where |
| --- | --- |
| Your listening history, your own playlists, downloaded songs, the music folders you added, and the list of your services' playlists | `~/Library/Application Support/Unify` |
| Cover art, the song you stopped at so Unify can pick up where you left off, and an update while it is being installed | `~/Library/Caches/de.arturschwarz.unify` |
| Your settings, and what Unify remembers to work faster: which YouTube Music song matches a Spotify track, a random device ID for Spotify, a visitor ID from YouTube and SoundCloud's public client ID | Unify's preferences (`de.arturschwarz.unify`) |
| Your sign-ins: Spotify's stored credential, your Google session for YouTube Music, your SoundCloud tokens | The macOS keychain only, never in files or logs |

On the iPhone, the same things are kept inside Unify's own storage on the iPhone, which no other app
can read. Songs you add from the Files app are copied to Unify's folder, which you see in Files
under **On My iPhone › Unify**. Your sign-ins are in the iPhone's keychain.

On Windows, everything Unify keeps is in `%LOCALAPPDATA%\Unify`. Your sign-ins there are encrypted by
Windows for your user account. `log.txt` in that folder notes what went wrong during playback,
downloads and updates; it never leaves your PC.

Your listening history is used only to arrange the Home page: what you played lately, your top
artists and playlists, and new music from the artists you like. It never leaves your device.

The sign-in windows keep nothing on disk: their cookies and website data exist only while the window
is open. Unify reads nothing from your web browsers.

## What the services receive

Unify connects from your Mac or iPhone directly to the services below, without any server of ours in between. Each
service handles what it receives under its own privacy policy.

**Spotify** ([privacy policy](https://www.spotify.com/legal/privacy-policy/))
- Your sign-in, and requests for your library, playlists, Liked Songs, recommendations, profile and
  searches.
- The changes you make there from Unify: songs you add to your playlists, and songs you like or
  unlike.
- Like Spotify's own Android app, a description of the device: your Mac's model identifier (such
  as `Mac15,6`), its screen size and macOS version, and a random device ID made by Unify. On the
  iPhone: its hardware model code, its iOS version, a fixed screen size and a random device ID. On
  Windows: the PC's maker and model, its Windows version, its screen size and a random device ID.
- When you sign in with a password, Unify sends it to Spotify once and keeps only the credential
  Spotify returns.

**YouTube Music and Google** ([privacy policy](https://policies.google.com/privacy))
- Searches, the Home page's suggestions, new releases and artist pages, and the audio and music
  videos you play.
- When you are signed in: your library playlists and Liked Music, and the changes you make there
  from Unify (songs you add to your playlists, and songs you like or unlike).
- To play a Spotify song, Unify searches YouTube Music for its title and artist.
- To find new music for you, Unify looks up the artists you play and keep on YouTube Music.
- When you are signed in to YouTube Music, these requests are made with your Google account, so
  Google sees them as your account's activity. Google may restrict accounts it sees used by other
  apps.

**SoundCloud** ([privacy policy](https://soundcloud.com/pages/privacy))
- Your sign-in, searches, your likes and playlists, and the songs you play.
- The changes you make there from Unify: songs you add to your playlists, and songs you like or
  unlike.

**Cover art** is loaded from the services' image servers.

**GitHub**, on the Mac, Windows and Android ([privacy statement](https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement))
- When Unify starts, and every six hours while it runs, it asks GitHub for the latest release of
  Unify. The request carries only Unify's version. When you choose to update, the new version is
  downloaded from GitHub. GitHub sees your IP address, as any website does.

**Your own Sonos server**, only if you run one
- To find it, Unify asks your home network whether there is one. The question stays in that network.
- The songs you play on a Sonos speaker, with their title, artist, album and cover address. They go to the
  computer you run the server on and from there to your speakers, over your home network and without
  encryption. The speakers load the cover from the service's image server. The server keeps the songs it was
  handed until it needs the space. It never receives your sign-ins.

Signing in to YouTube Music, SoundCloud or Spotify with Google happens on the service's own sign-in
page, in a browser window inside Unify. Unify does not see the password you type there.

## What does not leave your device

- Your listening history and your own playlists.
- The audio files on your Mac or iPhone and the folders you added.
- Your downloads.

macOS itself may contact Apple the first time you open Unify, to confirm that Apple has checked the
app (notarization). That is part of macOS, not of Unify.

## Removing your data

- **Sign out** of a service in Settings → Account Settings. This deletes that sign-in from the
  keychain.
- **Clear your listening history** in Settings → Listening History.
- **Remove playlists, music folders and downloads** in Unify. Removing a music folder leaves the
  files on your Mac untouched.
- **Remove everything:** quit Unify, delete `~/Library/Application Support/Unify` and
  `~/Library/Caches/de.arturschwarz.unify`, run `defaults delete de.arturschwarz.unify` in Terminal,
  and delete the items named `de.arturschwarz.unify` in Keychain Access.
- **On the iPhone:** sign out of each service in Settings → Accounts, then delete the app.
  Deleting it removes everything Unify kept, including the songs you added from Files.
- **On Windows:** turn off opening at sign-in in Settings, quit Unify from its icon in the system
  tray, and delete its folder and `%LOCALAPPDATA%\Unify`.

## Changes

This policy is part of Unify's source code, so every change to it is visible in the repository's
history. If you have a question about your privacy in Unify, please open an issue on GitHub.

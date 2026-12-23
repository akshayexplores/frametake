# FrameTake

A native Mac screen recorder for making walkthroughs, tutorials, and demos. Record a display or an individual window, add your webcam, and save the finished MP4 on your Mac. FrameTake works offline with no account or uploads.

![FrameTake recording canvas and background gallery](docs/frametake-studio.png)

## Install

Requires macOS 15 or later. FrameTake supports Apple silicon and Intel Macs.

A signed download will be available on [GitHub Releases](https://github.com/akshayexplores/frametake/releases) once Apple notarization is complete. You can build the app locally now with the Xcode Command Line Tools.

```sh
./build.sh
open .build/FrameTake.app
```

## Record

1. Choose a display or window in **Capture**, then choose your camera and audio inputs.
2. Open **Style** to choose a Bryn scene or built-in color, import a background image, or adjust the padding and webcam framing. Use **Live Preview** to check the composition.
3. Click **Record**. Use the FrameTake menu bar icon to pause, resume, or stop and save.
4. Find the finished MP4 in **Recordings**. The default save folder is `~/Movies/FrameTake`. Change it in **Output**, where you can also select 720p, 1080p, or 4K at a target rate of 30 or 60 fps.

Recording a window limits the video to that window. If app audio is enabled, the capture can include audio from other windows belonging to the selected app. The camera and backdrop are baked into the MP4. When both audio sources are enabled, FrameTake mixes them into one playback track while saving.

## Teleprompter

Open **Teleprompter** and paste your script. Adjust the text size and scroll speed, then choose **Rehearse** to try the floating reader. With **Show and scroll when recording starts** enabled, the reader automatically opens on the next take. You can move or resize it, pause its scrolling, restart it, or stop and save the recording.

The script is saved on your Mac. For full-display recording with the reader, FrameTake uses macOS Screen Recording permission to exclude its own windows from the recording. Single-window capture already limits the video to the selected window.

## Build and release

```sh
./build.sh --universal
swiftc -swift-version 5 -O -target "$(uname -m)-apple-macosx15.0" \
  Sources/Layout.swift Sources/Recording.swift Checks/RecordingCheck.swift \
  -o .build/recording-check
.build/recording-check
```

Run `.build/recording-check --capture-fixture` with terminal Screen Recording permission to record and decode a synthetic test window.

For distribution, install a **Developer ID Application** identity and configure a `notarytool` Keychain profile. Then run `./release.sh` with the full certificate name in `FRAMETAKE_SIGNING_IDENTITY` and the profile name in `FRAMETAKE_NOTARY_PROFILE`. The script signs the universal app with hardened runtime, submits it to Apple, staples the ticket, verifies Gatekeeper, and writes the ZIP and SHA-256 checksum under `.build/release/`.

## License

[MIT](LICENSE)

# MuzicBox — user manual

MuzicBox turns your Mac into a small live mixer. It mixes your microphone with music from apps on the
Mac (YouTube, Spotify, Apple Music…) and plays the result through your speakers, with EQ, reverb,
echo, feedback suppression and autotune. Use it for karaoke at home, a small event, a class or a
livestream, and record what you play.

The app is in Vietnamese. In this manual, button names are written as they appear on screen, with
the English meaning in brackets the first time.

Building the app from source, testing and releases: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## Contents

1. [What you need](#what-you-need)
2. [Install](#install)
3. [First launch](#first-launch)
4. [Quick start: play music through MuzicBox](#quick-start-play-music-through-muzicbox)
5. [Add your microphone](#add-your-microphone)
6. [Simple and Advanced mode](#simple-and-advanced-mode)
7. [The window, part by part](#the-window-part-by-part)
8. [Recording](#recording)
9. [Control from the menu bar](#control-from-the-menu-bar)
10. [Control from a phone](#control-from-a-phone)
11. [Mac volume keys](#mac-volume-keys)
12. [Scenes (presets)](#scenes-presets)
13. [Subwoofer and monitor outputs](#subwoofer-and-monitor-outputs)
14. [Stop feedback (howling)](#stop-feedback-howling)
15. [Autotune](#autotune)
16. [Keyboard shortcuts](#keyboard-shortcuts)
17. [When something goes wrong](#when-something-goes-wrong)

## What you need

- A Mac with Apple Silicon (M1 or later) and macOS 14.2 or later.
- Speakers or headphones. Any output works: the Mac's own speakers, USB or Bluetooth speakers, an
  audio interface.
- A microphone, if you want to sing or speak. A USB microphone or an audio interface with a
  microphone works best. Bluetooth microphones add too much delay for live singing.

## Install

1. Get the installer file `MuzicBox-X.Y.Z.pkg` (from the project's Releases page, or from the person
   who gave you the app).
2. Open it and follow the steps. macOS asks for your Mac password.
3. MuzicBox is installed in the Applications folder.

If macOS says the installer "can't be opened because it is from an unidentified developer": in
Finder, right-click the file and choose **Open**, then **Open** again. Or open System Settings →
Privacy & Security and click **Open Anyway**.

To update, install the new `.pkg` over the old version. If MuzicBox is running, the installer closes
it first. Your settings, scenes and recordings are kept.

## First launch

Open MuzicBox from the Applications folder or Launchpad.

**The tour.** The first time, a short guided tour highlights the main buttons one at a time. Click
**Tiếp** (next) to go on, **Quay lại** (back) to go back, or **Bỏ qua** (skip) to close it. To see it
again later: menu **Help → Hướng dẫn nhanh** (quick guide).

**Permissions.** macOS asks for permissions the first time MuzicBox needs them. Click **Allow** each
time:

| macOS asks for | Needed for | If you clicked Don't Allow |
|---|---|---|
| Microphone | Using a microphone | System Settings → Privacy & Security → Microphone → turn on MuzicBox |
| System audio recording | Taking music from other apps | System Settings → Privacy & Security → Screen & System Audio Recording → turn on MuzicBox |
| Accessibility | Only for the Mac volume keys option | System Settings → Privacy & Security → Accessibility → turn on MuzicBox |
| Incoming network connections | Only for phone control | Click Allow when it appears |

Only one MuzicBox runs at a time. If you open it again while it is already running, the window of the
running copy comes to the front.

## Quick start: play music through MuzicBox

In Simple mode (the default), MuzicBox starts by itself and is ready for music from your apps:

1. Play something in any app, for example a YouTube video in Safari or Chrome.
2. The sound now goes through MuzicBox. You see the level move on channel **2 · APP**.
3. Choose the app on the APP channel: **Tất cả app** (all apps), or one app only.
4. Choose an EQ that matches the music under the app name: **Pop**, **Ballad / Nhạc vàng**,
   **Bolero**, **Rock**, **EDM / Remix**, **Rap / Hip-hop**, **Acoustic**, **Giọng nói / Podcast**
   (speech), **Karaoke (mic)**, or **Phẳng** (flat, no change). MuzicBox remembers your choice.
5. Set the volume with the **MAIN** fader on the right.

While MuzicBox takes an app's sound, that app plays only through MuzicBox, so you never hear it twice.
When you stop MuzicBox or turn the channel off, the app plays normally again.

## Add your microphone

1. Connect the microphone (or audio interface) before you start.
2. Click **MIC OFF** in the top bar so that it shows **MIC ON**. The first time, macOS asks for
   microphone permission: click **Allow**.
3. Channel **1 · MIC** starts muted on purpose. Pull its fader down, click its **MUTE** to unmute it,
   then raise the fader slowly while you speak.
4. If you hear a howl, mute at once with **MUTE ALL** (or the Space bar), then see
   [Stop feedback](#stop-feedback-howling).

To pick which microphone and speakers MuzicBox uses, turn on Advanced mode and open **THIẾT LẬP**
(setup), tab **Thiết bị & kết nối** (devices and connections).

**MIC OFF** means MuzicBox does not use the microphone at all: the orange microphone dot in the macOS
menu bar goes off, and music from apps keeps playing.

## Simple and Advanced mode

The **NÂNG CAO** (advanced) switch in the top bar changes how much of the mixer you see. Switching
never changes the sound that is playing.

| | Simple (switch off) | Advanced (switch on) |
|---|---|---|
| For | Music and karaoke at home | Events, bands, more than two sources |
| Channels | Up to 8, basic controls | Up to 8, full controls |
| Effects | EQ by music genre | EQ, gate, compressor, reverb, echo, feedback suppression, autotune |
| At launch | Starts by itself with your last settings, **microphone off** | Your last settings, but stopped and with **MUTE ALL** on, until you press START and Space |

**MuzicBox remembers your settings.** Volumes, mutes, EQ and effects, channel sources, the devices you
picked and the buffer size come back the next time you open it, also after an update or a reinstall. If
the speakers you picked are not connected, MuzicBox uses the Mac's default output for that time. The
first time you open it, the music channel is on with the master at 0 dB in Simple mode, and everything is
muted in Advanced mode.

If an effect from Advanced mode is still on while you are in Simple mode, a banner says so, with a
button to open Advanced mode.

## The window, part by part

The window has a top bar, an editor screen (Advanced mode only) and the console with the channel
strips.

**Top bar**, left to right:

| Control | What it does |
|---|---|
| **START** / **STOP** | Start or stop the sound |
| **MIC ON** / **MIC OFF** | Use the microphone or not |
| State light | **ĐÃ DỪNG** (stopped), **ĐANG MỞ…** (starting), **MUTED**, **ON AIR** (playing), **LỖI** (error) |
| **MUTE ALL** (Space) | Silence every output at once. Shows **MUTED ALL** while on |
| **PANIC** (Esc) | Advanced mode: mute immediately |
| **GHI** (⌘R) | Start or stop recording |
| **SCENE**, **Lưu…** | Advanced mode: load or save a scene |
| **TRỄ**, **CPU**, **DROP** | Delay in ms, processing load, and dropouts. In Advanced mode, click to open diagnostics |
| **IN → OUT** | The microphone and speakers in use. In Advanced mode, click to open setup |
| **NÂNG CAO** | Simple / Advanced mode |
| Sliders icon | Advanced mode: **THIẾT LẬP** (setup) |
| Arrow-up icon | Hide the window. The sound keeps playing; see [the menu bar](#control-from-the-menu-bar) |

**Channel strips.** Each channel has a source (a microphone input, one app, or all apps), its own
fader and **MUTE**. In Advanced mode each strip also has gain, pan, **SOLO** and sends to the effects,
monitor and sub. Lit buttons on a strip (HPF, GATE, COMP, EQ, FB, TUNE) show which processing is on;
click one to open its page in the editor. Double-click a channel's name to rename it. Only channels with
a source are shown; click **Thêm nguồn** (add source) after the last one to add another, up to 8.

**Remove a channel:** click **✕** next to its source, or choose **Xoá kênh…** (remove channel) at the
bottom of the source menu, then confirm. This clears the source, name, EQ, effects and fader level; the
sound stops for about a second if it is playing. Saved scenes do not change. Choose **Tắt** (off) instead
to disconnect the source and hide the channel but keep its settings. You cannot remove a channel while recording.

**Masters**, on the right: **REV** and **ECHO** (effect returns), **MON** (monitor output), **SUB**
(subwoofer), and **MAIN** (the main speakers, with **MAIN OUT** mute and the master fader).

**Knobs and faders:** drag up or down. Hold ⌥ (Option) for fine steps. Double-click to go back to the
default value. The MAIN fader has no default, so a double-click never makes the speakers louder.

**Meters:** green is normal, amber (from −12 dB) is getting loud, and red (from −3 dB) is too loud: turn
that channel down.

## Recording

Click **GHI** in the top bar, or press ⌘R. Press START first.

- Recordings go to the **Music/MuzicBox** folder by default.
- Recording continues while **MUTE ALL** is on, so you can record quietly.
- If the Mac goes to sleep, the recording continues in a new file after it wakes. If the speakers are
  unplugged, the recording stops; the file recorded so far is kept.

In Advanced mode, **THIẾT LẬP → GHI ÂM** (recording) lets you choose:

- **Nguồn ghi** (what to record): the whole mix, and/or each channel as its own file.
- **Định dạng** (format): **WAV 24-bit** (default, opens in every editor), **WAV 32-bit float**
  (never distorts), or **M4A** (small files).
- **Thư mục lưu** (folder): where the files go. **Hiện trong Finder** shows them.
- The status panel shows the recording time, file size, the time left on the disk and any lost audio.

## Control from the menu bar

The MuzicBox icon in the macOS menu bar (top right of the screen) opens a quick mixer, even when the
window is hidden:

- START / STOP, **MIC**, **MUTE ALL**, **PANIC**, **REC**.
- **EFFECT**: **TUNE** (autotune), **AUTO** (autotune follows the key of the music), **CHỐNG HÚ**
  (feedback suppression) for the microphone channel, and **ECHO**, **REVERB**.
- A fader and mute for MAIN, each channel in use, SUB and MON.
- **Điều khiển web** (phone control) and **Phím âm lượng → MAIN** (volume keys) switches.
- **Badge cạnh màn hình** (screen-edge badge) switch, see below.
- **MỞ MIXER** (open the mixer window), the scene list, and **THOÁT** (quit).

Hiding the window with the arrow-up icon (or the red close button) keeps the sound playing and saves
CPU. To quit MuzicBox, use **THOÁT** in this panel, or ⌘Q while the window is open.

### Screen-edge badge

Turn on **Badge cạnh màn hình** to keep a small tab at the side of the screen, above every window and
full-screen app. It is off until you turn it on, and MuzicBox remembers the choice.

- The tab shows the state (green = on air, red = muted) and has keys for the microphone and MUTE ALL.
- Click the top of the tab for MAIN, **PANIC**, **ECHO**, **REVERB**, **REC** and START / STOP. Click the
  arrow row to fold it again.
- Drag the top of the tab to move it. It snaps to the left or right side and stays there next time.
- The badge can be seen when you share or record the whole screen. **ẨN BADGE** turns it off.

## Control from a phone

Control the mixer from a phone or tablet browser. There is nothing to install on the phone.

1. On the Mac, turn on **Điều khiển web** in the menu-bar panel (or in **THIẾT LẬP → Thiết bị & kết
   nối**). It shows an address such as `http://192.168.1.6:8080`, a QR code and a 4-digit PIN.
2. Connect the phone to the **same Wi-Fi** as the Mac.
3. Scan the QR code (or type the address) and enter the PIN.

The phone can start and stop, mute, set every channel and effect, and load scenes. If the Wi-Fi drops,
only the control is lost: the sound keeps playing, and the page reconnects by itself. Changing the PIN
disconnects every phone. After 10 wrong PINs in a minute, that phone must wait a minute.

At events, use a separate Wi-Fi router for the mixer rather than a shared guest network.

## Mac volume keys

Turn on **Phím âm lượng → MAIN** in the menu-bar panel to use the keyboard volume keys for MuzicBox's
MAIN level instead of the Mac's volume:

- Volume up / down: MAIN ±2 dB (hold ⌥⇧ for ±0.5 dB). It never goes above 0 dB.
- Mute key: mutes **MAIN OUT**.
- A small display at the bottom of the screen shows the level.

This needs the Accessibility permission, and it is off every time MuzicBox starts.

## Scenes (presets)

A scene stores how the channels sound: EQ, gate, compressor, feedback notches, autotune, effect sends,
reverb, echo and the limiter. It does **not** store faders, mutes, sources, the master level or the
devices, so loading a scene never makes the speakers louder.

- Built-in scenes: **Nói** (speech), **Karaoke**, **Ballad nhiều reverb** (ballad with lots of
  reverb). They can't be changed; save a copy under a new name instead.
- In Advanced mode: choose a scene in the top bar. **ĐÃ SỬA** (changed) means it has unsaved changes.
  **Lưu…** saves it.
- Your scenes are files in `~/Library/Application Support/MuzicBox/Presets/`. You can copy them to
  another Mac, or load one with **Nhập…** (import) on the scene page.

## Subwoofer and monitor outputs

In Advanced mode MuzicBox can drive more than one output device at the same time:

- **SUB** sends bass to a separate subwoofer device. Choose the device on the SUB strip. **X-OVER**
  takes the bass from the main mix (a crossover, 40–200 Hz); **AUX** lets each channel send its own
  amount. The SUB page sets the crossover, delay, polarity and EQ. **MAIN** can also cut its own bass
  at the same frequency so the two fit together.
- **MON** sends a separate mix to headphones or stage speakers. Choose the device on the MON strip and
  set each channel's MON send. While a channel is soloed, MON plays only the soloed channels.

Sub and monitor settings belong to your room, not to scenes, and MuzicBox remembers them.

In Simple mode the **SUB** strip always takes its bass from the main mix. Its fader is at −∞ the first
time: raise it to hear the sub. An **AUX** setup from Advanced mode is kept for when you go back.

## Stop feedback (howling)

Feedback is the loud howl when the microphone picks up the speakers.

1. Press **MUTE ALL** (Space) or **PANIC** (Esc) at once.
2. Move the microphone away from and behind the speakers, and lower the MIC fader.
3. Turn on **CHỐNG HÚ** (feedback suppression) on the microphone channel: in the menu-bar panel, or
   with the FB button on the strip in Advanced mode. It finds the howling frequency and cuts only that
   frequency.
4. Before an event, use **RING OUT (học hú)** (learn the feedback) on the feedback page: start it, then raise the master
   slowly. Each time the system starts to ring, MuzicBox places a permanent cut. Stop learning and
   save the scene.

Feedback suppression and autotune can each be on for at most 2 channels.

## Autotune

**TUNE** corrects the pitch of a singing voice towards the nearest note of a key and scale. Turn it on
in the menu-bar panel or with the TUNE button on the microphone strip. On the TUNE page:

- **Key** and **scale**: pick them by hand, or use **AUTO** (**TỰ ĐỘNG**) to follow the key of the
  music playing from an app. AUTO needs 10–20 seconds of music to find the key; **DÒ LẠI** listens
  again.
- **Speed**: fast (20–80 ms) is a clear correction; slow (150 ms and more) is very light.
- **Hard tune**: the robot or rap effect.

Autotune works for one voice at a time, not for chords or backing tracks.

## Keyboard shortcuts

| Key | Action |
|---|---|
| Space | **MUTE ALL** on / off |
| Esc | **PANIC**: mute immediately |
| ⌘R | Start / stop recording |
| ⌘Q | Quit (while the window is open) |

## When something goes wrong

| What you see | What to do |
|---|---|
| No sound at all | Check the state light shows **ON AIR**. Check **MUTE ALL**, **MAIN OUT** and the channel **MUTE** are off and the MAIN fader is up. In Advanced mode **MUTE ALL** is always on when MuzicBox opens. |
| Music plays but not through MuzicBox | Check the APP channel's source. Allow **System audio recording** (see [First launch](#first-launch)). |
| The microphone is silent | Check **MIC ON**, the MIC channel is unmuted, and the microphone permission is allowed. A message on the channel says when the microphone is unplugged. |
| Speakers unplugged | MuzicBox stops and mutes; your apps play from the Mac's default output again. When you plug the speakers back in, MuzicBox starts again by itself, with **MUTE ALL** as it was before the unplug: if the sound was on, it comes back on. Turn the MAIN fader down before you plug them back in if you want to start quiet. |
| Microphone unplugged | The music keeps playing. When you plug the microphone back in, it joins again by itself. |
| After the Mac wakes from sleep | MuzicBox finds your devices again and starts by itself, muted. If the speakers aren't back yet, it waits for them. |
| A red **LỖI** banner | Read the message. **THIẾT LẬP** in the banner opens the device setup. |
| Crackles or dropouts (**DROP** counts up) | In **THIẾT LẬP**, choose a larger buffer (256 or 512). Close heavy apps. |
| The voice sounds late | In **THIẾT LẬP**, choose a smaller buffer (128 or 64). Use a wired microphone, not Bluetooth. Bluetooth and AirPlay speakers or headphones also add a delay that the buffer cannot lower: use wired ones to sing or play games. |
| The orange microphone dot stays on with **MIC OFF** | Your speakers are an audio interface that also has inputs; macOS may open those inputs while app sound is used. A warning line in the app explains this. |
| A permission seems stuck | Remove MuzicBox from the list in System Settings → Privacy & Security, then add it again. |

For a report to send to the developer, open **THIẾT LẬP → Chẩn đoán** (diagnostics).

# pc-switch

Turn my home PC on from my phone, use it, and turn it off again.

My main setup is my PC at home. When I was out and finally got unblocked on something, I was stuck until I got back. If I was traveling without my laptop, I had to rush home.

In Egypt my connection was so slow that it was hard to get anything done, and I didn't want to carry a laptop and charger around either. Now I only need enough signal to start my PC and message Claude on it. The downloads and the real work run on my internet at home.

I know there are cloud options, but I'd have less control, and I like having my own PC and all my files. This way I can travel light, and I don't have to leave the desktop on all the time.

<p>
  <img src="docs/images/off.png" width="32%" alt="The page when the PC is off, with a Turn on button">
  <img src="docs/images/controls.png" width="32%" alt="The page when the PC is on, with volume, mute, play, lock and close windows buttons">
  <img src="docs/images/screen-zoomed.png" width="32%" alt="The PC's screen on a phone, zoomed in on a terminal">
</p>

<sub>These are the real pages connected to a made-up desktop, so you're not looking at my actual screen.</sub>

## How it works

A Raspberry Pi Zero 2 W stays on at home and serves a small web page. I open it on my phone and log in.

```mermaid
flowchart LR
    phone["My phone"] <-->|"private page over Tailscale"| pi["Raspberry Pi"]
    pi -->|"wake up"| pc["My PC"]
    pc -->|"anything for me to do?"| pi
    pc -->|"live screen"| pi
```

- **On:** the Pi sends a Wake-on-LAN message. The PC's network card listens for it even when the PC is shut down.
- **Working:** Ubuntu and Claude Code start as soon as Windows boots, before anyone signs in. From then on I message Claude from my phone and it works on my PC.
- **Off:** the PC checks in with the Pi every 5 seconds. If I've pressed **Turn off**, that's when it finds out.
- **Screen:** UltraVNC captures the PC's screen and the Pi passes it to the page, where I can tap, type and zoom.

The Pi's server is one Python file that only uses the standard library.

![The live screen with the phone held sideways](docs/images/screen.png)

## Choices I made

**A Pi I already had.** I didn't want a subscription or a ready-made product. A mini PC running all day could have replaced my desktop for this, but the Pi was free and I get to use my own PC.

**Wake-on-LAN before any wiring.** The other option was wiring the Pi to the PC's power button. Wake-on-LAN only needed me to move the PC from Wi-Fi to a cable, and it woke from a full shutdown on the first test. The code for the power button is there as a backup, but I haven't wired it up.

**Nothing open on my router.** Only devices on my Tailscale account can reach the page, and it still asks for a password. Five wrong guesses locks it for five minutes.

**The PC calls the Pi.** For power and quick controls, the PC asks the Pi what to do, so it doesn't accept any connections. Both sides sign their messages with a shared key. The live screen is the one exception, and Windows Firewall only lets the Pi in.

**One page instead of more apps.** My PC has Windows Home, which can't host Remote Desktop. I nearly went with RustDesk, but that meant another app on my phone and more software on the PC. With UltraVNC and noVNC, the screen is just another button on the page. It needs a better connection than messaging does, so on slow internet I'd stick to messages.

## Things that broke

**The screen was mostly grey.** Only the parts that changed showed up. When the page asked for the full picture, UltraVNC replied with the screen size and dropped the picture. Now the page asks again once it knows the size.

**The volume buttons did nothing.** They relied on a small program in a window on the PC, and it had stopped, most likely because the window got closed. The new one has no window. It keeps a request open to the Pi, which answers when I tap a button, and Windows restarts it if it stops.

## Still to test

- Using it over mobile data
- The live screen with the monitors off
- The live screen at the Windows sign-in screen after a fresh boot

## Set it up yourself

[SETUP.md](SETUP.md) has the steps and what to check if something fails.

| Folder | What's in it |
| --- | --- |
| `pi/` | The web page and the server behind it |
| `windows/` | The scripts that shut down the PC and run the quick controls, plus the installers |
| `ubuntu/` | Starts Claude and tells the Pi if it's running |

There are no passwords or keys in this repo. The installers create them on each device, and `.gitignore` keeps the settings file out.

The screen uses [noVNC](https://github.com/novnc/noVNC) (MPL 2.0) and [UltraVNC](https://uvnc.com) (GPL). The installers download them, so neither is copied here.

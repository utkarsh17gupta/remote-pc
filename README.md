# pc-switch

A web page on a Raspberry Pi that I use to turn my home PC on and off from my phone, and to control it while it's on.

<p>
  <img src="docs/images/off.png" width="32%" alt="The page when the PC is off">
  <img src="docs/images/controls.png" width="32%" alt="The page when the PC is on, with the quick controls open">
  <img src="docs/images/screen-zoomed.png" width="32%" alt="The PC's screen on the phone, zoomed in">
</p>

The desktop in the screenshots is a made-up one, not my real screen.

## Why

My main setup is my PC at home, and I'm traveling or out a lot. Sometimes I'm out when I get unblocked on something and I can't work on it until I get back home, or I don't have my laptop on me and have to rush home to do it. When I went to Egypt my connection was really slow, so it was hard to do any work, and I didn't want to carry my laptop and charger and all that.

I know there are cloud solutions, but I have less control there and I like having my own PC and all my files. The idea with this is that I can log on from my phone wherever I am, even if the PC is off, and get documents and files, start downloads or check things for work. I also don't need to have my desktop on all the time.

Most of what I do on it is message Claude Code, which runs on the PC. My phone only has to send the messages, and everything else uses my internet at home, so it should be a lot faster than working over a bad connection.

## How it works

```mermaid
flowchart LR
    phone["Phone"] <-->|"web page, over Tailscale"| pi["Raspberry Pi"]
    pi -->|"Wake-on-LAN"| pc["PC"]
    pc -->|"asks for commands"| pi
    pc -->|"screen"| pi
```

The Pi is a Zero 2 W that I already had. It stays on all the time and runs a small Python server that only uses the standard library. My phone gets to it through Tailscale, which is a private network between my own devices, so I didn't have to open any ports on my router. The page has its own password on top of that.

To turn the PC on, the Pi sends it a Wake-on-LAN packet. This needs the PC to be on ethernet, so I had to move it off Wi-Fi. When Windows boots, a scheduled task starts Ubuntu (in WSL) and runs my script that starts Claude Code. That happens before anyone signs in to Windows, so I can start messaging Claude without touching the PC.

To turn it off, a PowerShell script on the PC asks the Pi every 5 seconds if it should shut down. I did it in that direction so that the PC doesn't have to listen for commands from the network. The volume, play, lock and close windows buttons work the same way, except that the Pi holds the request open until I press something, because waiting up to 5 seconds for the volume to change would be annoying. The messages between the Pi and the PC are signed with a shared key.

For the live screen, UltraVNC runs on the PC and the Pi passes the picture on to noVNC in the web page. This is the only part where the Pi connects to the PC, and the PC's firewall only accepts that connection from the Pi's address.

![The live screen with the phone sideways](docs/images/screen.png)

## Other options I looked at

I didn't want to pay for a subscription or buy a ready-made product for this. A mini PC that stays on all the time would have worked too, but I already had the Pi and I wanted to use my own PC. If Wake-on-LAN hadn't worked, the plan was to wire the Pi to the PC's power button. The code for that is still in here, but I never wired it up.

For the screen, Remote Desktop would have been the obvious choice, but my PC has Windows Home, which can't host it. I was going to use RustDesk until I realized I'd need another app on my phone for it, and I wanted everything on the one page. VNC isn't great for watching video, but I only need to see what's open and click on things. It also needs a better connection than sending messages does, so I don't expect to use it much on slow internet.

## Problems I ran into

At first the live screen was mostly grey and only showed the parts that had changed. noVNC asks for the whole picture once when it connects, and UltraVNC was answering with the screen size and never sending the picture. The page now asks for it again after it gets the size.

The volume buttons didn't do anything for a while either. The program on the PC that handled them had stopped, probably because its window got closed. I replaced it with one that doesn't have a window, and Windows starts it again if it stops.

## Setup

The steps are in [SETUP.md](SETUP.md). You need a Raspberry Pi, a Windows PC with WSL that's connected by ethernet, and a free Tailscale account.

- `pi/` has the web page and the server
- `windows/` has the scripts that run on the PC and their installers
- `ubuntu/` has the script that keeps Claude running and tells the Pi about it

## Notes

I've only used this at home so far. I still have to test it over mobile data, with the monitors turned off, and with the live screen at the Windows sign-in screen after a fresh boot.

The passwords and keys aren't in this repo. The installers ask for them or create them on each device.

[noVNC](https://github.com/novnc/noVNC) (MPL 2.0) and [UltraVNC](https://uvnc.com) (GPL) are downloaded by the installers and aren't included here.

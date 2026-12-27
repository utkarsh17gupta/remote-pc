# Setup

Do these in order. It takes a Raspberry Pi running Raspberry Pi OS, a Windows PC with WSL Ubuntu, an ethernet cable for the PC and a free [Tailscale](https://tailscale.com) account.

You also need a script at `~/bin/start-remote-control.sh` in Ubuntu that starts whatever you want running after boot. Mine starts Claude Code's Remote Control. It isn't in this repo because it's specific to my machine.

## 1. Pi

The Pi has to be on the same home network as the PC. Wi-Fi is fine, but not a guest network, because those usually can't reach the PC.

Copy the `pi` folder to the Pi. From Ubuntu on your PC, in this folder:

    scp -r pi YOUR_PI_USER@PI_ADDRESS:

Then on the Pi:

    curl -fsSL https://tailscale.com/install.sh | sh
    sudo tailscale up
    cd ~/pi && sudo bash install.sh

It asks you to choose the page's password, then prints the **Pi address** and **Key** for the PC.

Then do these two things, or it'll stop working later:

- In your router, reserve the Pi's address so it never changes.
- In the [Tailscale machine list](https://login.tailscale.com/admin/machines), open the Pi's menu and choose **Disable key expiry**.

## 2. Phone

Install the Tailscale app, sign in with the same account, and open the `https://` address the Pi printed. Add it to your home screen.

## 3. PC: Ubuntu

In Ubuntu, in this folder, without sudo:

    bash ubuntu/install.sh

## 4. PC: Windows

If something already starts Claude when you sign in, take it out of the Startup folder (Win+R, `shell:startup`) so it isn't started twice.

Open PowerShell **as administrator** in the `windows` folder and run:

    powershell -ExecutionPolicy Bypass -File install.ps1

It asks for the Pi address, the key, and your Windows password (not the PIN). If your distro isn't called `Ubuntu`, add `-Distro NAME`.

It changes these Windows settings: Wake-on-LAN on, Fast Startup off, and no automatic sleep while plugged in.

## 5. BIOS

Turn on the option called "Wake on LAN", "Power on by PCI-E", or similar. Turn off "ErP" or "Deep Sleep" if you see it, because it cuts power to the network port. My board has no Wake on LAN option at all, and it worked with ErP off.

## 6. Test at home first

1. The page says **PC is on**, with Ubuntu and Claude running.
2. Press **Turn off**. The PC shuts down.
3. Wait a minute, then press **Turn on**. The PC starts.
4. **Don't sign in to Windows.** Within a few minutes the page should show Ubuntu and Claude as running.
5. Switch your phone to mobile data and do it once more.

## 7. Live screen (optional)

**See the screen** on the page shows the PC's display and lets you tap, type and control sound. It should work at the Windows sign-in screen too, but I haven't tested that after a fresh boot.

UltraVNC on the PC captures the screen. The Pi relays it to noVNC, which runs inside the page. The relay needs your page login, and the PC's firewall accepts only the Pi.

1. Update the Pi. From Ubuntu on the PC, in this folder: `scp -r pi YOUR_PI_USER@PI_ADDRESS:`. Then on the Pi: `cd ~/pi && sudo bash install.sh`. It keeps your password and key.
2. On the PC, open PowerShell **as administrator** in the `windows` folder and run:

       powershell -ExecutionPolicy Bypass -File install-screen.ps1

With two monitors in use, a button switches between them. Pinch to zoom, tap to click, hold to right-click.

I haven't tried it with the monitors off yet. If the picture is black, an HDMI dummy plug in the graphics card should fix it.

If the Pi's address changes, run `install-screen.ps1` again, because the firewall rule names that address.

## 8. Quick controls (optional)

Buttons on the page for volume, mute, play/pause, locking the PC and closing every window, without opening the screen.

A small helper runs on the PC while you are signed in. It asks the Pi for the next button press, and the Pi answers the moment there is one, so the PC needs no open port. Closing windows works like pressing each X, so apps can still ask about unsaved work.

On the PC, open PowerShell **as administrator** in the `windows` folder and run:

    powershell -ExecutionPolicy Bypass -File install-quick.ps1

## If something fails

**The PC doesn't wake.** Check that the ethernet port's light stays on while the PC is off. If it goes dark, look at the BIOS again. If it still won't wake from a full shutdown, use hibernate, which Windows officially supports waking from:

- On the PC, as administrator: `powercfg /hibernate on`
- On the Pi: `sudo nano /etc/pcswitch/config.json`, set `"off_mode": "hibernate"`, then `sudo systemctl restart pcswitch`

**It wakes, but Ubuntu stays on "Not yet" until you sign in.** Some Windows setups refuse to start WSL before sign-in. Microsoft's free [Autologon](https://learn.microsoft.com/en-us/sysinternals/downloads/autologon) fixes that, but then anyone who can press the power button gets into your PC.

**Ubuntu is running but Claude isn't.** Look at `~/.local/state/pcswitch/start-remote-control.log` in Ubuntu.

**The Pi page doesn't load.** On the Pi: `systemctl status pcswitch` and `tailscale serve status`.

## Fallback: wire the Pi to the power button

I haven't wired this up, because Wake-on-LAN worked. The code for it is there if your PC won't wake over the network. You need a PC817 optocoupler, a 330 ohm resistor and jumper wires. Unplug the PC first.

- Pi GPIO17 (pin 11) to the resistor, then to the optocoupler's pin 1 (anode). Pi ground (pin 9) to pin 2 (cathode).
- Optocoupler pin 4 (collector) to the motherboard's PWR_SW +, and pin 3 (emitter) to PWR_SW -. The case button can stay connected in parallel.
- On the Pi: `sudo apt install python3-gpiozero`, set `"power_method": "gpio"` in the config, and restart pcswitch.

With this option, don't press **Turn on** if the PC is on but the page says it's off. It is a real button press, so it could shut the PC down.

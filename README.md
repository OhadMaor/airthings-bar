# Airthings Bar

**Your indoor air quality in real time, right in your Mac’s menu bar.**

I built Airthings Bar because I spend much of my day working on my Mac. I wanted to know when the air quality in my room changed without constantly opening the Airthings iOS app. With desktop alerts, I can act as soon as new readings show a problem.

## Screenshots

<p>
  <img src="screenshots/dashboard.png" alt="Menu bar air quality dashboard" width="300" valign="top">
  <img src="screenshots/settings.png" alt="Alert thresholds and delivery settings" width="370" valign="top">
</p>

*Development screenshots, edited to remove unrelated menu bar items and private device information.*

## Features

- Live menu bar status and a dashboard for radon (24-hour and long-term), CO₂, VOC, humidity, temperature and air pressure.
- Direct Bluetooth Low Energy connection to your monitor. No Airthings account or cloud API credentials required.
- Automatic readings every five minutes, plus manual refresh. Most Wave Plus sensors update on a five-minute cycle.
- Custom upper and lower thresholds for each sensor. Alerts trigger when a reading enters a new fair or poor range, with optional macOS notifications, sounds and a pulsing menu bar icon.
- Last alert details, adjustable sound volume and optional launch at login.

## Compatibility

- macOS 13 Ventura or later, with Bluetooth enabled.
- **Airthings Wave Plus (model 2930)** is the device this app was developed and tested with. Other Airthings models have not been tested and may require different Bluetooth protocols.

See [Airthings' Wave Plus Bluetooth documentation](https://www.airthings.com/resources/wave-plus-raspberry-pi) for details on sensor update frequency.

## Download

**[Download Airthings Bar for macOS](https://github.com/OhadMaor/airthings-bar/releases/latest)** (Apple Silicon and Intel).

Open the DMG and drag Airthings Bar into Applications. Launch the app and grant Bluetooth and notification permissions. The app is ad-hoc signed, so macOS may require you to approve it under System Settings → Privacy & Security. [Apple’s guidance](https://support.apple.com/en-us/102445) explains how to open an app from an unidentified developer if you trust its source.

## Build and run

Install Xcode or the Xcode Command Line Tools, then run from the repository root:

```sh
./build.sh
open "build/Airthings Bar.app"
```

Run `./package.sh` to create a versioned DMG. Move the app to Applications if you want it available at login. Allow Bluetooth and notifications when prompted, and keep your Wave Plus within Bluetooth range. Click **Air** in the menu bar to view readings and the gear button to configure settings. The app automatically detects a nearby Wave Plus, or you can enter its serial number in Settings.

## License

MIT. Airthings Bar is an independent, unofficial project. Airthings is a trademark of its respective owner.

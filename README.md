# TellyBar

TellyBar is a native macOS menu bar remote for LG webOS TVs. Use it to switch inputs, control playback and volume, type into your TV, and open streaming apps from your Mac.

| Remote | Connection |
| --- | --- |
| <img src="images/remote.jpg" alt="Remote tab with navigation, playback, volume, and six streaming shortcuts" width="330"> | <img src="images/connection.jpg" alt="Connection tab with sample TV addresses and the Developer Mode key setup" width="330"> |
| **App Order** | **Shortcuts** |
| <img src="images/app-order.jpg" alt="App Order tab with the visible TV apps and Move Up, Move Down, and Refresh buttons" width="330"> | <img src="images/shortcuts.jpg" alt="Shortcuts tab listing TV navigation, volume, playback, channels, and typing keys" width="330"> |

The Connection screenshot uses example network addresses.

## Install and connect

TellyBar requires **macOS 15 or later** and runs on Apple silicon and Intel Macs. Download the DMG from [GitHub Releases](https://github.com/TheHobbyNest/TellyBar/releases/latest), open it, and drag **TellyBar** into **Applications**. Launch it and click the TV icon in your Mac’s menu bar to open the remote. You can also [build the app or DMG from source](#build-from-source).

1. Turn on the TV and connect your Mac and TV to the same local network. Allow **Local Network** access if macOS asks.
2. On the TV, open the settings for its active Wi-Fi or Ethernet connection and find its IPv4 address. The menu path varies by model. [LG network settings guide](https://www.lg.com/us/support/help-library/if-you-experience-network-issues-on-your-lg-tv-CT10000018-20155484795878)
3. In TellyBar, select **Connection**. Enter the TV’s IP address and a name for the remote. The **MAC address** field is optional and is used for waking the TV.
4. Click **Pair / Connect**, then approve the pairing request on the TV. When **Remote** shows **Connected**, you can start using the controls.

TellyBar saves your pairing locally and reconnects when the TV is available. If pairing fails, make sure the TV is awake, recheck its IP address, and verify that TellyBar is enabled in **System Settings → Privacy & Security → Local Network**. For a manual retry, use **Remote → … → Reconnect** when disconnected.

### Wake the TV

Enter the MAC address for the TV connection you actually use. Wi-Fi and Ethernet have separate MAC addresses. On supported models, turn on **TV On With Mobile → Turn On via Wi-Fi** for wireless wake. Once configured, the power button wakes the TV from standby or turns it off when connected. [Find your TV’s MAC address](https://www.lg.com/us/support/help-library/how-to-find-the-mac-address-on-your-lg-tv-CT10000018-20155444682287) · [LG’s TV On With Mobile instructions](https://www.lg.com/us/support/help-library/how-to-set-up-the-lg-thinq-app-on-your-lg-smart-tv--20152745625356)

## Features

- **Remote controls.** Navigate with the directional pad and OK, use Back and Home, mute or adjust volume, and switch HDMI or other inputs from **Inputs**. The panel shows the current TV app, volume, and playback state when the TV reports them.
- **Quick apps.** The first six visible apps in **App Order** appear as launch buttons. The default favorites are YouTube, Netflix, Prime Video, Disney+, Hulu, and Apple TV when available. Select an app and use **Move Up** or **Move Down** to reorder it. Use **Refresh** after installing or hiding apps on your TV. This order applies to TellyBar’s buttons.
- **Open a media link.** Copy a supported link and click the matching quick app. TellyBar supports YouTube videos, Netflix titles, Prime Video titles, Disney+ play and browse links, Hulu media links, and Apple TV movies, shows, and episodes. The TV app decides whether to play immediately or show the title page. TellyBar opens the app normally if the link can’t be handed off.
- **Type into the TV.** Open a text field on the TV, then type or paste from the Mac with **Remote** open. If the TV app doesn’t report its text field, use the keyboard button or **⌘T** to enter text in TellyBar and click **Send**. With typing mode off, **⌘V** can also open a copied YouTube video directly.
- **Keyboard shortcuts.** Open **Shortcuts** for the full list. Use the arrow keys to navigate, Return for OK, Esc or Backspace to go back, Space to play or pause, H for Home, M to mute, and + or − for volume. Comma and period rewind or fast-forward. Page Up, Page Down, and the number keys control channels.

## Optional Developer Mode

Normal remote control works on stock webOS through the TV’s pairing prompt. Use this section if you want TellyBar to download and verify the TV’s Developer Mode key.

1. On the TV, install **Developer Mode** from LG Apps and sign in with your LG Developer account.
2. Turn on **Dev Mode Status**. After the TV restarts, reopen the Developer Mode app, turn on **Key Server**, and find the case-sensitive passphrase shown on the TV.
3. In TellyBar, open **Connection → Developer Mode**, enter that passphrase, then click **Get developer key**. A successful download shows **Developer key saved.**

See [LG’s official Developer Mode app guide](https://webostv.developer.lge.com/develop/getting-started/developer-mode-app) for setup screenshots and instructions for extending the Developer Mode session.

## Build from source

Open `TellyBar.xcodeproj` in Xcode and run the **TellyBar** scheme. To build from the terminal and run the tests:

```sh
xcodebuild -project TellyBar.xcodeproj -scheme TellyBar -configuration Debug -derivedDataPath .build/xcode build
open .build/xcode/Build/Products/Debug/TellyBar.app
swift test --scratch-path .build/swiftpm
```

To create a universal drag-to-Applications DMG in `release/`:

```sh
swift scripts/build-dmg.swift
```

The default build uses an ad-hoc signature and produces a `-local.dmg` for local testing. For public distribution, set `DEVELOPER_ID_IDENTITY` to a Developer ID Application identity from your Keychain and set `NOTARY_PROFILE` to a profile created with `xcrun notarytool store-credentials`. Run the same command to sign, notarize, and staple the DMG. [Apple’s distribution instructions](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)

## Support TellyBar

If TellyBar makes your day a little easier, a coffee helps me maintain it and build more open-source tools. ❤️ [Support my work on Ko-fi](https://ko-fi.com/hobbynest)

## License

TellyBar is licensed under the [Apache License, Version 2.0](LICENSE). Earlier attributions are in [NOTICE](NOTICE).

Find [The Hobby Nest](https://www.thehobbynest.com/) in the app’s About tab.

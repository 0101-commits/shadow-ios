# Shadow (personal fork of Moonlight iOS)

This is a personal fork of Moonlight for iOS. It is not affiliated with the Moonlight project. It installs next to the official app (bundle id `com.shadow.remote`, display name "Shadow") and talks to the "Shadow Host" helper (port 47880) that runs next to the streaming host on the PC, reached over Tailscale at the address you added in the app.

What changed:
- Pairing: when Moonlight shows its pairing PIN, Shadow also sends the PIN to the helper, which enters it on the host. The PIN is only sent when the PC is reached over Tailscale (checked as: a VPN connection with an address in the Tailscale range). When the app finds the PC on the home network, it normally uses the home address first, also for a PC that was added with its Tailscale name, and then does not send the PIN. The PIN is still shown, so it can be typed by hand then, or if the helper is not there.
- Prepare: tapping a host asks the helper to start the streaming host service if it is stopped. If the host was offline, Shadow waits for the helper, checks the host again and continues; without a helper you get Moonlight's usual offline menu.
- Builds: `.github/workflows/shadow-ipa.yml` builds an unsigned `Shadow.ipa` (and a SideStore source) for signing with your own Apple ID.

The code for these changes is in `Limelight/Network/ShadowHelper.*` with small hooks in `MainFrameViewController.m`. License stays GPL-3.0 as upstream.

---

# Moonlight iOS/tvOS

[![CI](https://github.com/moonlight-stream/moonlight-ios/actions/workflows/ci.yml/badge.svg)](https://github.com/moonlight-stream/moonlight-ios/actions/workflows/ci.yml)

[Moonlight for iOS/tvOS](https://moonlight-stream.org) is an open source client for [Sunshine](https://github.com/LizardByte/Sunshine) and NVIDIA GameStream. Moonlight for iOS/tvOS allows you to stream your full collection of games and apps from your powerful desktop computer to your iOS device or Apple TV.

Moonlight also has a [PC client](https://github.com/moonlight-stream/moonlight-qt) and [Android client](https://github.com/moonlight-stream/moonlight-android).

Check out [the Moonlight wiki](https://github.com/moonlight-stream/moonlight-docs/wiki) for more detailed project information, setup guide, or troubleshooting steps.

[![Moonlight for iOS and tvOS](https://moonlight-stream.org/images/App_Store_Badge_135x40.svg)](https://apps.apple.com/us/app/moonlight-game-streaming/id1000551566)

## Building
* Install Xcode from the [App Store page](https://apps.apple.com/us/app/xcode/id497799835)
* Run `git clone --recursive https://github.com/moonlight-stream/moonlight-ios.git`
  *  If you've already clone the repo without `--recursive`, run `git submodule update --init --recursive`
* Open Moonlight.xcodeproj in Xcode
* To run on a real device, you will need to locally modify the signing options:
    * Click on "Moonlight" at the top of the left sidebar
    * Click on the "Signing & Capabilities" tab
    * Under "Targets", select "Moonlight" (for iOS/iPadOS) or "Moonlight TV" (for tvOS)
    * In the "Team" dropdown, select your name. If your name doesn't appear, you may need to sign into Xcode with your Apple account.
    * Change the "Bundle Identifier" to something different. You can add your name or some random letters to make it unique.
    * Now you can select your Apple device in the top bar as a target and click the Play button to run.

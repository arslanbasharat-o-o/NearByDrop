<h1 align="center">Nearby Drop</h1>

<div align="center">
  <img src="docs/assets/icon.png" alt="Nearby Drop app icon" width="88" />
  <p><strong>Quick Share and Android file transfer for Mac.</strong><br />Send over your local network, pair with a QR code, or browse your phone over USB.</p>
  <p>
    <a href="https://github.com/arslanbasharat-o-o/NearByDrop/releases/latest"><strong>Download for Mac</strong></a> ·
    <a href="https://arslanbasharat-o-o.github.io/NearByDrop/">Website & setup</a> ·
    <a href="https://github.com/arslanbasharat-o-o/NearByDrop/releases/tag/v2.7.0">2.7 release notes</a> ·
    <a href="https://github.com/arslanbasharat-o-o/NearByDrop/issues">Get help</a>
  </p>
  <p>
    <img alt="macOS 14 or newer" src="https://img.shields.io/badge/macOS-14%2B-black" />
    <img alt="Apple silicon and Intel" src="https://img.shields.io/badge/Mac-Apple%20silicon%20%2B%20Intel-blue" />
    <img alt="Free download, proprietary license" src="https://img.shields.io/badge/free%20download-proprietary-red" />
  </p>
</div>

Nearby Drop is an independent macOS menu bar app by Arslan Basharat. It works with compatible Android and Windows Quick Share clients and includes an Android USB MTP browser. It is separate from [NearDrop by grishka](https://github.com/grishka/NearDrop) and is not affiliated with Google or Apple.

## Find us on

[![Download on Uptodown](https://img.shields.io/badge/Uptodown-Download%20for%20Mac-00AEEF?style=flat-square)](https://nearby-drop.en.uptodown.com/mac)
[![Listed on Product Hunt](https://img.shields.io/badge/Listed%20on-Product%20Hunt-DA552F?style=flat-square)](https://www.producthunt.com/products/nearby-drop)
[![Listed on MacGrove](https://img.shields.io/badge/Listed%20on-MacGrove-39755A?style=flat-square)](https://macgrove.app/apps/nearby-drop)
[![Listed on MenuBarApps](https://img.shields.io/badge/Listed%20on-MenuBarApps-555555?style=flat-square)](https://www.macosmenubar.com/nearby-drop)
[![Listed on Awesome Mac](https://img.shields.io/badge/Listed%20on-Awesome%20Mac-FC60A8?style=flat-square)](https://github.com/jaywcjlove/awesome-mac#file-sharing)

Thanks to these communities for helping people discover Nearby Drop.

## Install

1. Download the [latest release](https://github.com/arslanbasharat-o-o/NearByDrop/releases/latest) and open its DMG.
2. Drag **Nearby Drop** to **Applications**, then open it.
3. Complete setup and choose **Send**, **Receive**, or **USB** from the menu bar icon.

Requires **macOS 14 or newer**, on Apple silicon or Intel. The current release is **2.7.0 (29)**. Downloads include a universal app and SHA-256 checksums.

The app is ad hoc signed and is **not Developer ID notarized**. If macOS blocks it, open it once and review **System Settings → Privacy & Security**. Keep Gatekeeper enabled.

## Choose your transfer

| What you want to do | Where to start |
| --- | --- |
| Android → Mac | Leave Nearby Drop on **Receive**, share files with Quick Share on Android, choose this Mac, then approve the incoming transfer. |
| Mac → Android | Drop files onto the menu bar icon, or choose them in **Send**. Select a receiver and accept on the phone. |
| Pair with a QR code | Use the QR controls for the supported direction. Pairing still needs a reachable network and incoming approval. |
| Browse Android storage | Connect a data cable, unlock the phone, choose **File transfer**, then open **USB**. |
| Share from Finder | Use the Finder Share Extension, or drag the selection onto the menu bar icon. |
| Use Windows Quick Share | Follow the [Mac and Windows guide](https://arslanbasharat-o-o.github.io/NearByDrop/blog/quick-share-mac-windows.html). Testing covers one Windows PC; compatibility varies. |

Wireless devices must be reachable on the local network. Guest-network isolation, firewalls, permissions and client differences can affect discovery. [Setup, FAQs and troubleshooting](https://arslanbasharat-o-o.github.io/NearByDrop/#faq) explain the next steps.

## Previous update: 2.6

- **Drop and choose.** Menu bar file drops prepare your selection before you choose a receiver.
- **A roomier Connection Doctor.** Resize its window; details scroll while QR, USB and Done stay visible.
- **A way to back out.** Cancel screenshot preparation or update checks/downloads. Clearing history asks for confirmation.
- **Updates that wait for your work.** Automatic checks and downloads stay on. Scheduled restarts wait for transfers, staged files and sharing drafts. Explicit **Update & Restart** still waits for active transfers.
- **Three more themes.** Forest Trail, Lavender Sky and Ember Glow join the original three custom appearances.

[Full release notes and verification](docs/releases/2.6.0.md) · [Explore the website](https://arslanbasharat-o-o.github.io/NearByDrop/#new-in-26)

## New in 2.7: sharing workspace

Open **Workspace** from the menu bar footer for transfer jobs, projects, recipes, USB imports and announcements. The UI now uses consistent native Mac controls while preserving your selected theme.

- **Transfer queue:** choose files and a receiver for each job, then explicitly run the queue. Sends run one at a time; failure or cancellation pauses it. Jobs are held for the current app session and are not replayed after relaunch.
- **Guided recovery:** Connection Doctor explains changed files, lost file access, missing receivers and approval waits, with a redacted support snapshot.
- **Project Drop:** create a local project folder and begin a session to direct incoming files and USB imports there. End the session to restore your saved destination. Receipts stay on your Mac.
- **Recipes:** prepare a photo PDF, smaller JPEG copies, or copies without source location metadata. Preview the outputs before choosing a receiver; originals remain untouched.
- **USB media import:** browse to a phone folder such as DCIM/Camera, review selected photos/videos, then read and verify each copy. Completed-file receipts prevent duplicates only when both source and destination contents match. Import covers the current folder, not a recursive phone backup.
- **Announcements:** a verified inbox and separate opt-in macOS alerts, with a maintainer draft/preview/schedule/publish/withdraw panel. The publisher requires deployment before production messages can appear. Checks run while the app is open; this is not push delivery while closed.
- **Shortcuts:** “Prepare Files in Nearby Drop” stages copies for normal review and receiver selection; “Open Nearby Drop USB” opens the USB workspace.

[2.7 release notes and verification](docs/releases/2.7.0.md) · [Website changelog](https://arslanbasharat-o-o.github.io/NearByDrop/changelog.html)

## Six custom themes. Your Mac, your choice.

<table>
  <tr>
    <td width="33%" align="center"><strong>Forest Trail</strong><br />Deep green &amp; soft moss<br /><img src="docs/assets/screenshots/forest-trail.jpg" alt="Nearby Drop in the Forest Trail theme" width="250" /></td>
    <td width="33%" align="center"><strong>Lavender Sky</strong><br />Pale lilac &amp; violet<br /><img src="docs/assets/screenshots/lavender-sky.jpg" alt="Nearby Drop in the Lavender Sky theme" width="250" /></td>
    <td width="33%" align="center"><strong>Ember Glow</strong><br />Warm charcoal &amp; amber<br /><img src="docs/assets/screenshots/ember-glow.jpg" alt="Nearby Drop in the Ember Glow theme" width="250" /></td>
  </tr>
  <tr>
    <td align="center"><strong>Vice Nights</strong><br />Sunset pink &amp; ocean cyan<br /><img src="docs/assets/screenshots/vice-nights.jpg" alt="Vice Nights theme with sunset and palm artwork" width="250" /></td>
    <td align="center"><strong>Coastal Sunrise</strong><br />Warm cream &amp; tropical teal<br /><img src="docs/assets/screenshots/coastal-sunrise.jpg" alt="Coastal Sunrise light theme with teal controls" width="250" /></td>
    <td align="center"><strong>Midnight Route</strong><br />Deep navy &amp; clear cyan<br /><img src="docs/assets/screenshots/midnight-route.jpg" alt="Midnight Route dark theme with cyan controls" width="250" /></td>
  </tr>
</table>

System, Light and Dark remain available. Previews use sample files and device names; theme screenshots show version 2.7.

## Details and limits

- Text and links arrive as UTF-8 `.txt` files. Native Quick Share text/link payload interoperability is not claimed.
- Screenshots need an explicit action, macOS permission and a preview before sharing.
- Favorite receivers are local name/type hints. They do not authenticate a device or bypass incoming approval.
- Wireless selections are limited to **128 files per transfer**; large-batch execution is disabled.
- Every incoming transfer requires approval, including QR-paired transfers.
- Physical testing covers specific devices and networks. Read the [device verification record](https://arslanbasharat-o-o.github.io/NearByDrop/device-verification.html) for the tested scope and release-build limitations.

## Privacy

Wireless transfers connect directly over the local network; Nearby Drop does not relay files through its own cloud service. USB MTP uses the cable. Transfer history stays on your Mac and can be cleared without deleting your files.

See the [privacy policy](https://arslanbasharat-o-o.github.io/NearByDrop/legal/privacy.html) for fields, retention and update checks.

## Help and project resources

[Setup guide](https://arslanbasharat-o-o.github.io/NearByDrop/blog/how-to-transfer-files-mac-android.html) · [Connection FAQs](https://arslanbasharat-o-o.github.io/NearByDrop/#faq) · [Report a bug](https://github.com/arslanbasharat-o-o/NearByDrop/issues) · [Security policy](SECURITY.md)

For a bug report, include the app and macOS versions, Mac type, phone model, connection method and what happened. Never post personal files, credentials or active pairing codes. Report vulnerabilities through the [security policy](SECURITY.md).

[Contributing](CONTRIBUTING.md) · [Protocol notes](PROTOCOL.md) · [Changelog](CHANGELOG.md) · [License](LICENSE) · [Third-party notices](Vendor/USB/README.md)

Nearby Drop is proprietary software, free to download. Quick Share is a Google trademark.

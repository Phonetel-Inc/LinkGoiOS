# Link*Go* Voice for iOS

**Version 1.0** · Build 4

Link*Go* Voice is a SIP calling app for iPhone and iPad. It connects a business extension to a PBX and uses CallKit and PushKit for managed incoming calls.

Copyright © 2026 Phonetel, Inc. and contributors. The combined iOS application is free software under the GNU Affero General Public License, version 3. You may use, study, modify and redistribute it under those terms. It is supplied without warranty to the extent permitted by law. See `COPYING`. Keep all notices and identify your changes and their dates when distributing modified versions. Separate components retain their respective licensing terms.

## Source downloads

[Download the source for version 1.0, build 4](https://github.com/Phonetel-Inc/LinkGoiOS/releases/tag/v1.0-4). The release includes the iOS project, native Linphone SDK sources, pinned submodule revisions, license notices and SHA-256 checksums. Download the five named release assets together. GitHub’s automatic source snapshots omit the separate native SDK archive.

To verify the downloads on macOS, open Terminal in the download folder and run `shasum -a 256 -c SHA256SUMS`. The four entries should each report `OK`.

See the [client license](COPYING) and [component notices](THIRD-PARTY-NOTICES.txt). The notice file includes acknowledgments for WebRTC and other SDK dependencies.

## Build the iOS app

1. Use macOS with Xcode 27.3 or a compatible version that understands the `project.xcproj` format, an iOS SDK, Git and Python 3. The minimum deployment target is iOS 17.0.
2. In this directory, run `python3 configure_vendor.py` if you want to choose a local passcode for advanced settings. This securely prompts twice and generates `LinkGo Voice/VendorAccess.plist`. It contains a local verifier. Without this optional file the advanced settings stay locked. Choose your own code. Keep the generated file private. Vendor Mode is a local UI preference and grants no server permissions.
3. Open `LinkGo Voice.xcodeproj`, select the `LinkGo Voice` scheme and resolve Swift packages with the supplied `Package.resolved`. Xcode downloads the pinned Linphone SDK binary artifacts. To compile for the simulator without signing, use the command below. To install a modified build on an iPhone or iPad, select your Apple team, choose an available app identifier and provision the capabilities in Xcode. Sign with your own identity.
4. For local logic checks, run `zsh check-swift.zsh`. They cover both Release and Debug, including environment selection. A simulator can exercise the interface. Real calls require a provisioned SIP account. Managed incoming calls require a matching gateway configuration, APNs topic, provider credentials, device, signing profile and entitlement. Debug uses sandbox and App Store distribution uses production.

```sh
xcodebuild -project 'LinkGo Voice.xcodeproj' -scheme 'LinkGo Voice' \
  -destination 'generic/platform=iOS Simulator' -configuration Release \
  -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO build
```

## Linphone and other components

This project incorporates the unmodified Linphone SDK 5.5.49 from Belledonne Communications SARL and contributors. The Swift package source, dependency checksums and build feature summary are in `Upstream/linphone-sdk-swift-ios`. Its Git revision is `9073ec5e5c433a8f425785d93ee43a093bb8047e`. See `LinkGo Voice/LinphoneNotices.txt` and the original licenses in the SDK source.

Keep the following downloads alongside this project.

- `Linphone-SDK-5.5.49-source.tar.gz` contains the native SDK release and pinned submodules, with their build files, license notices and upstream test fixtures. Native revision `2e0df66a7805a1ccb7f4e27dcc6c36de215069b1`.
- `Linphone-5.5.49-submodules.txt` records each dependency revision.
- `SHA256SUMS` lists file checksums. Run `shasum -a 256 -c SHA256SUMS` in the download directory.

To build the native library yourself, extract the archive and follow the iOS section of `linphone-sdk/README.md`, including its prerequisites and iOS CMake preset. The Swift package README lists enabled features. The equivalent source checkout is shown below.

```sh
git clone --branch 5.5.49 --recursive https://gitlab.linphone.org/BC/public/linphone-sdk.git
cd linphone-sdk
git rev-parse HEAD
cmake --preset=ios-sdk -G Xcode -B build-ios -DLINPHONESDK_IOS_PLATFORM=Iphone -DLINPHONESDK_IOS_ARCHS=arm64
cmake --build build-ios --config Release
```

The project uses Apple's SDKs and system libraries. Personal credentials, Apple signing material and access to third-party phone systems are separate from the software. Set up your own account and service for a fork. Direct SIP is also available in account setup.

## Release 1.0 build 4 • December 29, 2026

Phonetel, Inc. updated the in-app source link to open the release for the installed build, bundled additional third-party notices and clarified the difference between the software license and service eligibility. Optional support captures use numbered audio files and omit the account label from the summary. This release also updates the Link*Go* wordmark and managed sign-in guidance. The previous source package remains available under [build 3](https://github.com/Phonetel-Inc/LinkGoiOS/releases/tag/v1.0-3).

The deployment-specific sandbox pairing identifier in the source template has been replaced with a fictional value for privacy. If migrating your own historical debug-only pairing, set ManagedPairing.pilotID in `LinkGo Voice/Models/SipModels.swift` to the public SIP ID for your own deployment. This identity is unused by production pairing. No live passwords or private signing materials are required to build from source.

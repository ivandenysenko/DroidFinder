# Third-party notices

The DroidFinder app (the DMG on the Releases page) contains code from these libraries, linked statically:

| Library | Version | License | Source |
|---|---|---|---|
| libmtp | 1.1.23 | GNU LGPL 2.1 or later | https://github.com/libmtp/libmtp |
| libusb | 1.0.30 | GNU LGPL 2.1 or later | https://github.com/libusb/libusb |

Under the LGPL you may modify these libraries and use your modified versions with DroidFinder:
the complete source of DroidFinder is in this repository, so you can rebuild the app against your own
build of the libraries (see docs/DEVELOPMENT.md). The LGPL 2.1 text: https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html

The app icon contains the Android robot, which is reproduced or modified from work created and shared
by Google and used according to terms described in the Creative Commons 3.0 Attribution License
(https://creativecommons.org/licenses/by/3.0/).

adb (Android platform tools) is not included; DroidFinder uses the copy installed on the user's Mac, if any.

# Tested Macs

MacFan is built to run on every Mac with macOS 14 or later, Apple Silicon and Intel. This
page lists the Macs someone has actually checked. Each Mac family names its sensors and
fan keys a little differently, so a confirmed report is worth more than a guess.

| Mac | Identifier | macOS | MacFan | Temperatures | Fan control | Source |
|---|---|---|---|---|---|---|
| MacBook Pro, M1 Pro | MacBookPro18,3 | 27.2 | 0.4.0 | ✅ | ✅ | maintainer |
| MacBook Pro, M5 Pro | Mac17,9 | – | 0.3.2 | ✅ | ✅ after 0.3.2 | [#11](https://github.com/alvinmr/macfan/pull/11) |

✅ works · ⚠️ works with gaps (see the linked issue) · ❌ doesn't work · – not reported

Not yet reported: every Intel Mac, M1, M2, M3 and M4 in all variants, and Mac desktops
(mini, Studio, Pro, iMac). Fanless Macs (MacBook Air on Apple Silicon) have no fan control
by design; temperature reports for them are still welcome.

## Add your Mac

1. Use MacFan for a while, ideally with something heavy running so the fans spin up.
2. In MacFan, choose **Help → Export Diagnostics…**. The file has no serial number, user
   name or list of apps.
3. Open a [“How MacFan runs on my Mac” report](https://github.com/alvinmr/macfan/issues/new?template=mac_report.yml)
   and attach the file.

The identifier comes from the diagnostics file (`Model:`), so you don't need to look it up.
A sensor with a generic name like "Sensor TC2X" is not a failure: the
[sensor guide](ADDING_SENSORS.md) shows how to name it.

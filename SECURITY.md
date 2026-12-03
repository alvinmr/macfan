# Security

MacFan installs a privileged helper that runs as root so it can set fan speeds. That
makes security reports especially welcome, and worth sending privately.

## Reporting a vulnerability

Please **don't open a public issue**. Instead, use
[Report a vulnerability](https://github.com/alvinmr/macfan/security/advisories/new)
on GitHub. Only the maintainer sees it.

Include what you found, the steps or code to reproduce it, and the MacFan and macOS
versions. You'll get a reply within a week. Once a fix is released, the advisory is
published with credit to you, unless you'd rather stay anonymous.

## Supported versions

Only the latest release gets security fixes. MacFan updates itself, so most people are on
it within a day or two of a release.

## What's worth reporting

Most of all, anything that lets another program use the helper:

- talking to the helper without being the signed MacFan app
- making the helper do more than its three commands: report its version, set a fan
  target, and hand the fans back to macOS
- setting a fan below the firmware's minimum, or keeping the fans away from macOS after
  MacFan quits, crashes or goes silent for 20 seconds

Also welcome: the update process accepting an update that isn't signed with MacFan's key,
and the diagnostics report (Help → Export Diagnostics…) including something personal.

The helper's code is in [`Sources/MacFanHelper`](Sources/MacFanHelper), under 200 lines.
How it's installed and trusted is in [docs/BUILDING.md](docs/BUILDING.md#the-privileged-helper).

## Known limitation

MacFan isn't notarized by Apple yet, and release builds are ad-hoc signed. The helper can
then only check that a client calls itself `io.github.alvinmr.MacFan`, not who signed it.
A program already running on your Mac as you could pretend to be MacFan and ask for a
fan speed within the firmware's limits. It can't do anything else through the helper.
Signing releases with a Developer ID would close this.

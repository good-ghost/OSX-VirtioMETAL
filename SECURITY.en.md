# Security policy

English | [한국어](SECURITY.md)

OSX-VirtioMETAL (VirtioVGA) includes a macOS kernel extension (kext) and a Metal bundle that is loaded into almost every GUI process. A defect can affect the whole system, so please report security problems as described below rather than in public issues.

## Supported versions

| Version | Security fixes |
| ------- | -------------- |
| 0.16.x | Yes |
| 0.15.x and earlier | No (please update to the latest version) |

From 0.14.0 the supported macOS builds are `22H730` (13.7.8), `23J631` (14.8.9), `24H241` (15.8.3) and `25G342` (26.7.3), and from 0.16.0 also `24H326` (15.8.4) and `25G429` (26.7.4), all x86_64. WindowServer compositing (experimental) can be turned on only on `24H241` through 0.14.0, on `22H730`, `23J631` and `24H241` from 0.15.0, and also on `24H326` from 0.16.0.

## How to report

- Use GitHub **private vulnerability reporting**: the repository's **Security** tab > **Report a vulnerability**.
- Please do not put vulnerability details in public issues, pull requests or discussions.
- It helps to include:
  - The affected component (kext, Metal bundle, settings pane, scripts, etc.) and version
  - The macOS build, QEMU and virglrenderer versions, and relevant boot-args (`vvideo_*` etc.)
  - Steps to reproduce and, if possible, panic or crash reports
  - The impact (privilege escalation, kernel memory corruption, denial of service, etc.)

## Handling

- This is a testing-stage project run by an individual, so response and fix times cannot be promised. Reports are answered as soon as they are reviewed, and fixes are noted in the release record.
- Please do not disclose details until a fix is published. Whether the reporter is credited follows the reporter's wishes.

## Scope

In scope:

- Code in this repository: `kext/`, `kext-helper/`, `bundle/`, `converter/`, `mesa/`, `prefpane/`, `packaging/`, `scripts/`, `tools/`
- Examples: missing input validation in the kext user clients, a Metal device being created in a process that is not allowed, privilege handling defects in the settings pane or scripts

Out of scope:

- Defects in macOS, QEMU, virglrenderer, Mesa, LLVM or OpenCore themselves (please report them to those projects)
- Security settings lowered by design: SIP 0x203, needed to install the Metal bundle, and AMFI, which is turned off when WindowServer compositing (experimental) is on. These are known risks described in "Before you use it" in the [README](README.en.md) and in [docs/METAL.en.md](docs/METAL.en.md) §8
- Problems from installing on environments other than test VMs (Macs in real use, the original VM)

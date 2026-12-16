# Release provenance

## Portraits and interface

The eight PNG portraits are original symbolic drawings. Their contours,
wheel marks, perforations and colors are defined in the drawing program. It
renders from geometry alone and reads no images. The source and its output
ship under the project's [MIT license](LICENSE). [Drawing source](tools/draw-portraits.py)

The panel and bar use Noctalia's native controls, palette and glyphs. The
installed rivalcfg profile supplies the compatible model and setting names.
Related models share drawings. The project is an unofficial compatibility tool.

Version 1.6.0 included a tool for extracting images from a user's GG install.
Version 1.6.1 removes the tool, its asset map and the runtime image-cache lookup.

## Mouse controls

The plugin imports the user's installed rivalcfg package. The upstream
experimental profile identifies the Gen 2 USB devices and provides Linux
handlers for settings including lighting. Public hardware reports also document
battery replies. [Upstream profile at the tested revision](https://github.com/flozz/rivalcfg/tree/77200c925cbaab04ebc53e0551535b3b8d9aa71b/rivalcfg/devices)
and [community battery captures](https://github.com/flozz/rivalcfg/issues/276).

Earlier development consulted the GG Engine device specifications to identify
report numbers, byte positions and timings. The Python bridge implements the
hardware exchanges locally. It builds its own requests, preserves fields outside
the requested change, and compares device readback before reporting success.
No vendor scripts, SDK, protocol-definition files or vendor media are included.
This development history involved access to the specifications.

These status payloads were read directly through Linux hidraw from the Ghost
receiver during the 1.6.1 release check. The table omits report framing and
padding. The DPI row shows only the two active slots.

| Read command | Payload (hex) | Interpretation on the test device |
| --- | --- | --- |
| AD | 02 01 E8 03 E8 03 00 D0 07 D0 07 00 | Two presets, second active. Both axes at 1,000 and 2,000 DPI respectively. |
| AB | 00 02 | 4,000 Hz wireless, 1,000 Hz stored for USB. |
| BE | 01 01 | The mouse and receiver both reported the Ghost finish. |
| 92 | 00 4D | On battery at 77%. |

Wireless behavior has been checked on physical hardware. Wired configuration
and other finishes are covered by simulated reports. The public manufacturer
documentation describes independent X/Y presets and onboard settings.
[Aerox Gen 2 onboard settings](https://support.steelseries.com/hc/en-us/articles/44277042008845-Does-the-Aerox-3-Wireless-Gen-2-have-onboard-memory-and-what-settings-can-be-saved)

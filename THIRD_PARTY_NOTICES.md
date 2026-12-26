# Third-party notices

## OSIRIS

The route plausibility check in `Keepsky/Services/SkyRouteCheck.swift` (the 30 km floor, the 1.5x reach test and the
corridor test with its 1.15x plus 150 km allowance) follows OSIRIS's flight-route check and `onCorridor`:
https://github.com/simplifaisoul/osiris

The plane groups in `Keepsky/Services/SkyPlaneGroup.swift` follow OSIRIS's `classifyFlight`: the order of the tests
(military by adsb.fi's `dbFlags` bit 1, type or callsign first, then helicopters, business jets and private planes),
the military callsign starts, the fractional jet operators that file like airlines, and the tests for an airline
callsign and a registration callsign. `web/src/sky/logic.ts` follows the same order for the web app.

MIT License

Copyright (c) 2026 simplifaisoul

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## The web app (web/)

The built site contains these packages, unchanged:

- React and React DOM, Copyright (c) Meta Platforms, Inc. and affiliates. MIT License, the same terms as above.
- qrcode-generator, Copyright (c) 2009 Kazuhiko Arase. MIT License, the same terms as above. "QR Code" is a registered
  trademark of DENSO WAVE INCORPORATED.
- d3-geo, d3-array and internmap, Copyright Mike Bostock, and topojson-client, Copyright Mike Bostock. ISC License:

  Permission to use, copy, modify, and/or distribute this software for any purpose with or without fee is hereby
  granted, provided that the above copyright notice and this permission notice appear in all copies. THE SOFTWARE IS
  PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED
  WARRANTIES OF MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY SPECIAL, DIRECT, INDIRECT,
  OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN ACTION
  OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF
  THIS SOFTWARE.

- Map outlines from Natural Earth (public domain), through the world-atlas package.
- The Hanken Grotesk typeface, Copyright 2021 The Hanken Grotesk Project Authors. SIL Open Font License 1.1, copy in
  web/src/styles/fonts/HankenGrotesk-OFL.txt.
- The Inter typeface, Copyright The Inter Project Authors, and the Nunito typeface, Copyright The Nunito Project
  Authors, both under the SIL Open Font License 1.1 (https://openfontlicense.org).

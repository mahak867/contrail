# Third-party notices

## OSIRIS

The route plausibility check in `Contrail/Services/SkyRouteCheck.swift` (the 30 km floor, the 1.5x reach test and the
corridor test with its 1.15x plus 150 km allowance) follows OSIRIS's flight-route check and `onCorridor`:
https://github.com/simplifaisoul/osiris

The plane groups in `Contrail/Services/SkyPlaneGroup.swift` follow OSIRIS's `classifyFlight`: the order of the tests
(military by adsb.fi's `dbFlags` bit 1, type or callsign first, then helicopters, business jets and private planes),
the military callsign starts, the fractional jet operators that file like airlines, and the tests for an airline
callsign and a registration callsign.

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

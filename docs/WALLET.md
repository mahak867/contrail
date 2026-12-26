# Apple Wallet

Status: not switched on. Nothing in the apps offers it, and nothing is sent to Apple.

The keepsake pass (`web/src/flights/pass`, `Keepsky/Views/KeepsakePass.swift`) could also be added to Apple Wallet. What that needs:

1. **A paid Apple developer account.** A Wallet pass has to be signed with a Pass Type ID certificate, and Apple gives access to Certificates, Identifiers & Profiles only to enrolled members. A free account can't make one.
2. **A server that signs.** The certificate's private key must never be in an app or in this repository. The server that already runs the feed would take the facts of one flight, build the pass, sign it and hand it back.
3. **A web address for updates**, if the pass should follow the flight in Wallet as it does in the app. Wallet asks that address for a new version after a push.

What the pass would say, so that it stays a souvenir:

- Style `generic`, not `boardingPass`. Wallet shows boarding passes at the airport and treats them as real ones; this isn't one.
- No `barcodes` field at all.
- The facts in `PassFacts`: number, cities, times, terminal, gate, and "A keepsake from Keepsky. Not valid for travel." on the front.
- No seat, no booking code, no name.
- Colours from the sky at the flight's place and time, and the mark's trail as the strip picture.

Before switching it on: ask the owner, add the certificate to the server's secrets by hand, and update `docs/PRIVACY.md`, because the facts of a flight would then pass through our server.

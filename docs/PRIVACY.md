# Keepsky privacy policy

_Last updated: [DATE]_

Keepsky is a flight tracker for iPhone, iPad, Apple Watch and Mac, made by [DEVELOPER NAME] ("we"). This page explains what the app keeps on your device, what it sends to other services and why, how long anything is kept, and how to delete it.

The short version: Keepsky has no ads, no analytics, no tracking and no sign-in. Your flights stay on your device. The app talks to public flight and weather services to show live data, and to a Keepsky server only if you use sync, live pages or the flight feed.

Questions or deletion requests: [CONTACT EMAIL].

## 1. What stays on your device

These never leave your device unless you share them yourself:

- Your flights, trips, notes, seat numbers, booking codes, Passport stats, badges, Keepsky Prints and recorded flight tracks.
- Your settings and alert history.
- Keys you enter (AeroDataBox, FAA NOTAM) and the app's own sync and feed keys. These are kept in the iOS Keychain.
- **Calendar.** If you allow it, Keepsky reads your calendar on the device to find flights and adds or updates flight events. Calendar data is not uploaded.
- **Camera.** Used to scan a boarding-pass barcode and for the sky camera view that labels planes. Nothing is recorded or uploaded.
- **Motion sensors.** Used in the sky camera view to tell which way the phone points. Not stored or sent.
- **Photos.** A boarding-pass screenshot you pick is read on the device. Saving a Keepsky Print uses add-only access, so the app can't see your library. A photo you choose for a feed post is covered in section 3.
- **Location.** Used on the device to work out when to leave for the airport and to find the planes above you. For that second feature, your position is sent to a public plane-position service (section 2). Keepsky never stores your location history. On the website, "Show where I am" on the satellite globe asks your browser for your position only when you press it. The page uses it to draw a dot and find your country, on your device; it is never sent, saved or put in a link, and it is gone when you close the page.
- **Text you paste or share in** (confirmation emails, PDFs) is read on the device. On iOS 26, Apple's on-device model may help read it; this runs on the device.

Driving times, directions and maps come from Apple Maps, and phrase translation uses Apple's Translation framework. Apple handles those under [Apple's privacy policy](https://www.apple.com/legal/privacy/).

## 2. Public services the app contacts

To show live data, Keepsky calls these services directly from your device. Each one sees the request below and your IP address, as with any website. Keepsky sends them no name, account, device ID or advertising ID.

| Service | What is sent | Why |
| --- | --- | --- |
| AeroDataBox (RapidAPI), with your own key | Flight numbers, dates, airport codes, aircraft registration | Schedules, gates, delays |
| adsb.fi (on by default), adsb.lol (off by default), OpenSky Network | Aircraft transponder codes, a map area, or, for "What's that plane?" and the overhead heads-up, your coordinates and a search radius | Live plane positions |
| adsbdb.com (switch off in Settings › Plane details) | A plane's transponder code | Aircraft type and owner for planes overhead |
| aviationweather.gov, FAA NAS Status, FAA NOTAM API (your own key) | Airport codes | Weather, airport delays, notices |
| Open-Meteo | The arrival airport's position | Weather when you land |
| OpenStreetMap Overpass server (overpass.private.coffee) | The area around an airport | Gates, terminals and places in the airport guide |
| date.nager.at | A country code and year | Public-holiday warnings |

Each service has its own privacy policy. Links you tap (for example a ride app or a web search for your hotel) open in that app or in Safari, only when you tap them.

## 3. The Keepsky server (optional)

Sync, server flight checks, email import, live pages and the flight feed need a Keepsky server. Nothing is sent to one until you enter its address in Settings › Sync and email import. The server we run is at [SERVER ADDRESS], hosted on Cloudflare Workers. If you run your own server, you control that data and this section describes what the software does.

**Sync.** Your flights and settings are encrypted on the device before upload. The server stores only the encrypted copy and cannot read it. It is filed under a one-way hash of a token made from your sync key.

**Server flight checks.** For flights you ask the server to watch, it stores the flight number, date and airports in readable form so it can check them on a schedule. These rows are deleted 6 hours after the flight lands. If you turn on "Share my AeroDataBox key with my server", your key is stored encrypted on the server and deleted when you turn the switch off.

**Email import.** Booking emails sent to your import address are read in memory. The flights found are encrypted to your device and the email itself is not stored. Encrypted results are deleted once your device imports them, and after 30 days at most.

**Live pages.** A shared flight page holds an encrypted flight summary. The key is in the part of the link after `#`, which browsers never send to the server. A page is deleted 6 hours after the flight lands, or at once when you tap Stop sharing.

**Flight feed.** The feed is public to everyone who uses the same server. When you use it, the server stores:

- the display name you pick and a random account ID. There is no email, phone number or password. Your device makes a random feed key and the server keeps only a hash of it. It is separate from your sync key, so posts can't be linked to your synced flights. If you link another device to the account, the server also keeps a hash of that device's key and the name it gave itself (such as "iPhone"), which only your own devices can see.
- your posts: the photo, caption and flight tag (flight number, airline, route, aircraft, registration, date). Photos are re-encoded on your device before upload, which removes their location and camera details. Your seat, booking code and notes are never sent.
- your comments, likes, follows and blocks, and reports you make (the reason and an optional note).

To keep the feed safe, new posts may be checked automatically for spam and offensive words, and reported posts are reviewed by us. If we run the optional background helper, new feed photos are also processed on a server we rent from Oracle Cloud to make small thumbnails and check the post.

**Early access list.** If you leave your email on the early access page, the server stores the email, whether you chose the free version or Premium, what you said you would pay a month if you answered that, and when you joined. We use it only to tell you when Keepsky and Premium are ready and to give you your early discount. Joining costs nothing and takes no payment details. We don't share or sell it. It isn't linked to a feed account or to synced flights.

**Technical data.** To stop abuse, the server counts requests per IP address. These counters are kept for at most 2 days. The server's code does not log request contents. Cloudflare, our hosting provider, processes requests under [its own privacy policy](https://www.cloudflare.com/privacypolicy/).

## 4. How long data is kept, and how to delete it

| Data | Kept | Delete it |
| --- | --- | --- |
| Anything on your device | Until you delete it or the app | Delete it in the app, or delete the app |
| Synced data | While you use sync; removed after 400 days without an update | Settings › Sync and email import › Delete my data from the server |
| Server flight checks | Until 6 hours after landing | Delete your server data as above |
| Live pages | Until 6 hours after landing | Stop sharing on the flight |
| Feed posts and comments | Until you delete them | Delete post / Delete comment in the feed |
| Feed account and everything it posted | Until you delete it | Flight feed › account menu › Delete my feed account. This removes your posts, photos, comments, likes, follows, blocks and reports at once |
| Early access email | One year at most | Remove my email, on the early access page |
| Content removed by a moderator | Photo deleted at once; the rest within 30 days | — |
| Photos uploaded but never posted | Deleted within a day | — |

A feed account belongs to the device that made it and the devices you link to it. If you delete the app on all of them first, nothing can prove the account is yours any more, so please delete your feed account in the app before removing it. If you no longer have access, email [CONTACT EMAIL] with your display name and the posts in question and we will remove them.

## 5. Sharing and selling

We don't sell your data, share it for advertising, or use it to track you across apps or websites. We share data only with the hosting providers named above, which process it for us, and when the law requires it.

## 6. Children

Keepsky is not made for children under 13, and the flight feed must not be used by anyone under 13. If you believe a child has posted to the feed, email [CONTACT EMAIL] and we will delete the account.

## 7. Your rights

Depending on where you live (for example under the GDPR or California law) you may have the right to access, correct or delete your data, or object to how it is used. Most of it is on your device and in your hands. For anything on our server, use the in-app delete options above or email [CONTACT EMAIL]. We will answer within 30 days. You can also complain to your local data protection authority.

## 8. Security

Connections use HTTPS. Sync data, email import results and live pages are encrypted on your device with keys the server doesn't have. Keys on your device are kept in the Keychain.

## 9. Changes

If this policy changes, we will update the date at the top and, for significant changes, say so in the app's release notes.

## Contact

[DEVELOPER NAME]
[CONTACT EMAIL]
[COUNTRY]

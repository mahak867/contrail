# Map files for the web app

`build.mjs` makes the web app's globe borders and detailed map from [Natural Earth](https://www.naturalearthdata.com) 5.1.2, which is in the public domain. Its output, `web/basemap/`, is committed, so building the site downloads nothing.

```sh
cd tools/basemap
npm install
node build.mjs        # downloads about 200 MB into ./downloads the first time
```

- **Levels:** tiles at zoom 0, 2, 4 and 6; each serves two zoom steps, and the last goes on to zoom 9 (about 150 m a pixel). There are no streets: Natural Earth stops at main roads and towns.
- **Borders:** lines in dispute are dashed. A browser whose time zone is India's gets the borders India uses, from Natural Earth's own India view.
- **Names:** English names. Two parts of Kashmir are left unnamed because whose they are is in dispute.

## Satellite pictures

`satellite.py` cuts NASA's Blue Marble into the nine pictures in `web/basemap/satellite/`; its first lines say how to run it and what NASA asks for. They stay clear to about country level, so the view stops there. A sharper view needs NASA's 21600 x 10800 originals. It also writes `lights.webp`, NASA's picture of the lights at night, which shows on the side of the Earth where the sun is down. Where that is comes from the time, worked out in the page (`subsolarPoint` in `web/src/core/geo.ts`).

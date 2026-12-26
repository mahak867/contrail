"""Cuts NASA's Blue Marble, and its picture of the lights at night, into the pictures behind the web app's satellite view.

    python3 -m pip install basemap-data==2.0.0 pillow
    npm pack earth-visualization@1.1.0 && tar xzf earth-visualization-1.1.0.tgz
    python3 satellite.py package/dist/textures/earth_nightlights_2048x1024.jpg

The picture is NASA's Blue Marble Next Generation (NASA Earth Observatory), 5400 x 2700, as packed in basemap-data.
NASA's pictures aren't under copyright in the United States; it asks to be named as the source and not to be shown as
endorsing anything (https://www.nasa.gov/nasa-brand-center/images-and-media/). Its logo isn't used.
The lights are NASA's night picture of the Earth (the Black Marble, from the Suomi NPP satellite), 2048 x 1024 and in grey,
as packed in earth-visualization, whose readme names NASA as the source and the picture as public domain.
Writes web/basemap/satellite: base.webp (the whole Earth, small), eight close-ups named column-row.webp, and lights.webp.
"""
import sys
from importlib.util import find_spec
from pathlib import Path

from PIL import Image

Image.MAX_IMAGE_PIXELS = None
source = Path(find_spec("mpl_toolkits.basemap_data").submodule_search_locations[0]) / "bmng.jpg"
out = Path(__file__).resolve().parents[2] / "web" / "basemap" / "satellite"
out.mkdir(parents=True, exist_ok=True)
earth = Image.open(source).convert("RGB")
assert earth.size == (5400, 2700), earth.size
earth.resize((2048, 1024), Image.LANCZOS).save(out / "base.webp", quality=82, method=6)
side = 1350
for y in range(2):
    for x in range(4):
        earth.crop((x * side, y * side, (x + 1) * side, (y + 1) * side)).save(out / f"{x}-{y}.webp", quality=86, method=6)
lights = Image.open(sys.argv[1]).convert("L")
assert lights.size == (2048, 1024), lights.size
# The faintest greys are the JPEG's own noise over dark sea.
lights.point(lambda v: 0 if v < 4 else v).save(out / "lights.webp", quality=80, method=6)
print(sum(f.stat().st_size for f in out.iterdir()) // 1000, "KB")

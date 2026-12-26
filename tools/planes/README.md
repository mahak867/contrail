# The 3D planes

One set for every app: `web/public/planes/TYPE.glb` for the browser, `Keepsky/Resources/Planes/TYPE.usdz` for iPhone and Mac, and `TYPE-shadow.png` (the shape from above, 88 m across). `TYPE` is the ICAO code.

- Real metres, centred halfway along the fuselage. Nose along -X, up +Y, right wing along -Z.
- The material named `livery` (tail and engine covers) is the one to recolour. Everything else keeps its paint.
- About 11,000 triangles and 0.35 MB each as GLB, with 2048 px body paint: windows, doors, windscreen and panel lines.
- Made by `build.py` from the makers' published measurements. No outside models, no airline names or logos.

Make one again: `pip install bpy pillow`, then `python3 tools/planes/build.py B789 out/`. A new type is one more entry in `SPECS`.

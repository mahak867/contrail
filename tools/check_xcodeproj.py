#!/usr/bin/env python3
"""Sanity-check Contrail.xcodeproj: parse with `pbxproj`, verify every ID reference resolves."""
import os, re, sys
from pbxproj import XcodeProject
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
path = os.path.join(root, "Contrail.xcodeproj", "project.pbxproj")
proj = XcodeProject.load(path)
objs = proj.objects
ids = set(objs.get_keys())
idre = re.compile(r"^[0-9A-F]{24}$")
bad = []
def walk(v, owner):
    if isinstance(v, str):
        if idre.match(v) and v not in ids:
            bad.append((owner, v))
    elif hasattr(v, "items"):
        for x in v.values(): walk(x, owner)
    elif isinstance(v, (list, tuple)) or hasattr(v, "__iter__") and not isinstance(v, str):
        for x in v: walk(x, owner)
for k in ids:
    o = objs[k]
    for key in o.get_keys() if hasattr(o, "get_keys") else []:
        if key != "isa": walk(o[key], k)
walk(proj.rootObject, "root")
print("objects:", len(ids), "unresolved refs:", len(bad), bad[:5])
sys.exit(1 if bad else 0)

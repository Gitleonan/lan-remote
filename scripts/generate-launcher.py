#!/usr/bin/env python3
"""Generate Android VectorDrawables from the approved Frost SVG.

The SVG uses a deliberately small subset: rect, circle, path, a rotated
foreground group and numeric objectBoundingBox gradients (no raster/filter).
The 256x256 web design fits the central 72dp of a 108dp adaptive icon.
Run after editing docs/assets/launcher-icon.svg; --check verifies drift.
"""
import argparse
import math
from pathlib import Path
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "docs/assets/launcher-icon.svg"
RES = ROOT / "android/app/src/main/res"
SVG = "{http://www.w3.org/2000/svg}"
ANDROID = "http://schemas.android.com/apk/res/android"
AAPT = "http://schemas.android.com/aapt"
ET.register_namespace("android", ANDROID)
ET.register_namespace("aapt", AAPT)


def attr(name):
    return f"{{{ANDROID}}}{name}"


def num(x):
    return f"{float(x):.5f}".rstrip("0").rstrip(".") or "0"


def circle_path(x, y, r):
    return f"M{num(x-r)},{num(y)} A{num(r)},{num(r)} 0 1,0 {num(x+r)},{num(y)} A{num(r)},{num(r)} 0 1,0 {num(x-r)},{num(y)} Z"


def rect_path(x, y, w, h, r):
    r = min(r, w / 2, h / 2)
    if r == 0:
        return f"M{num(x)},{num(y)} H{num(x+w)} V{num(y+h)} H{num(x)} Z"
    return (f"M{num(x+r)},{num(y)} H{num(x+w-r)} "
            f"A{num(r)},{num(r)} 0 0,1 {num(x+w)},{num(y+r)} "
            f"V{num(y+h-r)} A{num(r)},{num(r)} 0 0,1 {num(x+w-r)},{num(y+h)} "
            f"H{num(x+r)} A{num(r)},{num(r)} 0 0,1 {num(x)},{num(y+h-r)} "
            f"V{num(y+r)} A{num(r)},{num(r)} 0 0,1 {num(x+r)},{num(y)} Z")


def vector(view, size):
    return ET.Element("vector", {attr("width"):f"{size}dp", attr("height"):f"{size}dp",
                                  attr("viewportWidth"):str(view),attr("viewportHeight"):str(view)})


def color(value, alpha=1.0):
    if value == "none":
        return "#00000000"
    if not value.startswith("#") or len(value) != 7:
        raise ValueError(f"Unsupported SVG color: {value}")
    return f"#{round(255*float(alpha)):02X}{value[1:].upper()}"


def a_path(parent, d, fill="#00000000"):
    return ET.SubElement(parent, "path", {attr("pathData"):d, attr("fillColor"):fill})


def set_gradient(path, gradient, bbox):
    x, y, w, h = bbox
    g = gradient.attrib
    is_linear = gradient.tag == SVG+"linearGradient"
    if is_linear:
        # An SVG objectBoundingBox gradient is transformed non-uniformly by
        # the shape proportions. Match its interpolation in viewport space.
        u, v = float(g.get("x1", "0")), float(g.get("y1", "0"))
        du, dv = float(g.get("x2", "1")) - u, float(g.get("y2", "0")) - v
        denom = du*du + dv*dv
        nx, ny = du / (w*denom), dv / (h*denom)
        norm = nx*nx + ny*ny
        sx, sy = x + w*u, y + h*v
        coords = {"type":"linear","startX":num(sx),"startY":num(sy),
                  "endX":num(sx + nx/norm),"endY":num(sy + ny/norm)}
    else:
        assert math.isclose(w,h)
        coords={"type":"radial","centerX":num(x+w*float(g.get("cx",".5"))),
                "centerY":num(y+h*float(g.get("cy",".5"))),
                "gradientRadius":num(w*float(g.get("r",".5")))}
    path.attrib.pop(attr("fillColor"), None)
    node=ET.SubElement(path, f"{{{AAPT}}}attr", {"name":"android:fillColor"})
    grd=ET.SubElement(node,"gradient",{attr(k):v for k,v in coords.items()})
    for stop in gradient:
        ET.SubElement(grd,"item",{attr("color"):color(stop.attrib["stop-color"],stop.attrib.get("stop-opacity",1)),
                                 attr("offset"):num(stop.attrib.get("offset",0))})


def shape(parent, el, gradients):
    a=el.attrib
    if el.tag == SVG+"rect":
        x,y,w,h = (float(a.get(k,0)) for k in ("x","y","width","height"))
        d=rect_path(x,y,w,h,float(a.get("rx",0)))
        bbox=(x,y,w,h)
    elif el.tag == SVG+"circle":
        x,y,r=(float(a[k]) for k in ("cx","cy","r"))
        d=circle_path(x,y,r)
        bbox=(x-r,y-r,r*2,r*2)
    elif el.tag == SVG+"path":
        d=a["d"]; bbox=None
    else:
        raise ValueError(f"Unexpected SVG element {el.tag}")
    fill=a.get("fill","#000000")
    p=a_path(parent,d)
    alpha=float(a.get("opacity",1))
    if fill.startswith("url(#"):
        assert bbox is not None
        set_gradient(p, gradients[fill[5:-1]], bbox)
        if alpha != 1: p.set(attr("fillAlpha"),num(alpha))
    else:
        p.set(attr("fillColor"),color(fill,alpha*float(a.get("fill-opacity",1))))
    if "stroke" in a:
        p.set(attr("strokeColor"),color(a["stroke"],alpha*float(a.get("stroke-opacity",1))))
        for k,out in (("stroke-width","strokeWidth"),("stroke-linecap","strokeLineCap"),("stroke-linejoin","strokeLineJoin")):
            if k in a: p.set(attr(out),a[k])


def foreground(parent, selected, gradients, offset=0):
    layer=ET.SubElement(parent,"group",{attr("translateX"):str(offset),attr("translateY"):str(offset)})
    transform=selected.attrib["transform"]
    assert transform.startswith("rotate(") and transform.endswith(")")
    rotation,x,y=transform[7:-1].split()
    group=ET.SubElement(layer,"group",{attr("rotation"):rotation,attr("pivotX"):x,attr("pivotY"):y})
    for el in selected: shape(group,el,gradients)


def serialized(node):
    ET.indent(node, space="    ")
    return '<?xml version="1.0" encoding="utf-8"?>\n' + ET.tostring(node,encoding="unicode") + "\n"


def generate():
    svg=ET.parse(SOURCE).getroot()
    assert svg.attrib["viewBox"] == "0 0 256 256"
    gradients={e.attrib["id"]:e for e in svg.find(SVG+"defs")}
    tile, border, halo, glyph = list(svg)[1:]
    fg=vector(384,108)
    foreground(fg,glyph,gradients,64)
    bg=vector(384,108)
    # Paint the entire extended adaptive layer, not the pre-rounded tile.
    p=a_path(bg,"M0,0 H384 V384 H0 Z")
    set_gradient(p,gradients["tile"],(64,64,256,256))
    glow=ET.SubElement(bg,"group",{attr("translateX"):"64",attr("translateY"):"64"})
    shape(glow,halo,gradients)
    results={RES/"drawable/ic_launcher_foreground.xml":serialized(fg),
             RES/"drawable/ic_launcher_background.xml":serialized(bg)}
    for kind in ("ic_launcher","ic_launcher_round"):
        fallback=vector(256,48)
        group=ET.SubElement(fallback,"group")
        if kind.endswith("_round"):
            ET.SubElement(group,"clip-path",{attr("pathData"):circle_path(128,128,128)})
            p=a_path(group,"M0,0 H256 V256 H0 Z")
            set_gradient(p,gradients["tile"],(0,0,256,256))
        else:
            ET.SubElement(group,"clip-path",{attr("pathData"):rect_path(0,0,256,256,57)})
            shape(group,tile,gradients)
            shape(group,border,gradients)
        shape(group,halo,gradients)
        foreground(group,glyph,gradients)
        results[RES/f"mipmap-anydpi/{kind}.xml"]=serialized(fallback)
    return results


if __name__=="__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("--check",action="store_true")
    args=parser.parse_args()
    for file,text in generate().items():
        if args.check:
            if not file.is_file() or file.read_text()!=text:
                raise SystemExit(f"Launcher vector resource is stale: {file}")
        else:
            file.parent.mkdir(parents=True,exist_ok=True)
            file.write_text(text)
    print("Verified launcher vectors" if args.check else "Generated launcher vectors")

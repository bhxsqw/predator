"""Prepare the RMUC 2027 V1.0.0 dual-open field for Godot 4.3.

Usage: python bake_arena.py path/to/RMUC2027_V1.0.0_双基地展开.glb
Requires numpy and fast-simplification. This is an offline authoring step.
Coordinates, colours and node numbers refer to this specific CAD revision.
"""
import argparse
from collections import defaultdict
import json
from pathlib import Path
import struct

import fast_simplification
import numpy as np

ASSETS = Path(__file__).resolve().parents[1] / "assets/models/rmuc2027"
# A proper half-turn in plan, red on the left. The source already has 1.5° fall.
ORIGIN = np.array([14.0, 1.64134368, 5.87565632])
SIGN = np.array([-1., 1., -1.])
TEAM = {"#FF0707", "#FF0000", "#0000FF", "#110197"}
POST = np.array([10.9, .3516, 11.3646])
RUNE = np.array([14., 2.6, 7.5])


class Source:
    def __init__(self, filename):
        self.data = filename.read_bytes()
        length, = struct.unpack_from("<I", self.data, 12)
        self.doc = json.loads(self.data[20:20 + length])
        self.start = length + 28
        self.nodes = self.doc["nodes"]
        self.world = {}
        self.walk(0, np.eye(4))
        assert self.nodes[1]["name"].startswith("战场大地面")
        assert self.nodes[83]["name"] == "RMUC2027_Red_Base_Open"
        assert self.nodes[84]["name"] == "RMUC2027_Blue_Base_Open"

    def walk(self, i, transform):
        node = self.nodes[i]
        pose = np.array(node.get("matrix", np.eye(4))).reshape(4, 4).T
        self.world[i] = transform @ pose
        for k in node.get("children", []):
            self.walk(k, self.world[i])

    def array(self, i):
        ac = self.doc["accessors"][i]
        view = self.doc["bufferViews"][ac["bufferView"]]
        offset = self.start + view.get("byteOffset", 0) + ac.get("byteOffset", 0)
        fmt = {5123: "<u2", 5125: "<u4", 5126: "<f4"}[ac["componentType"]]
        assert "byteStride" not in view
        length = ac["count"] * (3 if ac["type"] == "VEC3" else 1)
        return np.frombuffer(self.data, fmt, length, offset).reshape(-1, 3)

    def parts(self, i, local=False):
        obj = self.nodes[i]
        for prim in self.doc["meshes"][obj["mesh"]]["primitives"]:
            v = self.array(prim["attributes"]["POSITION"]).astype(float)
            if not local:
                m = self.world[i]
                v = ORIGIN + SIGN * (v @ m[:3, :3].T + m[:3, 3])
            t = self.array(prim["indices"]).astype(np.int32)
            yield v, t, self.doc["materials"][prim["material"]]["name"]


def indexed(v, t, ratio, collision=False):
    # Weld only within one material. Never decimate drivable surfaces or markings.
    ids, inv = np.unique(t.ravel(), return_inverse=True)
    v, t = v[ids], inv.reshape(-1, 3)
    _, ids, inv = np.unique(np.round(v, 6), axis=0, return_index=True, return_inverse=True)
    v, t = v[ids], inv[t].astype(np.int32)
    if ratio < 1 and len(t) > 260:
        v, t = fast_simplification.simplify(v, t, target_count=max(140, int(len(t) * ratio)),
                                             agg=5., preserve_border=False)
    a, b, c = (v if collision else v.astype(np.float32))[t].transpose(1, 0, 2)
    normal = np.cross(b - a, c - a)
    size = np.linalg.norm(normal, axis=1)
    valid = size > 1e-10
    if not collision:
        # After clipping and conversion to float32, some CAD slivers have no
        # stable normal. Keep a minimum 10 micron altitude for the LOD baker.
        longest = np.maximum.reduce([np.linalg.norm(edge, axis=1) for edge in (b-a, c-a, c-b)])
        valid &= size > longest * 1e-5
    t = t[valid]
    if collision or not len(t):
        return v, t
    # Keep creases at the edges of large planar panels. Smoothing across the
    # vertical skirt used to smear bands of shadow over the whole deck.
    unit = normal[valid] / size[valid, None]
    face = np.rint(unit * 4).astype(np.int64) @ np.array([81, 9, 1])
    corners = t.ravel()
    keys = corners.astype(np.int64) * 729 + face.repeat(3)
    _, take, remap = np.unique(keys, return_index=True, return_inverse=True)
    return v[corners[take]], remap.reshape(-1, 3)


def vertex_normals(verts, indices):
    # Godot 4.3 leaves the normal channel empty when the glTF omits it.
    # Use area weighting within each crease group, including all planar faces.
    a, b, c = verts[indices.reshape(-1, 3)].transpose(1, 0, 2)
    normals = np.zeros_like(verts)
    np.add.at(normals, indices, np.cross(b - a, c - a).repeat(3, axis=0))
    length = np.linalg.norm(normals, axis=1, keepdims=True)
    assert np.all(np.isfinite(length) & (length > 0))
    return normals / length


class Asset:
    def __init__(self):
        self.groups = defaultdict(lambda: defaultdict(list))
        self.data = bytearray()
        self.views = []
        self.accessors = []

    def add(self, node, color, v, t, ratio=1.):
        if len(t):
            v, t = indexed(v, t, ratio, node == "Course")
            if len(t):
                self.groups[node][color].append((v, t))

    def accessor(self, array, vector):
        meta = dict(bufferView=len(self.views), componentType=5126 if vector else
                    (5123 if array.itemsize == 2 else 5125), count=len(array),
                    type="VEC3" if vector else "SCALAR")
        if vector:
            meta.update(min=array.min(0).tolist(), max=array.max(0).tolist())
        self.views.append(dict(buffer=0, byteLength=array.nbytes, byteOffset=len(self.data),
                               target=34962 if vector else 34963))
        self.data.extend(array.tobytes())
        self.data.extend(b"\0" * (-len(self.data) % 4))
        self.accessors.append(meta)
        return len(self.accessors) - 1

    def write(self, name):
        nodes = [dict(name=name, children=[])]
        meshes, palette = [], {}
        triangles = 0
        for node, groups in self.groups.items():
            primitives = []
            for color, pieces in groups.items():
                verts, faces, offset = [], [], 0
                for v, t in pieces:
                    verts.append(v)
                    faces.append(t + offset)
                    offset += len(v)
                    triangles += len(t)
                v = np.vstack(verts).astype("<f4")
                t = np.vstack(faces).ravel().astype("<u2" if len(v) < 65535 else "<u4")
                if color not in palette:
                    rgb = np.array(list(bytes.fromhex(color[1:]))) / 255.
                    rgb = np.where(rgb < .04045, rgb / 12.92, ((rgb + .055) / 1.055) ** 2.4)
                    pbr = dict(baseColorFactor=rgb.tolist() + [1.], roughnessFactor=.8, metallicFactor=.06)
                    mat = dict(name="CAD_" + color[1:], doubleSided=True, pbrMetallicRoughness=pbr)
                    if color in ("#333333", "#191919", "#1A1A1A", "#141A1C"):
                        # Preserve the dark-metal finish in the stadium's shaded half.
                        mat["emissiveFactor"] = [.016, .021, .029]
                    if color in TEAM or color == "#11FA10":
                        mat["emissiveFactor"] = (rgb * .33).tolist()
                    palette[color] = mat
                attrs = dict(POSITION=self.accessor(v, True))
                if node != "Course":
                    attrs["NORMAL"] = self.accessor(vertex_normals(v, t), True)
                primitives.append(dict(attributes=attrs, indices=self.accessor(t, False),
                                       material=list(palette).index(color)))
            nodes[0]["children"].append(len(nodes))
            nodes.append(dict(name=node, mesh=len(meshes)))
            meshes.append(dict(name=node, primitives=primitives))
        doc = dict(asset=dict(version="2.0", generator="Predator RMUC 2027 field baker"),
                   scene=0, scenes=[dict(nodes=[0])], nodes=nodes, meshes=meshes,
                   materials=list(palette.values()), accessors=self.accessors,
                   buffers=[dict(byteLength=len(self.data))], bufferViews=self.views)
        js = json.dumps(doc, separators=(",", ":"), allow_nan=False).encode()
        js += b" " * (-len(js) % 4)
        with (ASSETS / (name + ".glb")).open("wb") as stream:
            stream.write(struct.pack("<4sIII4s", b"glTF", 2, 28 + len(js) + len(self.data), len(js), b"JSON"))
            stream.write(js)
            stream.write(struct.pack("<I4s", len(self.data), b"BIN\0"))
            stream.write(self.data)
        print(name, len(meshes), "meshes,", triangles, "triangles")


def course(src):
    visual, physical = Asset(), Asset()
    # Layer 1 uses the same surfaces, without mechanisms, fine mesh grilles, screws or light bars.
    track = {4, 10, 11, 12, 13, 14, 23, 25, 26, 27, 31, 37, 39, 40, 41, 45,
             50, 54, 58, 66, 74, 76, 77, 78, 79, 80}
    for i in range(1, 83):
        if i in (5, 15, 16) or "mesh" not in src.nodes[i]:
            continue
        for v, t, color in src.parts(i):
            # The 502 mm outer aprons are outside the play area. Retain printed artwork
            # and use the simulator's seamless, two-slope PVC up to the fence instead.
            if i == 1 and color == "#333333":
                continue
            v[:, 0] = v[:, 0].clip(0., 28.)
            v[:, 2] = v[:, 2].clip(0., 15.)
            if i == 1 or (i in (74, 76) and color == "#FFFFFF"):
                # Fortress outlines sit just 0.1 mm above the CAD floor. Put them
                # on the same two-slope print layer as the other PVC markings.
                v[:, 1] = .0015 - abs(v[:, 2] - 7.5) * np.tan(np.deg2rad(1.5))
            elif i in track and (i not in (58, 66) or color == "#C8C8B4"):
                physical.add("Course", "#414141", v, t)
            if i in (10, 11, 12, 23, 25, 26, 37, 39, 40, 50, 54, 74, 76) and color == "#414141":
                node = "DrivingSurface"
            elif i in track or i == 1:
                # The import preset keeps this mesh at full detail to preserve thin lettering.
                node = "Architecture"
            else:
                node = "Hardware" + ("Red" if v[:, 0].mean() < 14 else "Blue")
            ratio = 1 if i in track or i == 1 else (.095 if i in (32, 46) else .16)
            visual.add(node, color, v, t, ratio)
    visual.write("field")
    physical.write("course")


def mechanism(src):
    out = Asset()
    # Resolve each face in the rotor plane, separating the stationary supports and
    # indexing LED groups in the same local frame as the ten gameplay targets.
    basis = np.array([[1, 0, 1], [0, np.sqrt(2), 0], [-1, 0, 1]]) / np.sqrt(2)
    for v, t, color in src.parts(5):
        v = (v - RUNE) @ basis
        p = v[t].mean(1)
        z = p[:, 2]
        rotor = (abs(z) > .25) & (np.linalg.norm(p[:, :2], axis=1) < .92)
        out.add("Supports", color, v, t[~rotor], .42)
        if color not in TEAM and color != "#D7E5EE":
            out.add("Rotor", color, v, t[rotor], .14)
            continue
        for team, side in (("red", -1), ("blue", 1)):
            mask = rotor & (z * side > 0)
            sectors = np.rint(np.arctan2(-side * p[:, 0], p[:, 1]) * 5 / (2 * np.pi)) % 5
            out.add(team + "_hub", "#FFFFFF", v, t[mask & (abs(z) > .38)])
            for j in range(5):
                out.add(team + "_led_" + str(j), "#FFFFFF", v,
                        t[mask & (abs(z) <= .38) & (sectors == j)], .48)
    out.write("rune")


def outpost(src):
    out = Asset()
    # Undo the floor inclination to rotate about the actual mast axis.
    a = np.deg2rad(1.5)
    basis = np.array([[1, 0, 0], [0, np.cos(a), -np.sin(a)], [0, np.sin(a), np.cos(a)]])
    for v, t, color in src.parts(16):
        v = (v - POST) @ basis
        p = v[t].mean(1)
        rotor = (p[:, 1] > .928) & (p[:, 1] < 1.285) & (np.hypot(p[:, 0], p[:, 2]) > .17)
        for mask, name in [(rotor, "Rotor"), (~rotor, "Mast")]:
            if color in TEAM:
                out.add(name + "LED", "#FFFFFF", v, t[mask], .38)
            else:
                out.add(name, color, v, t[mask], .26)
    out.write("outpost")


def base(src):
    out = Asset()
    # Both bases have identical geometry. Team colours are instanced at runtime.
    for group in src.nodes[83]["children"]:
        for i in src.nodes[group]["children"]:
            part = src.nodes[i]["name"].removeprefix("Red_")
            for v, t, color in src.parts(i, local=True):
                node = part if part.startswith(("Shield_", "Lower_")) else "Body"
                if part.startswith("Linkage_"):
                    node = "Stays"
                if part == "Column" and color == "#CC0E12":
                    node = "Column"
                if color in TEAM:
                    node += "_LED"
                ratio = .45 if node.startswith(("Shield_", "Lower_")) else .18
                out.add(node, color, v, t, ratio)
    out.write("base")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("model", type=Path)
    args = parser.parse_args()
    ASSETS.mkdir(parents=True, exist_ok=True)
    source = Source(args.model)
    course(source)
    base(source)
    outpost(source)
    mechanism(source)

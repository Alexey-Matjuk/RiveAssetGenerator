"""Write a tiny synthetic Rive 7.4 metadata fixture; no external assets."""
import struct
import sys
from pathlib import Path

def uint(n):
    data = bytearray()
    while n >= 128:
        data.append((n & 127) | 128)
        n >>= 7
    data.append(n)
    return bytes(data)

def string(s):
    data = s.encode("utf-8")
    return uint(len(data)) + data

def row(kind, fields=()):
    return uint(kind) + b"".join(uint(key) + value for key, value in fields) + b"\0"

def artboard(name, width, height, model=None):
    fields = [(4, string(name)), (7, struct.pack("<f", width)), (8, struct.pack("<f", height))]
    if model is not None:
        fields.append((583, uint(model)))
    return row(1, fields)

def timeline(name, fps, frames):
    return row(31, [(55, string(name)), (56, uint(fps)), (57, uint(frames)), (59, uint(1))])

def machine(name):
    return row(53, [(55, string(name))])

path = Path(sys.argv[1])
path.parent.mkdir(parents=True, exist_ok=True)
header = b"RIVE" + bytes([7, 4, 0, 0]) + row(23)
if len(sys.argv) > 2 and sys.argv[2] in ("--bindings", "--trigger-bindings"):
    triggers = sys.argv[2] == "--trigger-bindings"
    # Synthetic inventory records using the pinned runtime's type/property
    # keys. Tests metadata creation, not rendering or state machine semantics.
    path.write_bytes(header
                     + row(510)
                     + row(438, [(572, string("Appearance"))])
                     + row(445, [(578, string("Light")), (579, string("Light label"))])
                     + row(445, [(578, string("Dark")), (579, string("Dark label"))])
                     + row(435, [(557, string("Chest"))])
                     + row(431, [(557, string("Progress"))])
                     + row(436, [(557, string("Child")), (565, uint(1))])
                     + row(439, [(557, string("Mode")), (574, uint(1))])
                     + (row(502, [(557, string("Completed"))]) if triggers else b"")
                     + row(435, [(557, string("Details"))])
                     + row(443, [(557, string("Label"))])
                     + (row(502, [(557, string("Dismissed"))]) if triggers else b"")
                     + row(435, [(557, string("Theme")), (981, uint(2))])
                     + row(437, [(4, string("Closed")), (566, uint(0))])
                     + row(437, [(4, string("Dark theme")), (566, uint(2))])
                     + row(437, [(4, string("Open")), (566, uint(0))])
                     + artboard("Panel", 320, 540, model=0) + timeline("Idle", 24, 48) + machine("Main")
                     + artboard("Other", 640, 360) + timeline("Blink", 30, 30) + machine("Other machine")
                     + row(437, [(4, string("Local")), (566, uint(1))]))
elif len(sys.argv) > 2 and sys.argv[2] == "--shadowing":
    # Authored names collide with generated Kotlin types and annotations at
    # file, board and machine scopes. Include duplicate raw names for diagnostics.
    path.write_bytes(header
                     + artboard("String", 320, 540) + timeline("Idle", 24, 48)
                     + machine("String") + machine("Deprecated") + machine("DeprecationLevel")
                     + machine("RiveAsset") + machine("List") + machine("Size") + machine("RiveSize")
                     + machine("Duplicate") + machine("Duplicate")
                     + artboard("Metadata", 640, 360) + machine("Metadata") + machine("Asset")
                     + machine("Artboard") + machine("Identifier")
                     + artboard("Deprecated", 640, 360) + machine("Deprecated")
                     + artboard("DeprecationLevel", 640, 360) + machine("DeprecationLevel")
                     + artboard("RiveAsset", 640, 360) + machine("RiveAsset")
                     + artboard("List", 640, 360) + machine("List")
                     + artboard("Size", 640, 360) + machine("Size")
                     + artboard("RiveSize", 640, 360) + machine("RiveSize")
                     + artboard("Duplicate", 640, 360) + artboard("Duplicate", 640, 360))
else:
    width = int(sys.argv[2]) if len(sys.argv) > 2 else 320
    path.write_bytes(header
                     + artboard("Panel", width, 540) + timeline("Idle", 24, 48) + machine("Main")
                     + artboard("Other", 640, 360) + timeline("Blink", 30, 30) + machine("Other machine"))

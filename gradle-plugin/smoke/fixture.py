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

def artboard(name, width, height):
    return row(1, [(4, string(name)), (7, struct.pack("<f", width)), (8, struct.pack("<f", height))])

def timeline(name, fps, frames):
    return row(31, [(55, string(name)), (56, uint(fps)), (57, uint(frames)), (59, uint(1))])

def machine(name):
    return row(53, [(55, string(name))])

path = Path(sys.argv[1])
path.parent.mkdir(parents=True, exist_ok=True)
header = b"RIVE" + bytes([7, 4, 0, 0]) + row(23)
if len(sys.argv) > 2 and sys.argv[2] == "--shadowing":
    # Authored names collide with generated Kotlin types and annotations at
    # file, board and machine scopes. Include duplicate raw names for diagnostics.
    path.write_bytes(header
                     + artboard("String", 320, 540) + timeline("Idle", 24, 48)
                     + machine("String") + machine("Deprecated") + machine("DeprecationLevel")
                     + machine("RiveAsset") + machine("List") + machine("Size") + machine("RiveSize")
                     + machine("Duplicate") + machine("Duplicate")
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

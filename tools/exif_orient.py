"""Set the EXIF Orientation tag in a JPEG in place (2 bytes). Pixel data is never touched."""
import struct

# Album Picker rotation (degrees clockwise) applied on top of the existing tag. 1 → 6 → 3 → 8 is a
# clockwise cycle; mirrored tags (2, 4, 5, 7) are never written by cameras here, so they are refused.
CYCLE = [1, 6, 3, 8]

def combine(existing, rotation):
    if rotation % 360 == 0:
        return existing
    if existing not in CYCLE:
        raise ValueError(f"unexpected orientation {existing}")
    return CYCLE[(CYCLE.index(existing) + rotation // 90) % 4]

def find_orientation(data):
    """Returns (offset of the 2-byte value, endian, current value) or None if the tag is absent."""
    if data[:2] != b"\xff\xd8":
        raise ValueError("not a JPEG")
    i = 2
    while i + 4 <= len(data):
        if data[i] != 0xFF:
            raise ValueError("bad marker")
        marker = data[i + 1]
        seglen = struct.unpack(">H", data[i + 2:i + 4])[0]
        if marker == 0xE1 and data[i + 4:i + 10] == b"Exif\x00\x00":
            tiff = i + 10
            e = "<" if data[tiff:tiff + 2] == b"II" else ">"
            ifd0 = tiff + struct.unpack(e + "I", data[tiff + 4:tiff + 8])[0]
            n = struct.unpack(e + "H", data[ifd0:ifd0 + 2])[0]
            for k in range(n):
                ent = ifd0 + 2 + 12 * k
                tag, typ, cnt = struct.unpack(e + "HHI", data[ent:ent + 8])
                if tag == 0x0112 and typ == 3 and cnt == 1:
                    return ent + 8, e, struct.unpack(e + "H", data[ent + 8:ent + 10])[0]
            return None
        if marker == 0xDA:   # start of scan: no more metadata
            return None
        i += 2 + seglen
    return None

def set_rotation(path, rotation):
    """Applies an Album Picker rotation to the file's tag. Returns (old, new) or None if no tag."""
    with open(path, "r+b") as f:
        head = f.read(256 * 1024)
        found = find_orientation(head)
        if not found:
            return None
        off, e, old = found
        new = combine(old, rotation)
        if new != old:
            f.seek(off)
            f.write(struct.pack(e + "H", new))
        return old, new

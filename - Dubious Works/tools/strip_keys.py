"""Drop named text keys from a .kf (the stage markers, now that the group is a known one).

Rewrites each NiTextKeyExtraData line-wise, keeping the \\r\\n joining OpenMW's extractTextKeys
(nifosg/nifloader.cpp:224) splits on, and dropping any key whose part after the first ':' matches.
A time whose every line is dropped loses its entry entirely.
"""
import os
import sys

import numpy as np

sys.path.insert(0, "/home/claude/lib/io_scene_mw-master/lib")
from es3 import nif  # noqa: E402


def strip_keys(src, dst, drop_keys):
    drop = {k.strip().lower() for k in drop_keys}
    s = nif.NiStream()
    s.load(src)
    removed = []
    for o in s.objects_of_type(nif.NiTextKeyExtraData):
        vals = []
        for t, v in o.keys.tolist():
            keep = []
            for line in v.replace("\r", "").split("\n"):
                if not line.strip():
                    continue
                _grp, _sep, what = line.partition(":")
                if what.strip().lower() in drop:
                    removed.append((float(t), line))
                else:
                    keep.append(line)
            if keep:
                vals.append((t, "\r\n".join(keep)))
        o.keys = np.array(vals, dtype=o.keys.dtype)
    s.save(dst)
    return removed


def report(path):
    s = nif.NiStream()
    s.load(path)
    out = []
    for o in s.objects_of_type(nif.NiTextKeyExtraData):
        for t, v in o.keys.tolist():
            for line in v.replace("\r", "").split("\n"):
                if line.strip():
                    out.append((float(t), line))
    return sorted(out)


if __name__ == "__main__":
    OUT = "/home/claude/work/out"
    DROP = ["stage 1", "stage 2", "stage 3", "stage 4"]
    for name in ("idleswim_aqua1.xbase_anim.kf", "idleswim_aqua1_female.xbase_anim.kf",
                 "idleswim_aqua1.base_anim.kf", "idleswim_aqua1_female.base_anim.kf"):
        src = os.path.join(OUT, name)
        dst = os.path.join(OUT, name.replace("idleswim_", "idleswim_nostages_"))
        rm = strip_keys(src, dst, DROP)
        print("%s -> %s" % (name, os.path.basename(dst)))
        print("   dropped %d key(s): %s" % (len(rm), ", ".join(l for _t, l in rm)))
        print("   remaining: %s" % "  ".join("%.4f %s" % (t, l) for t, l in report(dst)))
        print("   size %d -> %d bytes" % (os.path.getsize(src), os.path.getsize(dst)))

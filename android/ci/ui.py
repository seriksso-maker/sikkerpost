"""Små hjelpere for røyktesten: finn et element på skjermen ut fra teksten og trykk på det."""
import re
import subprocess
import sys
import xml.etree.ElementTree as ET


def nodes(path):
    return ET.parse(path).getroot().iter("node")


def center(bounds):
    x1, y1, x2, y2 = map(int, re.findall(r"\d+", bounds))
    return (x1 + x2) // 2, (y1 + y2) // 2


def main():
    cmd, path = sys.argv[1], sys.argv[2]
    if cmd == "texts":
        for n in nodes(path):
            t = n.get("text") or n.get("content-desc")
            if t:
                print("  ·", t)
        return
    label = sys.argv[3]
    for n in nodes(path):
        if label in (n.get("text") or "") or label in (n.get("content-desc") or ""):
            x, y = center(n.get("bounds"))
            subprocess.run(["adb", "shell", "input", "tap", str(x), str(y)], check=True)
            print(f"Trykket på «{label}» ({x},{y})")
            return
    print(f"Fant ikke «{label}»")
    sys.exit(1)


main()

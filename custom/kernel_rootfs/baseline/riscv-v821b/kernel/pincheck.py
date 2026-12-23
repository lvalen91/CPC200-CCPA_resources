#!/usr/bin/env python3
"""Cross-check the sunxi pin table against the pinmux groups of a DTB readback.

pincheck.py <pinctrl-sun300i-v821b.c> <readback.dts>

patches-ours/0012 trims f-io's V821B pin table to the (pin, function) pairs this board muxes (plus
gpio_in/gpio_out on every pin). Every node of the DT that carries `pins = ...; function = "...";`
must still find each of its pins with that function in the table, or the pinctrl core rejects the
group at probe ("invalid function ... for pin ...") and the peripheral loses its pins. Exit 1 lists
the missing pairs; exit 0 prints what was checked. Run by build.sh check for our profiles.
"""
import re
import sys


def pin_table(path):
    table = {}
    src = open(path).read()
    # a pin block ends with "),\n" right before the next SUNXI_PIN( or the closing "};"
    for m in re.finditer(r'SUNXI_PINCTRL_PIN\((\w), (\d+)\)(.*?)\),\n(?=\tSUNXI_PIN\(|\};)', src, re.S):
        pin = f"P{m.group(1)}{m.group(2)}"
        table[pin] = set(re.findall(r'SUNXI_FUNCTION\(0x[0-9a-f]+, "([^"]+)"\)', m.group(3)))
    return table


def dt_groups(path):
    """(node name, [pins], function) for every node with both `pins` and `function` properties."""
    groups = []
    stack = []
    for line in open(path):
        s = line.strip()
        if s.endswith("{"):
            stack.append({"name": s[:-1].strip(), "pins": None, "function": None})
        elif s == "};":
            node = stack.pop()
            if node["pins"] is not None and node["function"] is not None:
                groups.append((node["name"], node["pins"], node["function"]))
        elif stack and s.startswith("pins ="):
            # dtc prints a string list as "a", "b" or as one "a\0b" string
            stack[-1]["pins"] = [x for q in re.findall(r'"([^"]+)"', s) for x in q.split("\\0")]
        elif stack and s.startswith("function ="):
            stack[-1]["function"] = re.findall(r'"([^"]+)"', s)[0]
    return groups


def main():
    table = pin_table(sys.argv[1])
    groups = dt_groups(sys.argv[2])
    missing = []
    for name, pins, func in groups:
        for p in pins:
            if func not in table.get(p, ()):
                missing.append(f"{name}: {p} has no function '{func}'")
    for p, funcs in table.items():
        if not {"gpio_in", "gpio_out"} <= funcs:
            missing.append(f"{p}: gpio_in/gpio_out missing")
    if missing:
        print("\n".join(missing))
        return 1
    names = sorted({f for fs in table.values() for f in fs})
    entries = sum(len(fs) for fs in table.values())
    print(f"{len(groups)} pinmux groups resolve ({', '.join(f'{n}={f}' for n, _, f in groups)}); "
          f"table: {len(table)} pins, {entries} (pin, function) entries, functions {names}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

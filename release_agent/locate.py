"""Find and replace the tag line a Target points at. Line-level only, so comments, anchors and quotes survive."""
import re


class LocateError(Exception):
    pass


def find(lines, target):
    """Return (line_index, match). Raise unless exactly one line matches."""
    start, end = 0, len(lines)
    if target.within:
        hits = [i for i, l in enumerate(lines) if re.search(target.within, l)]
        if len(hits) != 1:
            raise LocateError(f"within {target.within!r} matched {len(hits)} lines")
        start = hits[0] + 1
        for j in range(start, len(lines)):
            l = lines[j]
            if l.strip() and not l.startswith((" ", "\t", "#")):
                end = j
                break
    rx = re.compile(target.match)
    hits = [(i, m) for i in range(start, end) if (m := rx.search(lines[i]))]
    if len(hits) != 1:
        raise LocateError(f"{target.file}: match {target.match!r} hit {len(hits)} lines")
    return hits[0]


def current_tag(text, target):
    i, m = find(text.splitlines(), target)
    return i + 1, m.group("tag")


def replace_tag(text, target, new_tag):
    """Return (new_text, line_no, old_line, new_line)."""
    lines = text.splitlines(keepends=True)
    i, m = find([l.rstrip("\r\n") for l in lines], target)
    a, b = m.span("tag")
    old_line = lines[i]
    lines[i] = old_line[:a] + new_tag + old_line[b:]
    return "".join(lines), i + 1, old_line.rstrip("\r\n"), lines[i].rstrip("\r\n")

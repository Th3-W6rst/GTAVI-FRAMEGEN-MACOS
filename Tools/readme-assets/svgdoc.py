"""Shared SVG writer for the README charts: the font stack, and CSS animations that play the chart's story once it
loads, hold the complete chart, then start over.

GitHub shows a README image as <img>, so the animation must live inside the file: CSS @keyframes, no script, no
external fonts. Each animated element gets its own @keyframes on one shared cycle, so they all restart together.
An element's attributes are its final look and the keyframes only take it there: without animation support, or with
reduced motion, the reader sees the complete chart.
"""
from theme import BG

FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Segoe UI', Helvetica, Arial, sans-serif"
EASE = "cubic-bezier(0.16,1,0.3,1)"  # Ease-out: things land quickly and settle.
HOLD = 7.0  # Seconds the complete chart stays still before the animation starts over.
FADE = 0.5  # Seconds the animated parts take to fade out before the next cycle.


class Chart:
    """An SVG document: append markup with add(), animate elements with anim(), then save()."""

    def __init__(self, width, height, defs=""):
        self.width, self.height = width, height
        self.defs = defs
        self.body = []
        self.keyframes = []  # (name, [(seconds, declarations)])
        self.origins = {}  # Transform origin: class name

    def add(self, markup):
        self.body.append(markup)

    def anim(self, *frames, origin=None, linear=False):
        """Returns a style attribute that animates an element through frames, given as (seconds, CSS declarations).

        The element holds the first frame from the start of the cycle and the last one until the cycle ends. origin
        is a transform origin within the element's own box, for scale animations (for example "0 50%"). linear
        moves at constant speed instead of easing out, for a clock hand.
        """
        name = f"k{len(self.keyframes)}"
        self.keyframes.append((name, sorted(frames)))
        box = f' class="{self.origins.setdefault(origin, f"o{len(self.origins)}")}"' if origin else ""
        timing = ";animation-timing-function:linear" if linear else ""
        return f'{box} style="animation-name:{name}{timing}"'

    def save(self, path):
        """Writes the file. The chart holds for HOLD seconds after the last animation finishes."""
        # A chart with nothing animated still saves: it is simply static.
        cycle = round(max((frames[-1][0] for _, frames in self.keyframes), default=0) + HOLD, 1)
        pct = lambda t: f"{min(max(t / cycle * 100, 0), 100):.2f}".rstrip("0").rstrip(".") + "%"
        rules = []
        for name, frames in self.keyframes:
            # The first and last frames hold from the start and to the end of the cycle.
            stops = [[pct(t)] for t, _ in frames]
            stops[0].insert(0, "0%")
            stops[-1].append("100%")
            rules.append(f"@keyframes {name}{{" + "".join(f"{','.join(dict.fromkeys(at))}{{{css}}}" for at, (_, css) in zip(stops, frames)) + "}")
        rules += [f".{name}{{transform-box:fill-box;transform-origin:{origin}}}" for origin, name in self.origins.items()]
        # The animated parts fade out together at the end of the cycle, so the restart is not a jump.
        rules.append(f"@keyframes out{{0%,{pct(cycle - FADE)}{{opacity:1}}100%{{opacity:0}}}}")
        css = (f"*{{animation:{cycle:g}s {EASE} infinite}}"
               ".play{animation-name:out;animation-timing-function:ease-in}"
               + "".join(rules)
               + "@media (prefers-reduced-motion:reduce){*{animation:none!important}}")
        defs = f"<defs>{self.defs}</defs>" if self.defs else ""
        head = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {self.width} {self.height}" '
                f'width="{self.width}" height="{self.height}" font-family="{FONT}">\n<style>{css}</style>{defs}\n'
                f'<rect width="{self.width}" height="{self.height}" rx="18" fill="{BG}"/>')
        open(path, "w").write("\n".join([head] + self.body + ["</svg>"]) + "\n")

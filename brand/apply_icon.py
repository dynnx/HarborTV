"""Called by apply-icon.sh: mark.svg icon.svg app-folder name."""
import html, pathlib, re, subprocess, sys, tempfile
from collections import Counter
from PIL import Image, ImageDraw, ImageFilter

MARK, ICON, APP, NAME = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3]), sys.argv[4]
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
ASSETS = APP / "HarborTV/Resources/Assets.xcassets"
BRAND = ASSETS / "App Icon & Top Shelf Image.brandassets"


def shoot(body, width, height):
    """Draws HTML with headless Chrome on a clear background."""
    with tempfile.TemporaryDirectory() as t:
        page, shot = pathlib.Path(t, "a.html"), pathlib.Path(t, "a.png")
        page.write_text(f"<!doctype html><meta charset=utf-8><style>*{{margin:0}}body{{overflow:hidden}}</style>{body}")
        subprocess.run([CHROME, "--headless=new", "--mute-audio", "--hide-scrollbars", "--disable-gpu", "--allow-file-access-from-files",
                        "--force-device-scale-factor=1", "--default-background-color=00000000", f"--user-data-dir={t}/p",
                        f"--window-size={width},{height}", "--virtual-time-budget=4000", f"--screenshot={shot}", page.as_uri()],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=90)
        return Image.open(shot).convert("RGBA").crop((0, 0, width, height))


def svg(path, size):
    return shoot(f'<img src="{path.as_uri()}" style="display:block;width:{size}px;height:{size}px">', size, size)


def tight(image):
    return image.crop(image.getchannel("A").getbbox())


def tint(image, color):
    solid = Image.new("RGBA", image.size, (*color, 255))
    solid.putalpha(image.getchannel("A"))
    return solid


def backdrop(width, height):
    """The icon's background without the mark: its four corners, blended."""
    return CORNERS.resize((width, height), Image.BILINEAR, box=(0.5, 0.5, 1.5, 1.5)).convert("RGB")


def scaled(image, height):
    return image.resize((max(1, round(image.width * height / image.height)), round(height)), Image.LANCZOS)


def centered(image, width, height, dy=0):
    canvas = Image.new("RGBA", (width, height))
    canvas.alpha_composite(image, ((width - image.width) // 2, (height - image.height) // 2 + dy))
    return canvas


def save(image, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, optimize=True)
    print(path.relative_to(APP), f"{image.width}x{image.height}")


# What to draw with.
icon = svg(ICON, 1024)
assert icon.getpixel((2, 2))[3] == 255 and icon.getpixel((1021, 1021))[3] == 255, "icon.svg must be filled to the edges"
CORNERS = Image.new("RGB", (2, 2))
for x, y in ((0, 0), (1, 0), (0, 1), (1, 1)):
    CORNERS.putpixel((x, y), icon.getpixel((x * 1023, y * 1023))[:3])
# Left and right one shade apart is only dithering; blended, it would be a faint line down the middle.
for y in (0, 1):
    left, right = CORNERS.getpixel((0, y)), CORNERS.getpixel((1, y))
    if max(abs(a - b) for a, b in zip(left, right)) <= 2:
        CORNERS.putpixel((1, y), left)
# The mark takes its colour from the icon: the most common one far from the background. Not resized, that shifts it.
far = Counter(p for p, q in zip(icon.convert("RGB").get_flattened_data(), backdrop(1024, 1024).get_flattened_data())
              if sum(abs(a - b) for a, b in zip(p, q)) > 90)
color = far.most_common(1)[0][0] if far else (255, 255, 255)
# On a light icon a strong shadow looks like dirt, and the README picture needs an edge to show on a white page.
light = sum(CORNERS.getpixel((0, 0))) > 600
full = svg(MARK, 2048)
mark = tint(tight(full), color)
word = tint(tight(shoot(f'<div style="font:600 640px -apple-system,system-ui;letter-spacing:-.02em;white-space:nowrap;padding:60px;color:#fff">{html.escape(NAME)}</div>',
                        600 + 520 * len(NAME), 1000)), color)

# App icon: a filled back, the mark's soft shadow, the mark. tvOS moves the layers apart when the icon is focused.
for stack, width, height, suffixes in (("App Icon", 400, 240, (("", 1), ("@2x", 2))), ("App Icon - App Store", 1280, 768, (("", 1),))):
    for suffix, scale in suffixes:
        w, h = width * scale, height * scale
        front = centered(scaled(mark, h * .5), w, h)
        shadow = tint(front, (0, 0, 0))
        shadow = Image.composite(shadow, Image.new("RGBA", (w, h)), shadow.getchannel("A").point(lambda a: 255 if a else 0))
        moved = Image.new("RGBA", (w, h)); moved.alpha_composite(shadow, (0, round(h * .02)))
        soft = moved.getchannel("A").filter(ImageFilter.GaussianBlur(h * .03)).point(lambda a: round(a * (.16 if light else .45)))
        middle = Image.new("RGBA", (w, h)); middle.putalpha(soft)
        for layer, image in (("Back", backdrop(w, h)), ("Middle", middle), ("Front", front)):
            save(image, BRAND / f"{stack}.imagestack/{layer}.imagestacklayer/Content.imageset/{layer.lower()}{suffix}.png")

# Top Shelf: the mark and the name, small and above the middle. tvOS mirrors the picture below the dock, and a bigger or
# lower mark shows up there as a blur.
for folder, name, width in (("Top Shelf Image", "top-shelf-image", 1920), ("Top Shelf Image Wide", "top-shelf-image-wide", 2320)):
    for suffix, scale in (("", 1), ("@2x", 2)):
        w, h = width * scale, 720 * scale
        a, b = scaled(mark, h * .28), scaled(word, h * .165)
        row = Image.new("RGBA", (a.width + round(h * .075) + b.width, a.height))
        row.alpha_composite(a, (0, 0)); row.alpha_composite(b, (row.width - b.width, (a.height - b.height) // 2))
        shelf = backdrop(w, h).convert("RGBA"); shelf.alpha_composite(centered(row, w, h, -round(h * .09)))
        save(shelf.convert("RGB"), BRAND / f"{folder}.imageset/{name}{suffix}.png")

# In the app: the mark as a vector, cut to its shape, and the name.
source = MARK.read_text()
inner = re.search(r"<svg[^>]*>(.*)</svg>", source, re.S)[1].strip()
left, top, right, bottom = (v / 4 for v in full.getchannel("A").getbbox())
side = max(right - left, bottom - top)
dx, dy = (side - (right - left)) / 2 - left, (side - (bottom - top)) / 2 - top
(ASSETS / "HarborMark.imageset/HarborMark.svg").write_text(
    f'<svg xmlns="http://www.w3.org/2000/svg" width="{side:g}" height="{side:g}" viewBox="0 0 {side:g} {side:g}">'
    f'<g transform="translate({dx:g} {dy:g})">{inner}</g></svg>\n')
print("HarborTV/Resources/Assets.xcassets/HarborMark.imageset/HarborMark.svg")

# README: rounded here, GitHub doesn't.
picture = icon.resize((512, 512), Image.LANCZOS)
mask = Image.new("L", (2048, 2048)); ImageDraw.Draw(mask).rounded_rectangle((0, 0, 2047, 2047), 460, fill=255)
picture.putalpha(mask.resize((512, 512), Image.LANCZOS))
if light:
    edge = Image.new("RGBA", (2048, 2048), (205, 209, 216, 0))
    ImageDraw.Draw(edge).rounded_rectangle((0, 0, 2047, 2047), 460, outline=(205, 209, 216, 255), width=18)
    picture.alpha_composite(edge.resize((512, 512), Image.LANCZOS))
save(picture, APP / "docs/images/icon.png")

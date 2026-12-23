import sys, os
from PIL import Image, ImageDraw
out, cols, names = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
W, H = 683, 384
rows = (len(names) + cols - 1) // cols
s = Image.new("RGB", (W * cols, (H + 20) * rows), (20, 20, 20))
d = ImageDraw.Draw(s)
for k, n in enumerate(names):
    x, y = (k % cols) * W, (k // cols) * (H + 20)
    if os.path.exists(n):
        s.paste(Image.open(n).convert("RGB").resize((W, H), Image.LANCZOS), (x, y + 20))
    d.text((x + 6, y + 4), os.path.basename(n), fill=(255, 220, 90))
s.save(out, quality=88)
print(out, s.size)

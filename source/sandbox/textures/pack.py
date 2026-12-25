#!/usr/bin/env python3
"""Makes the textures of the game out of downloaded ones (needs numpy and Pillow). The results are checked in.

usage: pack.py <folder with *_diff.jpg, *_nor_gl.jpg, *_arm.jpg, *_disp.jpg of polyhaven.com, 1k> <folder of LeafSet014_1K-JPG of ambientcg.com>

name_c.jpg: color, name_n.jpg: normal (y up), name_m.jpg: ambient occlusion, roughness, height
"""
import os, sys
import numpy as np
from PIL import Image, ImageDraw

out = os.path.dirname(os.path.abspath(__file__))
materials = ["leafy_grass", "brown_mud_dry", "gravelly_sand", "cliff_side", "rock_face_03",
	"ganges_river_pebbles", "bark_brown_02", "raw_plank_wall", "castle_wall_slates", "rusty_metal_04"]

def pack(folder, name):
	load = lambda part, mode: np.asarray(Image.open(f"{folder}/{name}_{part}.jpg").convert(mode)).astype(np.float32)
	arm, height = load("arm", "RGB"), load("disp", "L")
	low, high = np.percentile(height, 0.5), np.percentile(height, 99.5)
	arm[..., 2] = np.clip((height - low) / max(high - low, 1), 0, 1) * 255
	Image.fromarray(load("diff", "RGB").astype(np.uint8)).save(f"{out}/{name}_c.jpg", quality=86)
	Image.fromarray(load("nor_gl", "RGB").astype(np.uint8)).save(f"{out}/{name}_n.jpg", quality=88, subsampling=0)
	Image.fromarray(arm.astype(np.uint8)).save(f"{out}/{name}_m.jpg", quality=84, subsampling=0)

def twig(folder):
	"""a twig with leaves, the third channel of _m is the opacity"""
	size = 1024
	load = lambda part, mode: Image.open(f"{folder}/LeafSet014_1K-JPG_{part}.jpg").convert(mode)
	color, normal, opacity, rough = load("Color", "RGB"), load("NormalGL", "RGB"), load("Opacity", "L"), load("Roughness", "L")
	mask = np.asarray(opacity) > 128
	# the photo has two rows of three leaves
	leaves = []
	for row in range(2):
		for column in range(3):
			y0, y1, x0, x1 = row * 512, row * 512 + 512, column * 1024 // 3, (column + 1) * 1024 // 3
			ys, xs = np.nonzero(mask[y0:y1, x0:x1])
			leaves.append((x0 + xs.min(), y0 + ys.min(), x0 + xs.max() + 1, y0 + ys.max() + 1))
	C = np.zeros((size, size, 3), np.float32) + np.array([88, 112, 44]); N = np.zeros((size, size, 3), np.float32) + np.array([0, 0, 1.0])
	R = np.full((size, size), 170.0, np.float32); A = np.zeros((size, size), np.float32); S = np.full((size, size), 255.0, np.float32)
	stem = lambda t: (size * (0.5 + 0.05 * np.sin(t * 4.0)), size * (0.99 - 0.64 * t))
	line = Image.new("L", (size, size)); draw = ImageDraw.Draw(line)
	for i in range(60):
		draw.line([stem(i / 60), stem((i + 1) / 60)], fill=255, width=int(13 - 9 * i / 60))
	l = np.asarray(line) > 0
	C[l] = (92, 74, 50); A[l] = 255
	random = np.random.default_rng(7)
	order = [(0.12 + 0.11 * i, 1 if i % 2 else -1) for i in range(8)] + [(0.98, 0)]
	for i, (t, side) in enumerate(order):
		box = leaves[i % 6]
		scale = (0.36 if side else 0.40) * random.uniform(0.85, 1.1) * size / (box[3] - box[1])
		angle = -side * random.uniform(48, 68) if side else random.uniform(-8, 8)
		w, h = int((box[2] - box[0]) * scale), int((box[3] - box[1]) * scale)
		def place(image, fill):
			canvas = Image.new(image.mode, (size, size), fill)
			x, y = stem(t)
			part = image.crop(box).resize((w, h), Image.LANCZOS)
			canvas.paste(part, (int(x - w / 2), int(y - h)))
			return np.asarray(canvas.rotate(angle, Image.BICUBIC, center=(x, y), fillcolor=fill)).astype(np.float32)
		a = place(opacity, 0) / 255
		n = place(normal, (128, 128, 255)) / 127.5 - 1
		r = np.radians(angle)
		x, y = n[..., 0] * np.cos(r) - n[..., 1] * np.sin(r), n[..., 0] * np.sin(r) + n[..., 1] * np.cos(r)
		n = np.stack([x + side * 0.25, y + 0.1, n[..., 2]], -1)
		# the leaves below are darker close to the one above
		near = np.asarray(Image.fromarray((a * 255).astype(np.uint8)).reduce(8).resize((size, size), Image.BICUBIC)).astype(np.float32) / 255
		S *= 1 - 0.35 * near * (1 - a)
		k = a[..., None]
		C = C * (1 - k) + place(color, (140, 172, 78)) * random.uniform(0.82, 1.05) * k
		N = N * (1 - k) + n * k
		R = R * (1 - a) + place(rough, 170) * a
		S = S * (1 - a) + 255 * a
		A = np.maximum(A, a * 255)
	N /= np.linalg.norm(N, axis=-1, keepdims=True)
	Image.fromarray(np.clip(C, 0, 255).astype(np.uint8)).save(f"{out}/twig_c.jpg", quality=88)
	Image.fromarray(np.clip(N * 127.5 + 127.5, 0, 255).astype(np.uint8)).save(f"{out}/twig_n.jpg", quality=88, subsampling=0)
	Image.fromarray(np.stack([S, R, A], -1).clip(0, 255).astype(np.uint8)).save(f"{out}/twig_m.jpg", quality=92, subsampling=0)

for name in materials: pack(sys.argv[1], name)
twig(sys.argv[2])

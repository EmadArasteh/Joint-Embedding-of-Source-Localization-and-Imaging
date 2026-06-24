#!/usr/bin/env python3
"""Render presentation-friendly DK atlas surface figures with FreeSurfer.

Modes:
- ``selected``: render only the ROIs listed in ``roi_voxel_summary.csv``.
- ``full_dk``: render the full cortical Desikan-Killiany atlas from FreeSurfer
  ``aparc`` annotation labels.
- ``selected_on_full_dk``: render the full DK atlas in muted context colors,
  then overlay the selected run-specific ROIs in stronger highlight colors.

Examples:

```bash
python3 /scratch/earasteh/Source_Localization/vizualize/render_dk_roi_surface_views.py \
  --roi-summary /scratch/earasteh/Source_Localization/results/bold_timeseries/sub-pd001/ses-1/sub-pd001_ses-1_run-1_task-mv_bold_corrected_smoothed_reg_2mm/roi_voxel_summary.csv \
  --mode selected

python3 /scratch/earasteh/Source_Localization/vizualize/render_dk_roi_surface_views.py \
  --roi-summary /scratch/earasteh/Source_Localization/results/bold_timeseries/sub-pd001/ses-1/sub-pd001_ses-1_run-1_task-mv_bold_corrected_smoothed_reg_2mm/roi_voxel_summary.csv \
  --mode full_dk

python3 /scratch/earasteh/Source_Localization/vizualize/render_dk_roi_surface_views.py \
  --roi-summary /scratch/earasteh/Source_Localization/results/bold_timeseries/sub-pd001/ses-1/sub-pd001_ses-1_run-1_task-mv_bold_corrected_smoothed_reg_2mm/roi_voxel_summary.csv \
  --mode selected_on_full_dk
```

Outputs are written under ``<output_root>/<run_name>_surface_viz_<mode>/`` and
include screenshots, a contact sheet, legend CSV/PNG, metadata JSON,
sorted ROI names, logs, generated labels, and a bilateral rotation GIF.
"""

from __future__ import annotations

import argparse
import colorsys
import csv
import json
import math
import os
import re
import shutil
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

from PIL import Image
from PIL import ImageChops
from PIL import ImageDraw
from PIL import ImageFont


HEMISPHERES = ("lh", "rh")
GOLDEN_RATIO = 0.618033988749895

STATIC_VIEWS = [
    ("lateral", ()),
    ("medial", (("y", 180),)),
    ("superior", (("x", -90),)),
    ("inferior", (("x", 90),)),
]

MODE_TITLES = {
    "selected": "Selected DK ROIs",
    "full_dk": "Full DK Atlas",
    "selected_on_full_dk": "Selected ROIs Over Full DK Atlas",
}

DK_CORTICAL_BASENAMES = [
    "bankssts",
    "caudalanteriorcingulate",
    "caudalmiddlefrontal",
    "cuneus",
    "entorhinal",
    "frontalpole",
    "fusiform",
    "inferiorparietal",
    "inferiortemporal",
    "insula",
    "isthmuscingulate",
    "lateraloccipital",
    "lateralorbitofrontal",
    "lingual",
    "medialorbitofrontal",
    "middletemporal",
    "paracentral",
    "parahippocampal",
    "parsopercularis",
    "parsorbitalis",
    "parstriangularis",
    "pericalcarine",
    "postcentral",
    "posteriorcingulate",
    "precentral",
    "precuneus",
    "rostralanteriorcingulate",
    "rostralmiddlefrontal",
    "superiorfrontal",
    "superiorparietal",
    "superiortemporal",
    "supramarginal",
    "temporalpole",
    "transversetemporal",
]
DK_CORTICAL_BASENAME_SET = set(DK_CORTICAL_BASENAMES)

DARK_CANVAS = (4, 5, 8)
PANEL_BACKGROUND = (9, 12, 18)
PANEL_BORDER = (58, 66, 77)
CELL_BORDER = (34, 40, 49)
TEXT_COLOR = (245, 247, 250)
SECONDARY_TEXT = (170, 178, 188)
LEGEND_SWATCH_OUTLINE = (230, 234, 239)

GIF_PANEL_HEIGHT = 600
LEGEND_MIN_WIDTH = 340
LEGEND_ROW_HEIGHT = 30


@dataclass(frozen=True)
class RunContext:
    subject: str
    session: str
    run_name: str
    roi_summary_path: Path


@dataclass(frozen=True)
class RoiInfo:
    roi_name: str
    freesurfer_label_name: str
    hemi: str
    label_basename: str
    base_region: str


@dataclass(frozen=True)
class RenderRoi:
    roi_name: str
    freesurfer_label_name: str
    hemi: str
    label_basename: str
    base_region: str
    color_rgb: tuple[int, int, int]
    role: str


@dataclass(frozen=True)
class LegendEntry:
    display_name: str
    base_region: str
    freesurfer_label_name: str
    hemi: str
    label_basename: str
    color_rgb: tuple[int, int, int]
    notes: str = ""


@dataclass(frozen=True)
class VisualizationSpec:
    mode: str
    title: str
    render_rois: list[RenderRoi]
    selected_rois: list[RenderRoi]
    legend_entries: list[LegendEntry]
    frame_legend_entries: list[LegendEntry]
    legend_title: str
    legend_subtitle: str
    full_dk_background_used: bool
    selected_roi_overlay_used: bool


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "Render presentation-quality FreeSurfer DK cortical surface figures "
            "from a roi_voxel_summary.csv file."
        )
    )
    parser.add_argument(
        "--roi-summary",
        required=True,
        help=(
            "Path to roi_voxel_summary.csv. In full_dk mode this supplies the "
            "subject/session/run context, while full atlas labels are still "
            "derived from FreeSurfer aparc annotations."
        ),
    )
    parser.add_argument(
        "--mode",
        choices=sorted(MODE_TITLES),
        default="selected",
        help="Visualization mode. Default: selected.",
    )
    parser.add_argument(
        "--subjects-dir",
        default="/scratch/earasteh/Source_Localization/results/freesurfer_subjects",
        help="FreeSurfer SUBJECTS_DIR root.",
    )
    parser.add_argument(
        "--output-root",
        default=str(Path(__file__).resolve().parent),
        help="Directory under which the mode-specific visualization folder will be created.",
    )
    parser.add_argument(
        "--surface",
        default="inflated",
        help="Surface name to render, e.g. inflated or pial.",
    )
    parser.add_argument(
        "--gif-step-degrees",
        type=int,
        default=10,
        help="Rotation step for GIF frames in degrees.",
    )
    parser.add_argument(
        "--keep-temp",
        action="store_true",
        help="Keep intermediate TIFF and PNG frame directories.",
    )
    return parser.parse_args()


def sanitize(value: str) -> str:
    return re.sub(r"[^A-Za-z0-9._-]+", "_", value).strip("_") or "item"


def tcl_literal(path: Path) -> str:
    return "{" + str(path) + "}"


def mode_title(mode: str) -> str:
    return MODE_TITLES[mode]


def ensure_command(name: str) -> None:
    if shutil.which(name) is None:
        raise FileNotFoundError(f"Required command not found in PATH: {name}")


def run_command(cmd: list[str], log_path: Path, cwd: Path, env: dict[str, str] | None = None) -> None:
    result = subprocess.run(
        cmd,
        cwd=str(cwd),
        capture_output=True,
        text=True,
        env=env,
    )
    log_path.parent.mkdir(parents=True, exist_ok=True)
    log_path.write_text(result.stdout + result.stderr, encoding="utf-8")
    if result.returncode != 0:
        raise RuntimeError(f"Command failed ({result.returncode}). See {log_path}")


def load_font(size: int) -> ImageFont.ImageFont:
    font_candidates = [
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/dejavu/DejaVuSans.ttf",
    ]
    for candidate in font_candidates:
        if Path(candidate).exists():
            try:
                return ImageFont.truetype(candidate, size=size)
            except OSError:
                continue
    return ImageFont.load_default()


def text_width(text: str, font: ImageFont.ImageFont) -> int:
    bbox = font.getbbox(text)
    return bbox[2] - bbox[0]


def fit_to_height(image: Image.Image, target_height: int) -> Image.Image:
    if image.height == target_height:
        return image
    target_width = max(1, round(image.width * target_height / image.height))
    return image.resize((target_width, target_height), Image.Resampling.LANCZOS)


def fit_within_box(image: Image.Image, max_width: int, max_height: int) -> Image.Image:
    scale = min(max_width / image.width, max_height / image.height)
    if scale >= 1.0:
        return image.copy()
    resized = (
        max(1, round(image.width * scale)),
        max(1, round(image.height * scale)),
    )
    return image.resize(resized, Image.Resampling.LANCZOS)


def parse_freesurfer_label_name(fs_label: str) -> tuple[str, str]:
    if fs_label.startswith("ctx-lh-"):
        return "lh", fs_label[len("ctx-lh-") :]
    if fs_label.startswith("ctx-rh-"):
        return "rh", fs_label[len("ctx-rh-") :]
    raise ValueError(f"Unsupported label naming scheme: {fs_label}")


def expected_hemi_from_roi_name(roi_name: str) -> str | None:
    match = re.search(r"\s([LR])$", roi_name)
    if not match:
        return None
    return "lh" if match.group(1) == "L" else "rh"


def normalize_base_region(roi_name: str, label_basename: str) -> str:
    base_region = re.sub(r"\s+[LR]$", "", roi_name).strip()
    return base_region or label_basename


def hemi_suffix(hemi: str) -> str:
    return "L" if hemi == "lh" else "R"


def build_hemi_display_name(label_basename: str, hemi: str) -> str:
    return f"{label_basename} {hemi_suffix(hemi)}"


def load_selected_rois(roi_summary_path: Path) -> tuple[RunContext, list[RoiInfo]]:
    with roi_summary_path.open("r", encoding="utf-8", newline="") as handle:
        reader = csv.DictReader(handle)
        rows = list(reader)

    if not rows:
        raise ValueError(f"No rows found in {roi_summary_path}")

    required_columns = {"subject", "session", "run", "roi_name", "freesurfer_label_name"}
    if reader.fieldnames is None:
        raise ValueError(f"Missing CSV header in {roi_summary_path}")
    missing_columns = required_columns.difference(reader.fieldnames)
    if missing_columns:
        raise ValueError(
            f"Missing required columns in {roi_summary_path}: {sorted(missing_columns)}"
        )

    first = rows[0]
    context = RunContext(
        subject=first["subject"].strip(),
        session=first["session"].strip(),
        run_name=first["run"].strip(),
        roi_summary_path=roi_summary_path,
    )

    if not context.subject or not context.session or not context.run_name:
        raise ValueError(f"Subject/session/run fields must be populated in {roi_summary_path}")

    rois: list[RoiInfo] = []
    seen_labels: set[str] = set()
    for row_number, row in enumerate(rows, start=2):
        subject = row["subject"].strip()
        session = row["session"].strip()
        run_name = row["run"].strip()
        if (subject, session, run_name) != (context.subject, context.session, context.run_name):
            raise ValueError(
                "ROI summary rows do not agree on subject/session/run context: "
                f"line {row_number} contains {(subject, session, run_name)} "
                f"but expected {(context.subject, context.session, context.run_name)}"
            )

        fs_label = row["freesurfer_label_name"].strip()
        roi_name = row["roi_name"].strip()
        hemi, label_basename = parse_freesurfer_label_name(fs_label)

        if label_basename not in DK_CORTICAL_BASENAME_SET:
            raise ValueError(
                f"Selected ROI {fs_label} is not one of the cortical DK aparc labels. "
                "This renderer only supports cortical ctx-lh-* / ctx-rh-* DK labels."
            )

        expected_hemi = expected_hemi_from_roi_name(roi_name)
        if expected_hemi and expected_hemi != hemi:
            raise ValueError(
                f"Hemisphere mismatch for ROI '{roi_name}' at line {row_number}: "
                f"name implies {expected_hemi} but freesurfer_label_name is {fs_label}"
            )

        if fs_label in seen_labels:
            continue
        seen_labels.add(fs_label)

        rois.append(
            RoiInfo(
                roi_name=roi_name or build_hemi_display_name(label_basename, hemi),
                freesurfer_label_name=fs_label,
                hemi=hemi,
                label_basename=label_basename,
                base_region=normalize_base_region(roi_name, label_basename),
            )
        )

    if not rois:
        raise ValueError(f"No DK cortical ROI rows were parsed from {roi_summary_path}")

    return context, rois


def hsv_to_rgb(hue: float, saturation: float, value: float) -> tuple[int, int, int]:
    red, green, blue = colorsys.hsv_to_rgb(hue, saturation, value)
    return round(red * 255), round(green * 255), round(blue * 255)


def blend_rgb(
    foreground: tuple[int, int, int],
    background: tuple[int, int, int],
    weight: float,
) -> tuple[int, int, int]:
    keep = 1.0 - weight
    return tuple(round(keep * channel + weight * other) for channel, other in zip(foreground, background))


def build_distributed_palette(
    base_regions: set[str],
    *,
    hue_offset: float,
    saturation_cycle: tuple[float, ...],
    value_cycle: tuple[float, ...],
    soften_weight: float = 0.0,
    soften_color: tuple[int, int, int] = (226, 231, 237),
) -> dict[str, tuple[int, int, int]]:
    palette: dict[str, tuple[int, int, int]] = {}
    for index, base_region in enumerate(sorted(base_regions)):
        hue = (hue_offset + GOLDEN_RATIO * index) % 1.0
        saturation = saturation_cycle[index % len(saturation_cycle)]
        value = value_cycle[index % len(value_cycle)]
        color = hsv_to_rgb(hue, saturation, value)
        if soften_weight:
            color = blend_rgb(color, soften_color, soften_weight)
        palette[base_region] = color
    return palette


def build_selected_palette(base_regions: set[str]) -> dict[str, tuple[int, int, int]]:
    return build_distributed_palette(
        base_regions,
        hue_offset=0.04,
        saturation_cycle=(0.74, 0.68, 0.80, 0.72),
        value_cycle=(0.96, 0.90, 0.86, 0.93),
    )


def build_full_dk_palette(base_regions: set[str]) -> dict[str, tuple[int, int, int]]:
    return build_distributed_palette(
        base_regions,
        hue_offset=0.11,
        saturation_cycle=(0.36, 0.46, 0.40, 0.34),
        value_cycle=(0.82, 0.76, 0.88, 0.80),
        soften_weight=0.14,
    )


def build_context_palette(base_regions: set[str]) -> dict[str, tuple[int, int, int]]:
    palette: dict[str, tuple[int, int, int]] = {}
    hue_cycle = (0.56, 0.59, 0.62, 0.65, 0.58, 0.61)
    saturation_cycle = (0.08, 0.11, 0.14, 0.10)
    value_cycle = (0.45, 0.50, 0.56, 0.48, 0.60)
    for index, base_region in enumerate(sorted(base_regions)):
        hue = hue_cycle[index % len(hue_cycle)] + 0.01 * ((index // len(hue_cycle)) % 3)
        saturation = saturation_cycle[index % len(saturation_cycle)]
        value = value_cycle[index % len(value_cycle)]
        color = hsv_to_rgb(hue % 1.0, saturation, value)
        palette[base_region] = blend_rgb(color, (76, 84, 96), 0.22)
    return palette


def apply_palette(rois: list[RoiInfo], palette: dict[str, tuple[int, int, int]], role: str) -> list[RenderRoi]:
    return [
        RenderRoi(
            roi_name=roi.roi_name,
            freesurfer_label_name=roi.freesurfer_label_name,
            hemi=roi.hemi,
            label_basename=roi.label_basename,
            base_region=roi.base_region,
            color_rgb=palette[roi.base_region],
            role=role,
        )
        for roi in rois
    ]


def extract_aparc_labels(
    subject: str,
    labels_dir: Path,
    logs_dir: Path,
    cwd: Path,
    env: dict[str, str],
) -> None:
    for hemisphere in HEMISPHERES:
        label_outdir = labels_dir / hemisphere
        label_outdir.mkdir(parents=True, exist_ok=True)
        run_command(
            [
                "mri_annotation2label",
                "--subject",
                subject,
                "--hemi",
                hemisphere,
                "--annotation",
                "aparc",
                "--outdir",
                str(label_outdir),
            ],
            logs_dir / f"extract_{hemisphere}_labels.log",
            cwd,
            env=env,
        )


def load_full_dk_rois(labels_dir: Path) -> list[RoiInfo]:
    rois: list[RoiInfo] = []
    for hemisphere in HEMISPHERES:
        available: dict[str, Path] = {}
        for label_path in sorted((labels_dir / hemisphere).glob(f"{hemisphere}.*.label")):
            prefix = f"{hemisphere}."
            basename = label_path.name[len(prefix) : -len(".label")]
            if basename in DK_CORTICAL_BASENAME_SET:
                available[basename] = label_path

        missing = [name for name in DK_CORTICAL_BASENAMES if name not in available]
        if missing:
            raise FileNotFoundError(
                f"Missing expected DK aparc labels for {hemisphere}: {missing}. "
                f"Checked {labels_dir / hemisphere}"
            )

        for label_basename in DK_CORTICAL_BASENAMES:
            rois.append(
                RoiInfo(
                    roi_name=build_hemi_display_name(label_basename, hemisphere),
                    freesurfer_label_name=f"ctx-{hemisphere}-{label_basename}",
                    hemi=hemisphere,
                    label_basename=label_basename,
                    base_region=label_basename,
                )
            )

    return rois


def validate_selected_rois_against_atlas(selected_rois: list[RoiInfo], full_dk_rois: list[RoiInfo]) -> None:
    available_labels = {(roi.hemi, roi.label_basename) for roi in full_dk_rois}
    missing = [
        roi.freesurfer_label_name
        for roi in selected_rois
        if (roi.hemi, roi.label_basename) not in available_labels
    ]
    if missing:
        raise FileNotFoundError(
            "Selected ROI labels were not found in the subject's extracted DK aparc labels: "
            f"{missing}"
        )


def build_selected_legend_entries(rois: list[RenderRoi], note: str = "") -> list[LegendEntry]:
    return [
        LegendEntry(
            display_name=roi.roi_name,
            base_region=roi.base_region,
            freesurfer_label_name=roi.freesurfer_label_name,
            hemi=roi.hemi,
            label_basename=roi.label_basename,
            color_rgb=roi.color_rgb,
            notes=note,
        )
        for roi in rois
    ]


def build_full_dk_legend_entries(palette: dict[str, tuple[int, int, int]]) -> list[LegendEntry]:
    entries: list[LegendEntry] = []
    for base_region in DK_CORTICAL_BASENAMES:
        entries.append(
            LegendEntry(
                display_name=base_region,
                base_region=base_region,
                freesurfer_label_name=f"ctx-lh-{base_region};ctx-rh-{base_region}",
                hemi="bilateral",
                label_basename=base_region,
                color_rgb=palette[base_region],
                notes="Shared across hemispheres in full DK atlas mode.",
            )
        )
    return entries


def build_visualization_spec(
    mode: str,
    selected_roi_infos: list[RoiInfo],
    full_dk_roi_infos: list[RoiInfo],
) -> VisualizationSpec:
    selected_palette = build_selected_palette({roi.base_region for roi in selected_roi_infos})
    full_palette = build_full_dk_palette({roi.base_region for roi in full_dk_roi_infos})
    context_palette = build_context_palette({roi.base_region for roi in full_dk_roi_infos})

    selected_render_rois = apply_palette(selected_roi_infos, selected_palette, role="selected")
    full_render_rois = apply_palette(full_dk_roi_infos, full_palette, role="full_dk")
    full_context_rois = apply_palette(full_dk_roi_infos, context_palette, role="full_dk_background")

    if mode == "selected":
        legend_entries = build_selected_legend_entries(selected_render_rois)
        return VisualizationSpec(
            mode=mode,
            title=mode_title(mode),
            render_rois=selected_render_rois,
            selected_rois=selected_render_rois,
            legend_entries=legend_entries,
            frame_legend_entries=legend_entries,
            legend_title="Selected ROI Legend",
            legend_subtitle=f"{len(selected_render_rois)} selected cortical DK parcels",
            full_dk_background_used=False,
            selected_roi_overlay_used=False,
        )

    if mode == "full_dk":
        legend_entries = build_full_dk_legend_entries(full_palette)
        return VisualizationSpec(
            mode=mode,
            title=mode_title(mode),
            render_rois=full_render_rois,
            selected_rois=[],
            legend_entries=legend_entries,
            frame_legend_entries=[],
            legend_title="Full DK Atlas Legend",
            legend_subtitle="34 cortical DK parcels, with colors shared across hemispheres",
            full_dk_background_used=True,
            selected_roi_overlay_used=False,
        )

    legend_entries = build_selected_legend_entries(
        selected_render_rois,
        note="Selected ROI overlay on top of muted full DK atlas context.",
    )
    return VisualizationSpec(
        mode=mode,
        title=mode_title(mode),
        render_rois=full_context_rois + selected_render_rois,
        selected_rois=selected_render_rois,
        legend_entries=legend_entries,
        frame_legend_entries=legend_entries,
        legend_title="Highlighted ROI Legend",
        legend_subtitle=f"{len(selected_render_rois)} selected parcels over muted full DK atlas context",
        full_dk_background_used=True,
        selected_roi_overlay_used=True,
    )


def color_hex(color_rgb: tuple[int, int, int]) -> str:
    return "#{:02X}{:02X}{:02X}".format(*color_rgb)


def write_label_legend(entries: list[LegendEntry], legend_path: Path) -> None:
    legend_path.parent.mkdir(parents=True, exist_ok=True)
    with legend_path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.writer(handle)
        writer.writerow(
            [
                "display_name",
                "base_region",
                "freesurfer_label_name",
                "hemisphere",
                "label_basename",
                "color_hex",
                "color_rgb",
                "notes",
            ]
        )
        for entry in entries:
            writer.writerow(
                [
                    entry.display_name,
                    entry.base_region,
                    entry.freesurfer_label_name,
                    entry.hemi,
                    entry.label_basename,
                    color_hex(entry.color_rgb),
                    ",".join(str(value) for value in entry.color_rgb),
                    entry.notes,
                ]
            )


def write_sorted_roi_names(entries: list[LegendEntry], output_path: Path) -> None:
    names = sorted({entry.display_name for entry in entries})
    output_path.write_text("\n".join(names) + "\n", encoding="utf-8")


def legend_panel_height(entry_count: int) -> int:
    if entry_count <= 16:
        return 560
    if entry_count <= 28:
        return 740
    return 900


def make_legend_panel(
    entries: list[LegendEntry],
    title: str,
    subtitle: str,
    height: int,
) -> Image.Image:
    title_font = load_font(28)
    subtitle_font = load_font(16)
    body_font = load_font(20)
    padding_x = 24
    padding_y = 20
    swatch = 18
    gap = 12
    column_gap = 28

    label_width = max(text_width(entry.display_name, body_font) for entry in entries) if entries else 0
    header_height = 88 if subtitle else 64
    max_rows = max(1, (height - header_height - padding_y) // LEGEND_ROW_HEIGHT)
    columns = max(1, math.ceil(len(entries) / max_rows)) if entries else 1
    column_width = swatch + gap + label_width + 10
    width = max(
        LEGEND_MIN_WIDTH,
        padding_x * 2 + columns * column_width + max(0, columns - 1) * column_gap,
    )

    panel = Image.new("RGB", (width, height), PANEL_BACKGROUND)
    draw = ImageDraw.Draw(panel)
    draw.rounded_rectangle(
        (0, 0, width - 1, height - 1),
        radius=20,
        fill=PANEL_BACKGROUND,
        outline=PANEL_BORDER,
        width=2,
    )

    draw.text((padding_x, padding_y), title, fill=TEXT_COLOR, font=title_font)
    if subtitle:
        draw.text((padding_x, padding_y + 34), subtitle, fill=SECONDARY_TEXT, font=subtitle_font)
    divider_y = padding_y + header_height - 12
    draw.line((padding_x, divider_y, width - padding_x, divider_y), fill=PANEL_BORDER, width=1)

    y_start = divider_y + 16
    for index, entry in enumerate(entries):
        column = index // max_rows
        row = index % max_rows
        x = padding_x + column * (column_width + column_gap)
        y = y_start + row * LEGEND_ROW_HEIGHT
        draw.rectangle(
            (x, y + 4, x + swatch, y + 4 + swatch),
            fill=entry.color_rgb,
            outline=LEGEND_SWATCH_OUTLINE,
        )
        draw.text((x + swatch + gap, y), entry.display_name, fill=TEXT_COLOR, font=body_font)

    return panel


def non_black_bbox(image: Image.Image, threshold: int = 2) -> tuple[int, int, int, int] | None:
    rgb = image.convert("RGB")
    channels = rgb.split()
    mask = channels[0].point(lambda value: 255 if value > threshold else 0)
    for channel in channels[1:]:
        channel_mask = channel.point(lambda value: 255 if value > threshold else 0)
        mask = ImageChops.lighter(mask, channel_mask)
    return mask.getbbox()


def pad_bbox(
    bbox: tuple[int, int, int, int],
    image_size: tuple[int, int],
    padding: int,
) -> tuple[int, int, int, int]:
    left, top, right, bottom = bbox
    width, height = image_size
    return (
        max(0, left - padding),
        max(0, top - padding),
        min(width, right + padding),
        min(height, bottom + padding),
    )


def crop_black_margins(image: Image.Image, padding: int = 20) -> Image.Image:
    bbox = non_black_bbox(image)
    if bbox is None:
        return image.copy()
    return image.crop(pad_bbox(bbox, image.size, padding))


def union_bbox_from_paths(paths: list[Path], padding: int = 18) -> tuple[int, int, int, int] | None:
    combined: tuple[int, int, int, int] | None = None
    image_size: tuple[int, int] | None = None
    for path in paths:
        with Image.open(path) as image:
            rgb = image.convert("RGB")
            image_size = rgb.size
            bbox = non_black_bbox(rgb)
        if bbox is None:
            continue
        if combined is None:
            combined = bbox
        else:
            combined = (
                min(combined[0], bbox[0]),
                min(combined[1], bbox[1]),
                max(combined[2], bbox[2]),
                max(combined[3], bbox[3]),
            )

    if combined is None or image_size is None:
        return None
    return pad_bbox(combined, image_size, padding)


def crop_with_bbox(image: Image.Image, bbox: tuple[int, int, int, int] | None) -> Image.Image:
    if bbox is None:
        return image.copy()
    return image.crop(bbox)


def append_loaded_labels(
    lines: list[str],
    rois: list[RenderRoi],
    hemisphere: str,
    label_dir: Path,
) -> None:
    hemi_rois = [roi for roi in rois if roi.hemi == hemisphere]
    for label_index, roi in enumerate(hemi_rois):
        label_path = label_dir / f"{hemisphere}.{roi.label_basename}.label"
        lines.append(f"labl_load {tcl_literal(label_path)}")
        lines.append(
            f"labl_set_color {label_index} {roi.color_rgb[0]} {roi.color_rgb[1]} {roi.color_rgb[2]}"
        )


def write_tksurfer_static_tcl(
    rois: list[RenderRoi],
    hemisphere: str,
    label_dir: Path,
    static_dir: Path,
    tcl_path: Path,
) -> None:
    lines: list[str] = []
    append_loaded_labels(lines, rois, hemisphere, label_dir)

    for view_name, rotations in STATIC_VIEWS:
        out_tiff = static_dir / f"{hemisphere}_{view_name}.tif"
        lines.append("make_lateral_view")
        for axis, degrees in rotations:
            lines.append(f"rotate_brain_{axis} {degrees}")
        lines.append("redraw")
        lines.append(f"save_tiff {tcl_literal(out_tiff)}")

    lines.append("exit")
    tcl_path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def write_tksurfer_gif_tcl(
    rois: list[RenderRoi],
    hemisphere: str,
    label_dir: Path,
    frame_dir: Path,
    tcl_path: Path,
    gif_step_degrees: int,
) -> int:
    lines: list[str] = []
    append_loaded_labels(lines, rois, hemisphere, label_dir)

    frame_count = int(360 / gif_step_degrees)
    lines.append("make_lateral_view")
    for frame_index in range(frame_count):
        if frame_index:
            lines.append(f"rotate_brain_y {gif_step_degrees}")
        lines.append("redraw")
        out_tiff = frame_dir / f"{hemisphere}_{frame_index:03d}.tif"
        lines.append(f"save_tiff {tcl_literal(out_tiff)}")
    lines.append("exit")

    tcl_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return frame_count


def convert_static_tiffs_to_png(static_dir: Path, logs_dir: Path) -> list[Path]:
    pngs: list[Path] = []
    for tiff_path in sorted(static_dir.glob("*.tif")):
        png_path = tiff_path.with_suffix(".png")
        with Image.open(tiff_path) as image:
            cropped = crop_black_margins(image.convert("RGB"), padding=20)
            cropped.save(png_path)
        (logs_dir / f"convert_{png_path.stem}.log").write_text(
            f"Converted and cropped {tiff_path} -> {png_path}\n",
            encoding="utf-8",
        )
        pngs.append(png_path)
        tiff_path.unlink()
    return pngs


def compose_annotated_frames(
    left_frame_dir: Path,
    right_frame_dir: Path,
    combined_dir: Path,
    frame_count: int,
    spec: VisualizationSpec,
    logs_dir: Path,
) -> list[Path]:
    combined_dir.mkdir(parents=True, exist_ok=True)
    combined_frames: list[Path] = []
    label_font = load_font(22)

    left_paths = [left_frame_dir / f"lh_{frame_index:03d}.tif" for frame_index in range(frame_count)]
    right_paths = [right_frame_dir / f"rh_{frame_index:03d}.tif" for frame_index in range(frame_count)]
    left_bbox = union_bbox_from_paths(left_paths)
    right_bbox = union_bbox_from_paths(right_paths)
    legend_panel = (
        make_legend_panel(
            spec.frame_legend_entries,
            title=spec.legend_title,
            subtitle=spec.legend_subtitle,
            height=GIF_PANEL_HEIGHT,
        )
        if spec.frame_legend_entries
        else None
    )

    for frame_index in range(frame_count):
        left_tiff = left_frame_dir / f"lh_{frame_index:03d}.tif"
        right_tiff = right_frame_dir / f"rh_{frame_index:03d}.tif"
        combined_png = combined_dir / f"bihemisphere_{frame_index:03d}.png"
        with Image.open(left_tiff) as left_image, Image.open(right_tiff) as right_image:
            left_rgb = fit_to_height(crop_with_bbox(left_image.convert("RGB"), left_bbox), GIF_PANEL_HEIGHT)
            right_rgb = fit_to_height(crop_with_bbox(right_image.convert("RGB"), right_bbox), GIF_PANEL_HEIGHT)

            gap = 18
            legend_gap = 22 if legend_panel is not None else 0
            legend_width = legend_panel.width if legend_panel is not None else 0
            canvas_width = left_rgb.width + right_rgb.width + gap + legend_gap + legend_width
            canvas = Image.new("RGB", (canvas_width, GIF_PANEL_HEIGHT), DARK_CANVAS)
            canvas.paste(left_rgb, (0, 0))
            canvas.paste(right_rgb, (left_rgb.width + gap, 0))
            if legend_panel is not None:
                canvas.paste(legend_panel, (left_rgb.width + gap + right_rgb.width + legend_gap, 0))

            draw = ImageDraw.Draw(canvas)
            draw.text((18, 14), "LH", fill=TEXT_COLOR, font=label_font)
            draw.text((left_rgb.width + gap + 18, 14), "RH", fill=TEXT_COLOR, font=label_font)
            canvas.save(combined_png)

        (logs_dir / f"combine_frame_{frame_index:03d}.log").write_text(
            f"Composed bilateral frame {frame_index:03d} -> {combined_png}\n",
            encoding="utf-8",
        )
        combined_frames.append(combined_png)

    return combined_frames


def build_contact_sheet(
    screenshots_dir: Path,
    montage_path: Path,
    spec: VisualizationSpec,
    context: RunContext,
    logs_dir: Path,
) -> None:
    ordered_paths = [
        screenshots_dir / "lh_lateral.png",
        screenshots_dir / "lh_medial.png",
        screenshots_dir / "lh_superior.png",
        screenshots_dir / "lh_inferior.png",
        screenshots_dir / "rh_lateral.png",
        screenshots_dir / "rh_medial.png",
        screenshots_dir / "rh_superior.png",
        screenshots_dir / "rh_inferior.png",
    ]
    missing = [path for path in ordered_paths if not path.exists()]
    if missing:
        raise FileNotFoundError(f"Missing screenshots for contact sheet: {missing}")

    screenshots = [Image.open(path).convert("RGB") for path in ordered_paths]
    try:
        fitted = [image.copy() for image in screenshots]
        cell_inner_width = max(image.width for image in fitted)
        cell_inner_height = max(image.height for image in fitted)
        cell_width = cell_inner_width + 32
        cell_height = cell_inner_height + 32

        title_font = load_font(34)
        subtitle_font = load_font(16)
        header_font = load_font(20)
        hemi_font = load_font(24)

        top_padding = 24
        title_block_height = 86
        grid_top = top_padding + title_block_height
        header_height = 32
        row_gap = 22
        col_gap = 18
        row_label_width = 78
        grid_width = row_label_width + 4 * cell_width + 3 * col_gap
        grid_height = header_height + 2 * cell_height + row_gap

        contact_legend_entries = spec.frame_legend_entries
        legend_panel = (
            make_legend_panel(
                contact_legend_entries,
                title=spec.legend_title,
                subtitle=spec.legend_subtitle,
                height=grid_height,
            )
            if contact_legend_entries
            else None
        )

        canvas_width = top_padding + grid_width + top_padding
        if legend_panel is not None:
            canvas_width += 24 + legend_panel.width
        canvas_height = grid_top + grid_height + top_padding
        canvas = Image.new("RGB", (canvas_width, canvas_height), DARK_CANVAS)
        draw = ImageDraw.Draw(canvas)

        draw.text((top_padding, top_padding), spec.title, fill=TEXT_COLOR, font=title_font)
        subtitle = f"{context.subject} | {context.session} | {context.run_name}"
        draw.text((top_padding, top_padding + 42), subtitle, fill=SECONDARY_TEXT, font=subtitle_font)
        draw.line(
            (top_padding, grid_top - 14, canvas_width - top_padding, grid_top - 14),
            fill=PANEL_BORDER,
            width=1,
        )

        column_titles = [view_name.title() for view_name, _ in STATIC_VIEWS]
        grid_x = top_padding
        content_x = grid_x + row_label_width
        for column_index, title in enumerate(column_titles):
            x0 = content_x + column_index * (cell_width + col_gap)
            text_x = x0 + (cell_width - text_width(title, header_font)) // 2
            draw.text((text_x, grid_top), title, fill=SECONDARY_TEXT, font=header_font)

        row_positions = [grid_top + header_height, grid_top + header_height + cell_height + row_gap]
        hemi_titles = ["LH", "RH"]
        for row_index, hemi_title in enumerate(hemi_titles):
            row_y = row_positions[row_index]
            label_x = grid_x + (row_label_width - text_width(hemi_title, hemi_font)) // 2
            label_y = row_y + (cell_height - (hemi_font.getbbox(hemi_title)[3] - hemi_font.getbbox(hemi_title)[1])) // 2 - 4
            draw.text((label_x, label_y), hemi_title, fill=TEXT_COLOR, font=hemi_font)

        for index, image in enumerate(fitted):
            row = 0 if index < 4 else 1
            column = index % 4
            x0 = content_x + column * (cell_width + col_gap)
            y0 = row_positions[row]
            x1 = x0 + cell_width
            y1 = y0 + cell_height
            draw.rounded_rectangle(
                (x0, y0, x1, y1),
                radius=18,
                fill=PANEL_BACKGROUND,
                outline=CELL_BORDER,
                width=2,
            )
            fitted_image = fit_within_box(image, cell_inner_width, cell_inner_height)
            paste_x = x0 + (cell_width - fitted_image.width) // 2
            paste_y = y0 + (cell_height - fitted_image.height) // 2
            canvas.paste(fitted_image, (paste_x, paste_y))

        if legend_panel is not None:
            legend_x = top_padding + grid_width + 24
            canvas.paste(legend_panel, (legend_x, grid_top))

        canvas.save(montage_path)
        (logs_dir / "contact_sheet.log").write_text(
            f"Built mode-specific contact sheet -> {montage_path}\n",
            encoding="utf-8",
        )
    finally:
        for image in screenshots:
            image.close()


def build_gif(combined_frame_dir: Path, gif_path: Path, logs_dir: Path) -> None:
    frame_paths = sorted(combined_frame_dir.glob("bihemisphere_*.png"))
    if not frame_paths:
        raise RuntimeError(f"No PNG frames found in {combined_frame_dir}")
    frames = [Image.open(path).convert("P", palette=Image.Palette.ADAPTIVE) for path in frame_paths]
    try:
        first, rest = frames[0], frames[1:]
        first.save(
            gif_path,
            save_all=True,
            append_images=rest,
            duration=80,
            loop=0,
            optimize=False,
            disposal=2,
        )
        (logs_dir / "build_gif.log").write_text(
            f"Built annotated GIF with {len(frame_paths)} frames -> {gif_path}\n",
            encoding="utf-8",
        )
    finally:
        for frame in frames:
            frame.close()


def save_legend_png(spec: VisualizationSpec, output_path: Path) -> None:
    height = legend_panel_height(len(spec.legend_entries))
    legend = make_legend_panel(
        spec.legend_entries,
        title=spec.legend_title,
        subtitle=spec.legend_subtitle,
        height=height,
    )
    legend.save(output_path)


def write_metadata(
    metadata_path: Path,
    context: RunContext,
    spec: VisualizationSpec,
    output_dir: Path,
    frame_count: int,
    surface: str,
) -> None:
    unique_rendered_parcels = {(roi.hemi, roi.label_basename) for roi in spec.render_rois}
    selected_parcels = {(roi.hemi, roi.label_basename) for roi in spec.selected_rois}
    background_parcels = {
        (roi.hemi, roi.label_basename)
        for roi in spec.render_rois
        if roi.role in {"full_dk", "full_dk_background"}
    }
    output_paths = {
        "screenshots_dir": str(output_dir / "screenshots"),
        "contact_sheet": str(output_dir / "contact_sheet.png"),
        "gif": str(output_dir / "gif" / "bihemisphere_rotation.gif"),
        "legend_csv": str(output_dir / "roi_color_legend.csv"),
        "legend_png": str(output_dir / "roi_legend.png"),
        "roi_names_txt": str(output_dir / "roi_names_sorted.txt"),
        "metadata_json": str(metadata_path),
        "logs_dir": str(output_dir / "logs"),
        "generated_labels_dir": str(output_dir / "generated_labels"),
    }
    output_paths["screenshots"] = {
        f"{hemisphere}_{view_name}": str(output_dir / "screenshots" / f"{hemisphere}_{view_name}.png")
        for hemisphere in HEMISPHERES
        for view_name, _ in STATIC_VIEWS
    }

    payload = {
        "subject": context.subject,
        "session": context.session,
        "run_name": context.run_name,
        "mode": spec.mode,
        "roi_summary_csv": str(context.roi_summary_path),
        "roi_count": len(unique_rendered_parcels),
        "render_label_load_count": len(spec.render_rois),
        "selected_roi_count": len(selected_parcels),
        "background_roi_count": len(background_parcels),
        "legend_entry_count": len(spec.legend_entries),
        "hemisphere_counts": {
            hemisphere: sum(1 for hemi, _ in unique_rendered_parcels if hemi == hemisphere)
            for hemisphere in HEMISPHERES
        },
        "selected_hemisphere_counts": {
            hemisphere: sum(1 for hemi, _ in selected_parcels if hemi == hemisphere)
            for hemisphere in HEMISPHERES
        },
        "background_hemisphere_counts": {
            hemisphere: sum(1 for hemi, _ in background_parcels if hemi == hemisphere)
            for hemisphere in HEMISPHERES
        },
        "render_role_counts": {
            role: sum(1 for roi in spec.render_rois if roi.role == role)
            for role in sorted({roi.role for roi in spec.render_rois})
        },
        "surface_type": surface,
        "surface_representation": f"FreeSurfer {surface} cortical surface",
        "static_views": [view_name for view_name, _ in STATIC_VIEWS],
        "gif_frame_count": frame_count,
        "full_dk_background_used": spec.full_dk_background_used,
        "selected_roi_overlay_used": spec.selected_roi_overlay_used,
        "output_dir": str(output_dir),
        "outputs": output_paths,
    }
    metadata_path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


def cleanup_temp_dirs(temp_dirs: list[Path]) -> None:
    for temp_dir in temp_dirs:
        if temp_dir.exists():
            shutil.rmtree(temp_dir)


def main() -> int:
    args = parse_args()

    ensure_command("xvfb-run")
    ensure_command("mri_annotation2label")
    ensure_command("tksurfer")

    if args.gif_step_degrees <= 0 or 360 % args.gif_step_degrees != 0:
        raise ValueError("--gif-step-degrees must be a positive divisor of 360")

    roi_summary_path = Path(args.roi_summary).resolve()
    subjects_dir = Path(args.subjects_dir).resolve()
    output_root = Path(args.output_root).resolve()

    context, selected_roi_infos = load_selected_rois(roi_summary_path)

    env = os.environ.copy()
    env["SUBJECTS_DIR"] = str(subjects_dir)

    run_dir_name = sanitize(f"{context.run_name}_surface_viz_{args.mode}")
    output_dir = output_root / run_dir_name
    labels_dir = output_dir / "generated_labels"
    tcl_dir = output_dir / "tcl_scripts"
    logs_dir = output_dir / "logs"
    screenshots_dir = output_dir / "screenshots"
    gif_dir = output_dir / "gif"
    frame_dir = output_dir / "_temp_frames"
    combined_frame_dir = output_dir / "_temp_combined_frames"

    for directory in [labels_dir, tcl_dir, logs_dir, screenshots_dir, gif_dir, frame_dir, combined_frame_dir]:
        directory.mkdir(parents=True, exist_ok=True)

    extract_aparc_labels(
        subject=context.subject,
        labels_dir=labels_dir,
        logs_dir=logs_dir,
        cwd=output_root,
        env=env,
    )
    full_dk_roi_infos = load_full_dk_rois(labels_dir)
    validate_selected_rois_against_atlas(selected_roi_infos, full_dk_roi_infos)

    spec = build_visualization_spec(
        mode=args.mode,
        selected_roi_infos=selected_roi_infos,
        full_dk_roi_infos=full_dk_roi_infos,
    )

    for hemisphere in HEMISPHERES:
        static_tcl = tcl_dir / f"{hemisphere}_static_views.tcl"
        write_tksurfer_static_tcl(
            rois=spec.render_rois,
            hemisphere=hemisphere,
            label_dir=labels_dir / hemisphere,
            static_dir=screenshots_dir,
            tcl_path=static_tcl,
        )
        run_command(
            [
                "xvfb-run",
                "-a",
                "tksurfer",
                context.subject,
                hemisphere,
                args.surface,
                "-gray",
                "-tcl",
                str(static_tcl),
            ],
            logs_dir / f"render_{hemisphere}_static.log",
            output_root,
            env=env,
        )

    frame_count = 0
    for hemisphere in HEMISPHERES:
        hemi_frame_dir = frame_dir / hemisphere
        hemi_frame_dir.mkdir(parents=True, exist_ok=True)
        gif_tcl = tcl_dir / f"{hemisphere}_gif_frames.tcl"
        frame_count = write_tksurfer_gif_tcl(
            rois=spec.render_rois,
            hemisphere=hemisphere,
            label_dir=labels_dir / hemisphere,
            frame_dir=hemi_frame_dir,
            tcl_path=gif_tcl,
            gif_step_degrees=args.gif_step_degrees,
        )
        run_command(
            [
                "xvfb-run",
                "-a",
                "tksurfer",
                context.subject,
                hemisphere,
                args.surface,
                "-gray",
                "-tcl",
                str(gif_tcl),
            ],
            logs_dir / f"render_{hemisphere}_gif_frames.log",
            output_root,
            env=env,
        )

    convert_static_tiffs_to_png(screenshots_dir, logs_dir)
    combined_frames = compose_annotated_frames(
        left_frame_dir=frame_dir / "lh",
        right_frame_dir=frame_dir / "rh",
        combined_dir=combined_frame_dir,
        frame_count=frame_count,
        spec=spec,
        logs_dir=logs_dir,
    )
    if not combined_frames:
        raise RuntimeError("No combined GIF frames were produced.")

    build_contact_sheet(
        screenshots_dir=screenshots_dir,
        montage_path=output_dir / "contact_sheet.png",
        spec=spec,
        context=context,
        logs_dir=logs_dir,
    )
    build_gif(
        combined_frame_dir=combined_frame_dir,
        gif_path=gif_dir / "bihemisphere_rotation.gif",
        logs_dir=logs_dir,
    )
    write_label_legend(spec.legend_entries, output_dir / "roi_color_legend.csv")
    save_legend_png(spec, output_dir / "roi_legend.png")
    write_sorted_roi_names(spec.legend_entries, output_dir / "roi_names_sorted.txt")
    write_metadata(
        metadata_path=output_dir / "metadata.json",
        context=context,
        spec=spec,
        output_dir=output_dir,
        frame_count=frame_count,
        surface=args.surface,
    )

    if not args.keep_temp:
        cleanup_temp_dirs([frame_dir, combined_frame_dir])

    print(f"Created {args.mode} visualization outputs in: {output_dir}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:  # pragma: no cover
        print(f"ERROR: {exc}", file=sys.stderr)
        raise SystemExit(1)

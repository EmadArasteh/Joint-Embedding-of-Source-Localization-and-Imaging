#!/usr/bin/env python3
"""Extract mean BOLD time series from transformed Desikan-Killiany atlas parcels."""

from __future__ import annotations

import argparse
import json
import os
import re
import tempfile
from pathlib import Path
from typing import Dict, List, Tuple

import nibabel as nib
import numpy as np
import pandas as pd


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "Extract mean BOLD time series for configured DK cortical ROIs from "
            "a run-specific atlas already transformed into functional space."
        )
    )
    parser.add_argument("--atlas", required=True, help="Functional-space DK atlas NIfTI.")
    parser.add_argument("--bold", required=True, help="4D functional BOLD NIfTI.")
    parser.add_argument("--config", required=True, help="ROI JSON config file.")
    parser.add_argument("--output-dir", required=True, help="Output directory for this run.")
    parser.add_argument("--subject", required=True, help="Subject identifier, e.g. sub-pd002.")
    parser.add_argument("--session", required=True, help="Session identifier, e.g. ses-1.")
    parser.add_argument("--run", required=True, help="Run name derived from the BOLD filename.")
    parser.add_argument(
        "--lut",
        default="",
        help=(
            "Optional explicit path to FreeSurferColorLUT.txt. If omitted, the script "
            "uses FREESURFER_COLOR_LUT or FREESURFER_HOME/FreeSurferColorLUT.txt."
        ),
    )
    parser.add_argument(
        "--save-npy",
        action="store_true",
        help="Also save the ROI time series matrix as roi_mean_timeseries.npy.",
    )
    parser.add_argument(
        "--save-voxel-timeseries",
        action="store_true",
        help=(
            "Also save per-voxel ROI time series and voxel coordinate tables under "
            "output_dir/roi_voxel_timeseries."
        ),
    )
    return parser.parse_args()


def resolve_lut_path(cli_lut: str) -> Path:
    candidates: List[Path] = []
    if cli_lut:
        candidates.append(Path(cli_lut))

    env_lut = os.environ.get("FREESURFER_COLOR_LUT", "")
    if env_lut:
        candidates.append(Path(env_lut))

    freesurfer_home = os.environ.get("FREESURFER_HOME", "")
    if freesurfer_home:
        candidates.append(Path(freesurfer_home) / "FreeSurferColorLUT.txt")

    for candidate in candidates:
        if candidate.is_file():
            return candidate

    raise FileNotFoundError(
        "Could not locate FreeSurferColorLUT.txt. Pass --lut or set FREESURFER_HOME."
    )


def load_roi_config(config_path: Path) -> List[Dict[str, str]]:
    with config_path.open("r", encoding="utf-8") as handle:
        payload = json.load(handle)

    roi_entries = payload.get("rois")
    if not isinstance(roi_entries, list) or not roi_entries:
        raise ValueError(f"ROI config does not contain a non-empty 'rois' list: {config_path}")

    validated: List[Dict[str, str]] = []
    for entry in roi_entries:
        roi_name = entry.get("roi_name")
        freesurfer_label_name = entry.get("freesurfer_label_name")
        if not roi_name or not freesurfer_label_name:
            raise ValueError(f"Invalid ROI entry in {config_path}: {entry}")
        validated.append(
            {
                "roi_name": roi_name,
                "freesurfer_label_name": freesurfer_label_name,
            }
        )
    return validated


def parse_freesurfer_lut(lut_path: Path) -> Dict[str, int]:
    label_lookup: Dict[str, int] = {}
    with lut_path.open("r", encoding="utf-8") as handle:
        for raw_line in handle:
            line = raw_line.strip()
            if not line or line.startswith("#"):
                continue

            parts = line.split()
            if len(parts) < 2:
                continue

            try:
                label_id = int(parts[0])
            except ValueError:
                continue

            label_name = parts[1]
            label_lookup[label_name] = label_id

    if not label_lookup:
        raise ValueError(f"No labels were parsed from {lut_path}")

    return label_lookup


def validate_roi_labels(
    roi_entries: List[Dict[str, str]], lut_lookup: Dict[str, int]
) -> List[Tuple[str, str, int]]:
    resolved: List[Tuple[str, str, int]] = []
    missing_labels: List[str] = []

    for entry in roi_entries:
        roi_name = entry["roi_name"]
        fs_name = entry["freesurfer_label_name"]
        if fs_name not in lut_lookup:
            missing_labels.append(fs_name)
            continue
        resolved.append((roi_name, fs_name, lut_lookup[fs_name]))

    if missing_labels:
        missing = ", ".join(sorted(missing_labels))
        raise KeyError(f"Missing FreeSurfer LUT labels for configured ROIs: {missing}")

    return resolved


def load_images(atlas_path: Path, bold_path: Path) -> Tuple[np.ndarray, np.ndarray]:
    atlas_img = nib.load(str(atlas_path))
    bold_img = nib.load(str(bold_path))

    atlas_data = np.rint(np.asarray(atlas_img.dataobj)).astype(np.int32)
    bold_data = np.asarray(bold_img.dataobj, dtype=np.float32)

    if atlas_data.ndim != 3:
        raise ValueError(f"Atlas must be 3D, got shape {atlas_data.shape}")
    if bold_data.ndim != 4:
        raise ValueError(f"BOLD image must be 4D, got shape {bold_data.shape}")
    if tuple(atlas_data.shape) != tuple(bold_data.shape[:3]):
        raise ValueError(
            "Atlas and BOLD dimensions do not match: "
            f"{atlas_data.shape} vs {bold_data.shape[:3]}"
        )

    return atlas_data, bold_data


def atomic_write_dataframe(dataframe: pd.DataFrame, output_path: Path) -> None:
    output_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(
        mode="w", suffix=".csv", dir=output_path.parent, delete=False, encoding="utf-8"
    ) as handle:
        dataframe.to_csv(handle, index=False)
        temp_path = Path(handle.name)
    os.replace(temp_path, output_path)


def atomic_write_json(payload: Dict[str, object], output_path: Path) -> None:
    output_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(
        mode="w", suffix=".json", dir=output_path.parent, delete=False, encoding="utf-8"
    ) as handle:
        json.dump(payload, handle, indent=2)
        handle.write("\n")
        temp_path = Path(handle.name)
    os.replace(temp_path, output_path)


def atomic_save_npy(array: np.ndarray, output_path: Path) -> None:
    output_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(
        mode="wb", suffix=".npy", dir=output_path.parent, delete=False
    ) as handle:
        np.save(handle, array)
        temp_path = Path(handle.name)
    os.replace(temp_path, output_path)


def sanitize_filename(value: str) -> str:
    sanitized = re.sub(r"[^A-Za-z0-9]+", "_", value).strip("_")
    return sanitized or "roi"


def save_voxel_outputs(
    roi_name: str,
    fs_name: str,
    label_id: int,
    mask: np.ndarray,
    roi_voxels: np.ndarray,
    output_dir: Path,
    n_frames: int,
) -> Dict[str, object]:
    voxel_output_dir = output_dir / "roi_voxel_timeseries"
    voxel_output_dir.mkdir(parents=True, exist_ok=True)

    safe_roi_name = sanitize_filename(roi_name)
    voxel_timeseries_path = voxel_output_dir / f"{safe_roi_name}_voxel_timeseries.csv"
    voxel_metadata_path = voxel_output_dir / f"{safe_roi_name}_voxel_metadata.csv"

    frame_column = np.arange(n_frames, dtype=np.int32)
    if roi_voxels.shape[0] == 0:
        voxel_timeseries_df = pd.DataFrame({"frame": frame_column})
        voxel_metadata_df = pd.DataFrame(
            columns=["roi_name", "freesurfer_label_name", "label_id", "voxel_column", "x", "y", "z", "flat_index"]
        )
    else:
        voxel_columns = [f"voxel_{index:05d}" for index in range(1, roi_voxels.shape[0] + 1)]
        voxel_timeseries_df = pd.DataFrame(roi_voxels.T.astype(np.float32), columns=voxel_columns)
        voxel_timeseries_df.insert(0, "frame", frame_column)

        coordinates = np.argwhere(mask)
        flat_indices = np.ravel_multi_index(coordinates.T, mask.shape)
        voxel_metadata_df = pd.DataFrame(
            {
                "roi_name": roi_name,
                "freesurfer_label_name": fs_name,
                "label_id": label_id,
                "voxel_column": voxel_columns,
                "x": coordinates[:, 0].astype(np.int32),
                "y": coordinates[:, 1].astype(np.int32),
                "z": coordinates[:, 2].astype(np.int32),
                "flat_index": flat_indices.astype(np.int64),
            }
        )

    atomic_write_dataframe(voxel_timeseries_df, voxel_timeseries_path)
    atomic_write_dataframe(voxel_metadata_df, voxel_metadata_path)

    return {
        "roi_name": roi_name,
        "freesurfer_label_name": fs_name,
        "label_id": label_id,
        "n_voxels": int(roi_voxels.shape[0]),
        "voxel_timeseries_csv": str(voxel_timeseries_path),
        "voxel_metadata_csv": str(voxel_metadata_path),
    }


def main() -> None:
    args = parse_args()

    atlas_path = Path(args.atlas).resolve()
    bold_path = Path(args.bold).resolve()
    config_path = Path(args.config).resolve()
    output_dir = Path(args.output_dir).resolve()
    lut_path = resolve_lut_path(args.lut)

    for input_path in (atlas_path, bold_path, config_path, lut_path):
        if not input_path.exists():
            raise FileNotFoundError(f"Required input does not exist: {input_path}")

    roi_entries = load_roi_config(config_path)
    lut_lookup = parse_freesurfer_lut(lut_path)
    resolved_rois = validate_roi_labels(roi_entries, lut_lookup)
    atlas_data, bold_data = load_images(atlas_path, bold_path)

    n_frames = bold_data.shape[3]
    time_series_columns: Dict[str, np.ndarray] = {
        "frame": np.arange(n_frames, dtype=np.int32)
    }
    summary_rows: List[Dict[str, object]] = []
    metadata_rows: List[Dict[str, object]] = []
    voxel_output_rows: List[Dict[str, object]] = []

    for roi_name, fs_name, label_id in resolved_rois:
        mask = atlas_data == label_id
        n_voxels = int(mask.sum())

        if n_voxels == 0:
            roi_voxels = np.empty((0, n_frames), dtype=np.float32)
            mean_series = np.full(n_frames, np.nan, dtype=np.float32)
        else:
            roi_voxels = bold_data[mask, :]
            with np.errstate(invalid="ignore"):
                mean_series = np.nanmean(roi_voxels, axis=0).astype(np.float32)

        time_series_columns[roi_name] = mean_series
        summary_rows.append(
            {
                "subject": args.subject,
                "session": args.session,
                "run": args.run,
                "roi_name": roi_name,
                "freesurfer_label_name": fs_name,
                "label_id": label_id,
                "n_voxels": n_voxels,
            }
        )
        metadata_rows.append(
            {
                "roi_name": roi_name,
                "freesurfer_label_name": fs_name,
                "label_id": label_id,
            }
        )
        if args.save_voxel_timeseries:
            voxel_output_rows.append(
                save_voxel_outputs(
                    roi_name=roi_name,
                    fs_name=fs_name,
                    label_id=label_id,
                    mask=mask,
                    roi_voxels=roi_voxels,
                    output_dir=output_dir,
                    n_frames=n_frames,
                )
            )

    time_series_df = pd.DataFrame(time_series_columns)
    summary_df = pd.DataFrame(summary_rows)
    metadata = {
        "subject": args.subject,
        "session": args.session,
        "run": args.run,
        "atlas_path": str(atlas_path),
        "bold_path": str(bold_path),
        "config_path": str(config_path),
        "lut_path": str(lut_path),
        "roi_order": [row["roi_name"] for row in metadata_rows],
        "roi_labels": metadata_rows,
    }
    voxel_manifest_path = output_dir / "roi_voxel_file_manifest.csv"
    if args.save_voxel_timeseries:
        metadata["voxel_timeseries_dir"] = str(output_dir / "roi_voxel_timeseries")
        metadata["voxel_manifest_path"] = str(voxel_manifest_path)
        metadata["voxel_outputs"] = voxel_output_rows

    output_dir.mkdir(parents=True, exist_ok=True)
    atomic_write_dataframe(time_series_df, output_dir / "roi_mean_timeseries.csv")
    atomic_write_dataframe(summary_df, output_dir / "roi_voxel_summary.csv")
    if args.save_voxel_timeseries:
        atomic_write_dataframe(pd.DataFrame(voxel_output_rows), voxel_manifest_path)
    atomic_write_json(metadata, output_dir / "roi_metadata.json")

    if args.save_npy:
        roi_matrix = time_series_df.drop(columns=["frame"]).to_numpy(dtype=np.float32)
        atomic_save_npy(roi_matrix, output_dir / "roi_mean_timeseries.npy")

    print(
        f"Saved ROI outputs for {args.subject} {args.session} {args.run} to {output_dir}",
        flush=True,
    )


if __name__ == "__main__":
    main()
